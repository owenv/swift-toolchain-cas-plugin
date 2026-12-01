//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//

#if GRPCSupport

import CompilationCacheServiceModel
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2Posix
import LLOnDiskCAS
import Synchronization

private typealias Transport = HTTP2ClientTransport.Posix
private typealias CASDBClient = CompilationCacheService_Cas_V1_CASDBService.Client<Transport>
private typealias CASSaveRequest = CompilationCacheService_Cas_V1_CASSaveRequest
private typealias CASLoadRequest = CompilationCacheService_Cas_V1_CASLoadRequest
private typealias CASDataID = CompilationCacheService_Cas_V1_CASDataID
private typealias CASBlob = CompilationCacheService_Cas_V1_CASBlob
private typealias CASBytes = CompilationCacheService_Cas_V1_CASBytes

private typealias KeyValueDBClient = CompilationCacheService_Keyvalue_V1_KeyValueDB.Client<Transport>
private typealias KVPutRequest = CompilationCacheService_Keyvalue_V1_PutValueRequest
private typealias KVGetRequest = CompilationCacheService_Keyvalue_V1_GetValueRequest
private typealias KVValue = CompilationCacheService_Keyvalue_V1_Value

typealias ServiceCacheValue = ToolchainCasPlugin_ServiceCacheValue
private typealias Blob = ToolchainCasPlugin_Blob
private typealias CASIDInfo = ToolchainCasPlugin_CASIDInfo
private typealias PackedCASObject = ToolchainCasPlugin_PackedCASObject

/// The ID the cache service assigned to an object.
public typealias ServiceID = Data

/// The largest response the service is allowed to send back.
private let maxResponseMessageBytes = 400 * 1024 * 1024

struct UnmaterializedServiceID: Sendable {
    let onDiskID: ObjectID
    let serviceID: ServiceID
    let isPackedObject: Bool
    let transferByFile: Bool

    init(
        onDiskID: ObjectID,
        serviceID: ServiceID,
        isPackedObject: Bool,
        transferByFile: Bool
    ) {
        self.onDiskID = onDiskID
        self.serviceID = serviceID
        self.isPackedObject = isPackedObject
        self.transferByFile = transferByFile
    }

    init(onDiskID: ObjectID, serializedData: UnsafeRawBufferPointer) {
        self.onDiskID = onDiskID
        let int8Buf = serializedData.bindMemory(to: UInt8.self)
        let kinds = int8Buf[0]
        self.isPackedObject = (kinds & 1) != 0
        self.transferByFile = (kinds & 2) != 0
        self.serviceID = Data(int8Buf[1...])
    }

    var serializedData: [UInt8] {
        var kinds: UInt8 = 0
        if isPackedObject { kinds |= 1 }
        if transferByFile { kinds |= 2 }
        return [kinds] + [UInt8](serviceID)
    }
}

/// Holds the gRPC connection state, shared across the threads that make calls.
///
/// The client has to be running for the lifetime of the connection, so it owns
/// the task doing that. All of its members are `Sendable`, so the conformance is
/// checked.
private final class ServiceConnection: Sendable {
    let casClient: CASDBClient
    let kvClient: KeyValueDBClient

    private let client: GRPCClient<Transport>
    private let connections: Task<Void, Never>

    init(servicePath: String) throws {
        // FIXME: Should rethink the protocol with the service or at least
        // implement a priority queue depending on the request kind.
        let transport = try Transport(
            target: .unixDomainSocket(path: servicePath),
            transportSecurity: .plaintext,
            serviceConfig: ServiceConfig(methodConfig: [
                // An empty name applies the configuration to every method.
                MethodConfig(
                    names: [MethodConfig.Name(service: "", method: "")],
                    maxResponseMessageBytes: maxResponseMessageBytes
                )
            ])
        )
        let client = GRPCClient(transport: transport)
        self.client = client
        self.casClient = CASDBClient(wrapping: client)
        self.kvClient = KeyValueDBClient(wrapping: client)
        // `runConnections()` returns once the client has been shut down, and
        // reports transport failures to whoever is making a call rather than
        // here, so its error is not actionable at this point.
        self.connections = Task { try? await client.runConnections() }
    }

    /// Stops the client and waits for its connection task to finish.
    func shutDown() async {
        client.beginGracefulShutdown()
        connections.cancel()
        await connections.value
    }

    deinit {
        // A backstop for a cache that was released without being disposed.
        client.beginGracefulShutdown()
    }
}

/// A session with the cache service, holding everything an operation needs by
/// value.
///
/// Operations capture a session rather than the `CacheServiceClient` that
/// produced it, so that work still in flight does not keep the cache alive past
/// its `dispose()`. `ondiskDB` is an unmanaged handle, exactly as before: it must
/// outlive the operations started against it.
struct ServiceSession: Sendable {
    fileprivate let connection: ServiceConnection
    let ondiskDB: UnmanagedLLOnDiskCAS
    let ondiskPath: String
}

public final class CacheServiceClient {
    let ondiskDB: UnmanagedLLOnDiskCAS
    let ondiskPath: String

    private let servicePath: String
    private let _connection = Mutex<ServiceConnection?>(nil)
    private let operations = OperationTracker()

    public init(
        ondiskDB: UnmanagedLLOnDiskCAS,
        ondiskPath: String,
        servicePath: String
    ) throws {
        self.ondiskDB = ondiskDB
        self.ondiskPath = ondiskPath
        self.servicePath = servicePath
    }

    /// A connected session, untracked. Production paths must go through
    /// ``startOperation(_:)`` so that ``drain()`` can wait for them; this exists
    /// for tests that drive the session layer directly.
    func session() throws -> ServiceSession {
        ServiceSession(
            connection: try getConnection(),
            ondiskDB: ondiskDB,
            ondiskPath: ondiskPath
        )
    }

    /// Starts `work` against a connected session, tracked so that ``drain()`` can
    /// wait for it. Connects on first use.
    func startOperation<Value: Sendable>(
        _ work: @escaping @Sendable (ServiceSession) async throws -> Value
    ) throws -> ServiceOperation<Value> {
        let session = try session()
        return try operations.start { try await work(session) }
    }

    /// Cancels this cache's outstanding work, waits for it, then closes the
    /// connection. Blocks, and touches no other cache.
    ///
    /// Must run before the on-disk CAS is disposed, because in-flight operations
    /// hold an unmanaged handle to it.
    func drain() {
        operations.drain()
        guard let connection = _connection.withLock({ $0 }) else { return }
        blockingWait { await connection.shutDown() }
    }

    private func getConnection() throws -> ServiceConnection {
        // Holding the lock across the connect keeps threads from racing to create
        // a connection only to discard all but one.
        try _connection.withLock { slot in
            if let connection = slot { return connection }
            let connection = try ServiceConnection(servicePath: servicePath)
            slot = connection
            return connection
        }
    }
}

// MARK: - Service operations

extension ServiceSession {
    /// - Returns: (`ServiceID`, `transferByFile`) pair.
    func casSave(_ obj: LoadedObject) async throws -> (ServiceID, Bool) {
        guard obj.refs.isEmpty else {
            throw CompilationCacheError("casSave: objects with references are not supported")
        }
        let fileBackedData = obj.internalFileBackedData
        let transferByFile = fileBackedData.filePath != nil
        var temporaryCopyPath: String?
        defer {
            if let temporaryCopyPath {
                try? FileManager.default.removeItem(atPath: temporaryCopyPath)
            }
        }

        let casBytes: CASBytes
        if let filePath = fileBackedData.filePath {
            if fileBackedData.isFileNulTerminated {
                let copyPath = try copyAndRemoveNulTermination(
                    filePath,
                    dirPath: ondiskPath,
                    newFileSize: fileBackedData.data.count
                )
                temporaryCopyPath = copyPath
                casBytes = CASBytes.with { $0.filePath = copyPath }
            } else {
                // The ondisk CAS may swap the file at this path for a different
                // inode while the upload is in flight — the contents are always
                // the same, but competing compiler processes storing the same data
                // can replace it. Hand the service a hard link instead, to protect
                // against it checking that the file's `stat` info stayed stable.
                let linkPath = try copyWithHardLink(filePath, dirPath: ondiskPath)
                temporaryCopyPath = linkPath
                casBytes = CASBytes.with { $0.filePath = linkPath }
            }
        } else {
            casBytes = CASBytes.with {
                $0.data = Data(fileBackedData.data)
            }
        }

        let serviceID = try await casSave(CASBlob.with { $0.blob = casBytes })
        return (serviceID, transferByFile)
    }

    func casSave(_ data: Data) async throws -> ServiceID {
        try await casSave(
            CASBlob.with {
                $0.blob = CASBytes.with { $0.data = data }
            }
        )
    }

    fileprivate func casSave(_ blob: CASBlob) async throws -> ServiceID {
        let request = CASSaveRequest.with { $0.data = blob }
        let response = try await connection.casClient.save(request)
        switch response.contents! {
        case .error(let err):
            throw CompilationCacheError(err.description_p)
        case .casID(let serviceID):
            return serviceID.id
        }
    }

    func casLoadData(_ unmaterialServiceID: UnmaterializedServiceID) async throws -> Data? {
        guard let blob = try await casLoad(unmaterialServiceID) else { return nil }
        return try blob.takeData()
    }

    func casLoadID(_ unmaterialServiceID: UnmaterializedServiceID) async throws -> ObjectID? {
        guard let blob = try await casLoad(unmaterialServiceID) else { return nil }
        try ondiskDB.importCASBlob(blob, id: unmaterialServiceID.onDiskID)
        return unmaterialServiceID.onDiskID
    }

    fileprivate func casLoad(
        _ unmaterialServiceID: UnmaterializedServiceID
    ) async throws -> CASBlob? {
        let request = CASLoadRequest.with {
            $0.casID = CASDataID.with { $0.id = unmaterialServiceID.serviceID }
            $0.writeToDisk = unmaterialServiceID.transferByFile
        }
        let response = try await connection.casClient.load(request)
        switch response.outcome {
        case .error:
            throw CompilationCacheError(response.error.description_p)
        case .objectNotFound:
            return nil
        case .success:
            return response.data
        case .UNRECOGNIZED(let outcome):
            throw CompilationCacheError("unrecognized CAS load outcome: \(outcome)")
        }
    }

    func cachePut(key: Data, value: ObjectID) async throws {
        let valueData = try await makeServiceValue(from: value).serializedData()
        let request = KVPutRequest.with {
            $0.key = key
            $0.value = KVValue.with { $0.entries = ["value": valueData] }
        }
        let response = try await connection.kvClient.putValue(request)
        guard !response.hasError else {
            throw CompilationCacheError(response.error.description_p)
        }
    }

    func cacheGet(key: Data) async throws -> ObjectID? {
        let response = try await connection.kvClient.getValue(KVGetRequest.with { $0.key = key })
        let value: Data
        switch response.outcome {
        case .error:
            throw CompilationCacheError(response.error.description_p)
        case .keyNotFound:
            return nil
        case .success:
            guard let entry = response.value.entries["value"] else {
                throw CompilationCacheError("missing 'value' key from the service's key-value response")
            }
            value = entry
        case .UNRECOGNIZED(let outcome):
            throw CompilationCacheError("unrecognized key-value outcome: \(outcome)")
        }

        let serviceValue = try ServiceCacheValue(serializedBytes: value)
        let id = try ondiskDB.importServiceValue(serviceValue)
        try key.withUnsafeBytes { keyBuf in
            try ondiskDB.cachePut(key: keyBuf.bindMemory(to: UInt8.self), value: id)
        }
        return id
    }

    func materialize(_ unmaterialServiceID: UnmaterializedServiceID) async throws -> ObjectID? {
        guard unmaterialServiceID.isPackedObject else {
            return try await casLoadID(unmaterialServiceID)
        }
        guard let data = try await casLoadData(unmaterialServiceID) else { return nil }
        return try ondiskDB.importPackedObject(data)
    }

    func makeServiceValue(from id: ObjectID) async throws -> ServiceCacheValue {
        guard let obj = try ondiskDB.loadObject(id) else {
            throw CompilationCacheError(
                "makeServiceValue: missing object for ID: \(id.getFullyPrintedID(db: ondiskDB))"
            )
        }
        if obj.data.isEmbeddable {
            let blobs = try await makeBlobs(from: obj.refs)
            return ServiceCacheValue.with {
                $0.data = Blob.with { $0.contents = .embeddedData(Data(obj.data)) }
                $0.refs = blobs
            }
        }
        guard obj.refs.isEmpty else {
            throw CompilationCacheError("makeServiceValue: data part is large with non-zero references")
        }
        let onDiskID = Data(id.getDigest(db: ondiskDB))
        let blob = try await makeCASIDBlob(from: obj, onDiskID: onDiskID)
        return ServiceCacheValue.with { $0.data = blob }
    }

    fileprivate func makeCASIDBlob(from obj: LoadedObject, onDiskID: Data) async throws -> Blob {
        assert(!(obj.refs.isEmpty && obj.data.isEmbeddable))

        func makeCASID(_ serviceID: ServiceID, isPackedObject: Bool, transferByFile: Bool) -> Blob {
            let casID = CASIDInfo.with {
                $0.onDiskID = onDiskID
                if onDiskID != serviceID {
                    $0.serviceID = serviceID
                }
                $0.isPackedObject = isPackedObject
                $0.transferByFile = transferByFile
            }
            return Blob.with { $0.contents = .casID(casID) }
        }

        if obj.refs.isEmpty {
            let (serviceID, transferByFile) = try await casSave(obj)
            return makeCASID(serviceID, isPackedObject: false, transferByFile: transferByFile)
        }
        let packedObj = try ondiskDB.makePackedCASObject(from: obj)
        let serviceID = try await casSave(packedObj)
        // FIXME: Pass as file when packed object is larger than certain size?
        return makeCASID(serviceID, isPackedObject: true, transferByFile: false)
    }

    /// Uploads `refs` concurrently, preserving their order in the result.
    fileprivate func makeBlobs(from refs: some Collection<ObjectID>) async throws -> [Blob] {
        try await withThrowingTaskGroup(of: (Int, Blob).self) { group in
            for (index, id) in refs.enumerated() {
                group.addTask { (index, try await self.makeBlob(from: id)) }
            }
            var blobs = [Blob?](repeating: nil, count: refs.count)
            for try await (index, blob) in group {
                blobs[index] = blob
            }
            return blobs.map { $0! }
        }
    }

    fileprivate func makeBlob(from id: ObjectID) async throws -> Blob {
        guard let obj = try ondiskDB.loadObject(id) else {
            throw CompilationCacheError(
                "makeBlob: missing object for ID: \(id.getFullyPrintedID(db: ondiskDB))"
            )
        }
        if obj.refs.isEmpty && obj.data.isEmbeddable {
            return Blob.with { $0.contents = .embeddedData(Data(obj.data)) }
        }
        let onDiskID = Data(id.getDigest(db: ondiskDB))
        return try await makeCASIDBlob(from: obj, onDiskID: onDiskID)
    }
}

// MARK: - On-disk CAS bridging

extension UnmanagedLLOnDiskCAS {
    func hasUnmaterializedServiceID(_ id: ObjectID) throws -> Bool {
        return try withAssociationKey(id) { key in
            return try self.cacheGet(key: key) != nil
        }
    }

    func getUnmaterializedServiceID(_ id: ObjectID) throws -> UnmaterializedServiceID? {
        return try withAssociationKey(id) { key -> UnmaterializedServiceID? in
            try self.cacheLoad(key: key).map {
                UnmaterializedServiceID(onDiskID: id, serializedData: $0.data)
            }
        }
    }

    fileprivate func putUnmaterializedServiceID(_ unmaterialServiceID: UnmaterializedServiceID) throws {
        try withAssociationKey(unmaterialServiceID.onDiskID) { key in
            try self.cachePut(key: key, value: unmaterialServiceID.serializedData)
        }
    }

    fileprivate func withAssociationKey<R>(_ id: ObjectID, body: (UnsafeBufferPointer<UInt8>) throws -> R) rethrows -> R
    {
        // Part of the on-disk format: it is hashed into the association's key.
        let header = "ondisk-id <-> remote-id association"
        return try self.withDigestForObject(refs: [id], data: header.utf8, body: body)
    }

    fileprivate func importServiceValue(_ serviceValue: ServiceCacheValue) throws -> ObjectID {
        switch serviceValue.data.contents! {
        case .embeddedData(let data):
            let refs = try serviceValue.refs.map { try importBlob($0) }
            return try self.store(refs: refs, data: data)
        case .casID(let casID):
            guard serviceValue.refs.isEmpty else {
                throw CompilationCacheError("importServiceValue: data part is large with non-zero references")
            }
            return try importServiceCASID(casID)
        }
    }

    fileprivate func importServiceCASID(_ casID: CASIDInfo) throws -> ObjectID {
        let onDiskID = try self.objectID(forDigest: casID.onDiskID)
        let serviceID = casID.hasServiceID ? casID.serviceID : casID.onDiskID
        let unmaterialServiceID = UnmaterializedServiceID(
            onDiskID: onDiskID,
            serviceID: serviceID,
            isPackedObject: casID.isPackedObject,
            transferByFile: casID.transferByFile
        )
        try self.putUnmaterializedServiceID(unmaterialServiceID)
        return onDiskID
    }

    fileprivate func importBlob(_ blob: Blob) throws -> ObjectID {
        switch blob.contents! {
        case .embeddedData(let data):
            return try data.withUnsafeBytes({ try self.store($0) })
        case .casID(let casID):
            return try importServiceCASID(casID)
        }
    }

    public func makePackedCASObject(from root: LoadedObject) throws -> Data {
        return try _makePackedCASObject(from: root).serializedData()
    }

    fileprivate func _makePackedCASObject(from root: LoadedObject) throws -> PackedCASObject {
        var nodesToVisit: [ObjectID] = Array(root.refs)
        var loadedNodes: [LoadedObject] = [root]
        var nodesIndex: [ObjectID: Int] = [:]
        while let id = nodesToVisit.popLast() {
            guard nodesIndex[id] == nil else { continue }
            guard let obj = try self.loadObject(id) else {
                throw CompilationCacheError(
                    "makePackedCASObject: missing object for ID: \(id.getFullyPrintedID(db: self))"
                )
            }
            nodesIndex[id] = loadedNodes.count
            loadedNodes.append(obj)
            nodesToVisit += obj.refs
        }
        let packedNodes = loadedNodes.map { obj in
            PackedCASObject.PackedNode.with {
                $0.data = Data(obj.data)
                $0.refs = obj.refs.map { Int32(nodesIndex[$0]!) }
            }
        }
        return PackedCASObject.with {
            $0.nodes = packedNodes
        }
    }

    public func importPackedObject(_ serializedObj: Data) throws -> ObjectID {
        let packedObject = try PackedCASObject(serializedBytes: serializedObj)
        return try _importPackedObject(packedObject)
    }

    fileprivate func _importPackedObject(_ packedObj: PackedCASObject) throws -> ObjectID {
        typealias PackedNode = PackedCASObject.PackedNode
        let nodes = packedObj.nodes
        var importedIDs = [ObjectID?](repeating: nil, count: nodes.count)

        struct Cursor {
            let nodeIdx: Int
            var refIdx: Int
        }
        var cursorStack: [Cursor] = []
        var IDStack: [ObjectID] = []

        func enqueue(nodeIdx: Int) {
            cursorStack.append(Cursor(nodeIdx: nodeIdx, refIdx: 0))
        }
        enqueue(nodeIdx: 0)

        while !cursorStack.isEmpty {
            if cursorStack.last!.refIdx == nodes[cursorStack.last!.nodeIdx].refs.count {
                let cursor = cursorStack.popLast()!
                let refsCount = nodes[cursor.nodeIdx].refs.count
                assert(IDStack.count >= refsCount)
                let refs = Array(IDStack.dropFirst(IDStack.count - refsCount))
                IDStack.removeLast(refsCount)
                let id = try self.store(refs: refs, data: nodes[cursor.nodeIdx].data)
                IDStack.append(id)
                importedIDs[cursor.nodeIdx] = id
                continue
            }

            let nodeIdx = Int(nodes[cursorStack.last!.nodeIdx].refs[cursorStack.last!.refIdx])
            cursorStack[cursorStack.count - 1].refIdx += 1
            if let id = importedIDs[nodeIdx] {
                IDStack.append(id)
            } else {
                enqueue(nodeIdx: nodeIdx)
            }
        }

        assert(IDStack.count == 1)
        return IDStack.first!
    }

    fileprivate func importCASBlob(_ casBlob: CASBlob, id: ObjectID) throws {
        switch casBlob.blob.contents! {
        case .data(let data):
            return try self.store(knownID: id, refs: [], data: data)
        case .filePath(let path):
            defer {
                try? FileManager.default.removeItem(atPath: path)
            }
            try self.storeFile(knownID: id, filePath: path)
        }
    }
}

extension UnsafeRawBufferPointer {
    fileprivate var isEmbeddable: Bool {
        return self.count <= 2 * 65;
    }
}

extension CASBlob {
    func takeData() throws -> Data {
        switch self.blob.contents! {
        case .data(let data):
            return data
        case .filePath(let path):
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            try FileManager.default.removeItem(atPath: path)
            return data
        }
    }
}

func copyAndRemoveNulTermination(
    _ filePath: String,
    dirPath: String,
    newFileSize: Int
) throws -> String {
    let copyPath = "\(dirPath)/temp-\(UUID().uuidString).copy"
    try cloneOrCopyFile(from: filePath, to: copyPath)

    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: copyPath))
    try handle.truncate(atOffset: UInt64(newFileSize))
    try handle.close()
    return copyPath
}

func copyWithHardLink(
    _ filePath: String,
    dirPath: String
) throws -> String {
    let filename = URL(fileURLWithPath: filePath, isDirectory: false).lastPathComponent
    let destPath = "\(dirPath)/temp-\(UUID().uuidString)-\(filename).lnk"
    try linkOrCopyFile(from: filePath, to: destPath)
    return destPath
}

#endif  // GRPCSupport
