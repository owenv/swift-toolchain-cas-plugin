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

#if !os(Windows)

import CompilationCacheServiceModel
import Foundation
import GRPCCore
import GRPCNIOTransportHTTP2Posix
import Synchronization

/// Storage and behavior for `MockCacheService`.
final class MockCacheStore: Sendable {
    struct Failure: Error {
        let description: String
    }

    /// What the service should do instead of answering normally.
    enum Behavior: Sendable {
        case normal
        /// Reply with a `ResponseError` in the response body.
        case respondWithError(String)
        /// Report every load and lookup as a miss.
        case reportNotFound
        /// Fail the RPC itself.
        case failRPC
        /// Answer, but only after the given delay.
        case delay(Duration)
    }

    private struct State {
        var objects: [Data: Data] = [:]
        var idsByContent: [Data: Data] = [:]
        var values: [Data: [String: Data]] = [:]
        var behavior: Behavior = .normal
        var saveCount = 0
        var loadCount = 0
        var putValueCount = 0
        var getValueCount = 0
        /// Files handed to the client for `writeToDisk` loads.
        var writtenFiles: [String] = []
    }

    private let state = Mutex(State())

    /// Where `writeToDisk` responses put their files.
    let scratchDirectory: String

    init(scratchDirectory: String) {
        self.scratchDirectory = scratchDirectory
    }

    // MARK: Test control

    func setBehavior(_ behavior: Behavior) {
        state.withLock { $0.behavior = behavior }
    }

    var saveCount: Int { state.withLock { $0.saveCount } }
    var loadCount: Int { state.withLock { $0.loadCount } }
    var putValueCount: Int { state.withLock { $0.putValueCount } }
    var getValueCount: Int { state.withLock { $0.getValueCount } }
    var objectCount: Int { state.withLock { $0.objects.count } }
    var writtenFiles: [String] { state.withLock { $0.writtenFiles } }

    /// The bytes stored under `id`, as the service sees them.
    func storedObject(_ id: Data) -> Data? {
        state.withLock { $0.objects[id] }
    }

    func storedValue(forKey key: Data) -> [String: Data]? {
        state.withLock { $0.values[key] }
    }

    /// Puts an object into the service directly, as another client would have.
    @discardableResult
    func seedObject(_ contents: Data) -> Data {
        store(contents)
    }

    func seedValue(_ entries: [String: Data], forKey key: Data) {
        state.withLock { $0.values[key] = entries }
    }

    // MARK: Service behavior

    /// Stores `contents` and returns its ID, content-addressed by remembering
    /// which ID each distinct payload already got. A real service would hash.
    private func store(_ contents: Data) -> Data {
        state.withLock { state in
            if let existing = state.idsByContent[contents] { return existing }
            let id = Data("mock-object-\(state.idsByContent.count)".utf8)
            state.idsByContent[contents] = id
            state.objects[id] = contents
            return id
        }
    }

    private func behaviorForThisCall() async throws -> Behavior {
        let behavior = state.withLock { $0.behavior }
        if case .delay(let duration) = behavior {
            try await Task.sleep(for: duration)
        }
        if case .failRPC = behavior {
            throw RPCError(code: .unavailable, message: "mock service is unavailable")
        }
        return behavior
    }

    fileprivate func save(
        _ blob: CompilationCacheService_Cas_V1_CASBlob
    ) async throws
        -> CompilationCacheService_Cas_V1_CASSaveResponse
    {
        let behavior = try await behaviorForThisCall()
        state.withLock { $0.saveCount += 1 }

        if case .respondWithError(let message) = behavior {
            return .with { $0.error = .with { $0.description_p = message } }
        }

        let contents: Data
        switch blob.blob.contents {
        case .data(let data):
            contents = data
        case .filePath(let path):
            contents = try Data(contentsOf: URL(fileURLWithPath: path))
        case nil:
            throw Failure(description: "save with no contents")
        }

        return .with { $0.casID = .with { $0.id = store(contents) } }
    }

    fileprivate func load(
        _ request: CompilationCacheService_Cas_V1_CASLoadRequest
    ) async throws
        -> CompilationCacheService_Cas_V1_CASLoadResponse
    {
        let behavior = try await behaviorForThisCall()
        state.withLock { $0.loadCount += 1 }

        if case .respondWithError(let message) = behavior {
            return .with {
                $0.outcome = .error
                $0.error = .with { $0.description_p = message }
            }
        }
        if case .reportNotFound = behavior {
            return .with { $0.outcome = .objectNotFound }
        }

        guard let contents = state.withLock({ $0.objects[request.casID.id] }) else {
            return .with { $0.outcome = .objectNotFound }
        }

        let bytes: CompilationCacheService_Cas_V1_CASBytes
        if request.writeToDisk {
            let path = scratchDirectory + "/served-\(UUID().uuidString).bin"
            try contents.write(to: URL(fileURLWithPath: path))
            state.withLock { $0.writtenFiles.append(path) }
            bytes = .with { $0.filePath = path }
        } else {
            bytes = .with { $0.data = contents }
        }
        return .with {
            $0.outcome = .success
            $0.data = .with { $0.blob = bytes }
        }
    }

    fileprivate func putValue(
        _ request: CompilationCacheService_Keyvalue_V1_PutValueRequest
    )
        async throws -> CompilationCacheService_Keyvalue_V1_PutValueResponse
    {
        let behavior = try await behaviorForThisCall()
        state.withLock { $0.putValueCount += 1 }

        if case .respondWithError(let message) = behavior {
            return .with { $0.error = .with { $0.description_p = message } }
        }
        state.withLock { $0.values[request.key] = request.value.entries }
        return CompilationCacheService_Keyvalue_V1_PutValueResponse()
    }

    fileprivate func getValue(
        _ request: CompilationCacheService_Keyvalue_V1_GetValueRequest
    )
        async throws -> CompilationCacheService_Keyvalue_V1_GetValueResponse
    {
        let behavior = try await behaviorForThisCall()
        state.withLock { $0.getValueCount += 1 }

        if case .respondWithError(let message) = behavior {
            return .with {
                $0.outcome = .error
                $0.error = .with { $0.description_p = message }
            }
        }
        if case .reportNotFound = behavior {
            return .with { $0.outcome = .keyNotFound }
        }

        guard let entries = state.withLock({ $0.values[request.key] }) else {
            return .with { $0.outcome = .keyNotFound }
        }
        return .with {
            $0.outcome = .success
            $0.value = .with { $0.entries = entries }
        }
    }
}

// MARK: - Service adapters

/// One type cannot conform to both service protocols: each supplies its own
/// `registerMethods(with:)`.
private struct MockCASDBService: CompilationCacheService_Cas_V1_CASDBService.SimpleServiceProtocol {
    let store: MockCacheStore

    func save(
        request: CompilationCacheService_Cas_V1_CASSaveRequest,
        context: ServerContext
    ) async throws -> CompilationCacheService_Cas_V1_CASSaveResponse {
        try await store.save(request.data)
    }

    func load(
        request: CompilationCacheService_Cas_V1_CASLoadRequest,
        context: ServerContext
    ) async throws -> CompilationCacheService_Cas_V1_CASLoadResponse {
        try await store.load(request)
    }

    // The plugin only uses Load and Save.
    func get(
        request: CompilationCacheService_Cas_V1_CASGetRequest,
        context: ServerContext
    ) async throws -> CompilationCacheService_Cas_V1_CASGetResponse {
        throw RPCError(code: .unimplemented, message: "Get is unused by the plugin")
    }

    func put(
        request: CompilationCacheService_Cas_V1_CASPutRequest,
        context: ServerContext
    ) async throws -> CompilationCacheService_Cas_V1_CASPutResponse {
        throw RPCError(code: .unimplemented, message: "Put is unused by the plugin")
    }
}

private struct MockKeyValueService:
    CompilationCacheService_Keyvalue_V1_KeyValueDB.SimpleServiceProtocol
{
    let store: MockCacheStore

    func putValue(
        request: CompilationCacheService_Keyvalue_V1_PutValueRequest,
        context: ServerContext
    ) async throws -> CompilationCacheService_Keyvalue_V1_PutValueResponse {
        try await store.putValue(request)
    }

    func getValue(
        request: CompilationCacheService_Keyvalue_V1_GetValueRequest,
        context: ServerContext
    ) async throws -> CompilationCacheService_Keyvalue_V1_GetValueResponse {
        try await store.getValue(request)
    }
}

// MARK: - Harness

/// Runs a `MockCacheStore` on a Unix domain socket for the duration of a test.
final class MockCacheService: Sendable {
    let store: MockCacheStore
    let socketPath: String

    private let server: GRPCServer<HTTP2ServerTransport.Posix>
    private let serving: Task<Void, Error>

    /// Socket paths are limited to ~104 bytes, which the per-test temporary
    /// directory can exceed on Darwin, so this uses the shortest usable root.
    static func makeSocketPath() -> String {
        let root =
            FileManager.default.fileExists(atPath: "/tmp")
            ? "/tmp" : NSTemporaryDirectory()
        return "\(root)/tcp-mock-\(UUID().uuidString.prefix(8)).sock"
            .replacingOccurrences(of: "//", with: "/")
    }

    init(scratchDirectory: String, socketPath: String = MockCacheService.makeSocketPath()) async throws {
        self.store = MockCacheStore(scratchDirectory: scratchDirectory)
        self.socketPath = socketPath

        let transport = HTTP2ServerTransport.Posix(
            address: .unixDomainSocket(path: socketPath),
            transportSecurity: .plaintext
        )
        self.server = GRPCServer(
            transport: transport,
            services: [MockCASDBService(store: store), MockKeyValueService(store: store)]
        )
        let server = self.server
        self.serving = Task { try await server.serve() }
        // Returns once the socket is bound.
        _ = try await transport.listeningAddress
    }

    func shutdown() async {
        server.beginGracefulShutdown()
        // Graceful shutdown waits for in-flight handlers, which a test that
        // cancelled a slow call would sit through, so stop abruptly instead.
        serving.cancel()
        _ = try? await serving.value
        try? FileManager.default.removeItem(atPath: socketPath)
    }
}

#endif

#endif  // GRPCSupport
