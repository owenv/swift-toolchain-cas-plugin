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

// The plugin reaches its service over a Unix domain socket.
#if GRPCSupport

#if !os(Windows)

import Dispatch
import Foundation
import LLOnDiskCAS
import Synchronization
import Testing

@testable import ToolchainCASPlugin

/// Drives the real gRPC client against `MockCacheService` over a Unix domain
/// socket.
struct CacheServiceClientTests {
    private struct Fixture {
        let db: LLOnDiskCAS
        let cache: CacheServiceClient
        let session: ServiceSession
        let service: MockCacheService
        var store: MockCacheStore { service.store }
    }

    private func withFixture(
        _ name: String,
        _ body: (Fixture) async throws -> Void
    ) async throws {
        let tmpDir = NSTemporaryDirectory() + "/CacheServiceClientTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }

        let service = try await MockCacheService(scratchDirectory: tmpDir)
        let dbPath = tmpDir + "/cas"
        let db = try LLOnDiskCAS(path: dbPath)
        let cache = try CacheServiceClient(
            ondiskDB: db.unmanaged,
            ondiskPath: dbPath,
            servicePath: service.socketPath
        )

        do {
            try await body(
                Fixture(db: db, cache: cache, session: try cache.session(), service: service)
            )
        } catch {
            await service.shutdown()
            throw error
        }
        await service.shutdown()
    }

    /// Action cache keys must be `UnmanagedLLOnDiskCAS.digestSize` bytes; a
    /// shorter key trips an assertion inside LLVM's trie.
    private func digestKey(_ label: String, in db: LLOnDiskCAS) -> Data {
        Data(db.unmanaged.withDigestForObject(refs: [], data: label.utf8) { Array($0) })
    }

    // MARK: CAS save and load

    @Test func saveUploadsInlineData() async throws {
        try await withFixture(#function) { f in
            let payload = Data("small payload".utf8)
            let serviceID = try await f.session.casSave(payload)

            #expect(f.store.saveCount == 1)
            #expect(f.store.storedObject(serviceID) == payload)
        }
    }

    @Test func saveIsContentAddressedByTheService() async throws {
        try await withFixture(#function) { f in
            let first = try await f.session.casSave(Data("same".utf8))
            let second = try await f.session.casSave(Data("same".utf8))
            #expect(first == second)
            #expect(f.store.objectCount == 1)
            #expect(f.store.saveCount == 2)
        }
    }

    @Test func saveOfSmallObjectDoesNotTransferByFile() async throws {
        try await withFixture(#function) { f in
            let payload = [UInt8](repeating: 0x11, count: 1024)
            let obj = try #require(f.db.loadObject(try f.db.store(payload)))

            let (serviceID, transferByFile) = try await f.session.casSave(obj)
            #expect(!transferByFile)
            #expect(f.store.storedObject(serviceID) == Data(payload))
        }
    }

    /// Uploaded by path, and without the CAS file's trailing NUL.
    @Test func saveOfFileBackedObjectTransfersByFile() async throws {
        try await withFixture(#function) { f in
            let payload = (0..<(64 * 1024)).map { UInt8($0 % 256) }
            let obj = try #require(f.db.loadObject(try f.db.store(payload)))
            #expect(obj.internalFileBackedData.filePath != nil, "expected a file-backed object")

            let (serviceID, transferByFile) = try await f.session.casSave(obj)
            #expect(transferByFile)
            #expect(
                f.store.storedObject(serviceID) == Data(payload),
                "the trailing NUL must not reach the service"
            )
        }
    }

    @Test func saveCleansUpItsTemporaryFile() async throws {
        try await withFixture(#function) { f in
            let payload = (0..<(64 * 1024)).map { UInt8($0 % 256) }
            let obj = try #require(f.db.loadObject(try f.db.store(payload)))
            _ = try await f.session.casSave(obj)

            let leftovers = try FileManager.default
                .contentsOfDirectory(atPath: f.cache.ondiskPath)
                .filter { $0.hasPrefix("temp-") }
            #expect(leftovers == [], "upload scratch files should be removed")
        }
    }

    @Test func loadReturnsInlineData() async throws {
        try await withFixture(#function) { f in
            let payload = Data("downloaded".utf8)
            let serviceID = f.store.seedObject(payload)
            let unmaterialized = UnmaterializedServiceID(
                onDiskID: try f.db.store(payload),
                serviceID: serviceID,
                isPackedObject: false,
                transferByFile: false
            )

            let loaded = try await f.session.casLoadData(unmaterialized)
            #expect(loaded == payload)
            #expect(f.store.loadCount == 1)
        }
    }

    /// The service replies with a path; the client reads then deletes it.
    @Test func loadByFileConsumesTheServedFile() async throws {
        try await withFixture(#function) { f in
            let payload = Data((0..<4096).map { UInt8($0 % 256) })
            let serviceID = f.store.seedObject(payload)
            let unmaterialized = UnmaterializedServiceID(
                onDiskID: try f.db.store(payload),
                serviceID: serviceID,
                isPackedObject: false,
                transferByFile: true
            )

            let loaded = try await f.session.casLoadData(unmaterialized)
            #expect(loaded == payload)

            let served = f.store.writtenFiles
            #expect(served.count == 1)
            #expect(
                !FileManager.default.fileExists(atPath: try #require(served.first)),
                "the served file should be removed once read"
            )
        }
    }

    @Test func loadReportsAMissAsNil() async throws {
        try await withFixture(#function) { f in
            let unmaterialized = UnmaterializedServiceID(
                onDiskID: try f.db.store("absent".utf8),
                serviceID: Data("no-such-object".utf8),
                isPackedObject: false,
                transferByFile: false
            )
            let loaded = try await f.session.casLoadData(unmaterialized)
            #expect(loaded == nil)
        }
    }

    @Test func loadIDMaterializesIntoTheOnDiskCAS() async throws {
        try await withFixture(#function) { f in
            let payload = Data("materialize me".utf8)
            let serviceID = f.store.seedObject(payload)

            // Compute the on-disk ID without storing the object.
            let onDiskID = try f.db.objectID(
                forDigest: f.db.unmanaged.withDigestForObject(refs: [], data: payload) { Array($0) }
            )
            #expect(!f.db.contains(id: onDiskID))

            let unmaterialized = UnmaterializedServiceID(
                onDiskID: onDiskID,
                serviceID: serviceID,
                isPackedObject: false,
                transferByFile: false
            )
            let materialized = try await f.session.casLoadID(unmaterialized)
            #expect(materialized == onDiskID)
            #expect(f.db.contains(id: onDiskID))
            #expect(try #require(try f.db.loadObject(onDiskID)).copyData() == Array(payload))
        }
    }

    // MARK: Action cache

    @Test func cachePutUploadsTheValueAndItsReferences() async throws {
        try await withFixture(#function) { f in
            let leaf = try f.db.store("leaf".utf8)
            let root = try f.db.store(refs: [leaf], data: "root".utf8)
            let key = digestKey("cache-key", in: f.db)

            try await f.session.cachePut(key: key, value: root)

            #expect(f.store.putValueCount == 1)
            let entries = try #require(f.store.storedValue(forKey: key))
            #expect(entries["value"] != nil, "the value is stored under the 'value' entry")
        }
    }

    /// The point of the cache service: a get on a second, empty CAS rebuilds it.
    @Test func cacheGetRebuildsTheValueInAnEmptyCAS() async throws {
        try await withFixture(#function) { f in
            let leaf = try f.db.store("leaf".utf8)
            let root = try f.db.store(refs: [leaf], data: "root".utf8)
            let key = digestKey("shared-key", in: f.db)
            try await f.session.cachePut(key: key, value: root)

            // A fresh CAS, as a different machine would have.
            let otherPath = f.cache.ondiskPath + "-other"
            let other = try LLOnDiskCAS(path: otherPath)
            let otherCache = try CacheServiceClient(
                ondiskDB: other.unmanaged,
                ondiskPath: otherPath,
                servicePath: f.service.socketPath
            )
            let otherSession = try otherCache.session()

            let fetched = try await otherSession.cacheGet(key: key)
            let rebuilt = try #require(fetched)
            #expect(
                rebuilt.getFullyPrintedID(db: other) == root.getFullyPrintedID(db: f.db)
            )
            #expect(try #require(try other.loadObject(rebuilt)).copyData() == Array("root".utf8))

            // The lookup is also written through to the on-disk action cache.
            let cached = try key.withUnsafeBytes { buf in
                try other.unmanaged.cacheGet(key: buf.bindMemory(to: UInt8.self))
            }
            #expect(cached == rebuilt)
        }
    }

    @Test func cacheGetReportsAMissAsNil() async throws {
        try await withFixture(#function) { f in
            let miss = try await f.session.cacheGet(key: digestKey("absent", in: f.db))
            #expect(miss == nil)
            #expect(f.store.getValueCount == 1)
        }
    }

    // MARK: Errors

    @Test func serviceErrorOnSaveSurfacesItsDescription() async throws {
        try await withFixture(#function) { f in
            f.store.setBehavior(.respondWithError("disk is full"))
            await #expect(throws: CompilationCacheError("disk is full")) {
                try await f.session.casSave(Data("payload".utf8))
            }
        }
    }

    @Test func serviceErrorOnLoadSurfacesItsDescription() async throws {
        try await withFixture(#function) { f in
            let serviceID = f.store.seedObject(Data("payload".utf8))
            f.store.setBehavior(.respondWithError("corrupt object"))
            let unmaterialized = UnmaterializedServiceID(
                onDiskID: try f.db.store("payload".utf8),
                serviceID: serviceID,
                isPackedObject: false,
                transferByFile: false
            )
            await #expect(throws: CompilationCacheError("corrupt object")) {
                try await f.session.casLoadData(unmaterialized)
            }
        }
    }

    @Test func serviceErrorOnCacheGetSurfacesItsDescription() async throws {
        try await withFixture(#function) { f in
            f.store.setBehavior(.respondWithError("key-value store offline"))
            await #expect(throws: CompilationCacheError("key-value store offline")) {
                try await f.session.cacheGet(key: digestKey("key", in: f.db))
            }
        }
    }

    /// A miss would silently poison the cache.
    @Test func rpcFailureIsNotMistakenForAMiss() async throws {
        try await withFixture(#function) { f in
            f.store.setBehavior(.failRPC)
            let error = await #expect(throws: (any Error).self) {
                try await f.session.cacheGet(key: digestKey("key", in: f.db))
            }
            #expect(!(error is CompilationCacheError), "expected the gRPC error")
        }
    }

    @Test func unreachableServiceFailsOnFirstCall() async throws {
        let tmpDir = NSTemporaryDirectory() + "/CacheServiceClientTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }

        let db = try LLOnDiskCAS(path: tmpDir + "/cas")
        let cache = try CacheServiceClient(
            ondiskDB: db.unmanaged,
            ondiskPath: tmpDir,
            servicePath: MockCacheService.makeSocketPath()
        )
        let session = try cache.session()

        // Any error is fine; the point is that it is reported, not swallowed.
        await #expect(throws: (any Error).self) {
            try await session.cacheGet(key: digestKey("key", in: db))
        }
    }

    // MARK: Packed objects

    @Test func packedObjectMakesTheRoundTripThroughTheService() async throws {
        try await withFixture(#function) { f in
            let leaf = try f.db.store("leaf".utf8)
            let mid = try f.db.store(refs: [leaf], data: "mid".utf8)
            let root = try f.db.store(refs: [mid], data: "root".utf8)

            let packed = try f.db.unmanaged.makePackedCASObject(
                from: try #require(try f.db.loadObject(root))
            )
            let serviceID = try await f.session.casSave(packed)

            let otherPath = f.cache.ondiskPath + "-other"
            let other = try LLOnDiskCAS(path: otherPath)
            let otherSession = try CacheServiceClient(
                ondiskDB: other.unmanaged,
                ondiskPath: otherPath,
                servicePath: f.service.socketPath
            ).session()

            let unmaterialized = UnmaterializedServiceID(
                onDiskID: try other.objectID(forDigest: Array(root.getDigest(db: f.db))),
                serviceID: serviceID,
                isPackedObject: true,
                transferByFile: false
            )
            let loaded = try await otherSession.materialize(unmaterialized)
            let imported = try #require(loaded)
            #expect(
                imported.getFullyPrintedID(db: other) == root.getFullyPrintedID(db: f.db)
            )
            #expect(try #require(try other.loadObject(imported)).copyData() == Array("root".utf8))
        }
    }

    // MARK: Concurrency

    @Test func concurrentSavesAllComplete() async throws {
        try await withFixture(#function) { f in
            let payloads = (0..<64).map { Data("payload-\($0)".utf8) }
            let session = f.session
            let ids = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                for (index, payload) in payloads.enumerated() {
                    group.addTask { (index, try await session.casSave(payload)) }
                }
                var out = [Int: Data]()
                for try await (index, id) in group { out[index] = id }
                return out
            }

            #expect(ids.count == payloads.count)
            #expect(f.store.objectCount == payloads.count)
            for (index, payload) in payloads.enumerated() {
                #expect(f.store.storedObject(try #require(ids[index])) == payload)
            }
        }
    }

    /// `llcas_cancellable_cancel` relies on the client giving up on its own
    /// rather than waiting for the service to answer.
    @Test func cancellationAbortsAnInFlightCall() async throws {
        let serviceDelay = Duration.seconds(30)
        try await withFixture(#function) { f in
            f.store.setBehavior(.delay(serviceDelay))
            let session = f.session
            let key = digestKey("key", in: f.db)

            let task: ServiceOperation<ObjectID?> = try OperationTracker().start {
                try await session.cacheGet(key: key)
            }
            // Give the call time to reach the service before cancelling.
            try await Task.sleep(for: .milliseconds(100))

            let cancelledAt = ContinuousClock.now
            task.cancel()
            // Either a CancellationError or a cancelled RPC status is correct.
            await #expect(throws: (any Error).self) {
                try await withCheckedThrowingContinuation { continuation in
                    task.onComplete { continuation.resume(with: $0) }
                }
            }
            let elapsed = ContinuousClock.now - cancelledAt
            #expect(
                elapsed < serviceDelay / 2,
                "cancellation should not wait for the service to reply"
            )
        }
    }

    // MARK: The synchronous bridge

    /// The whole path a synchronous entry point takes: build the task, block a
    /// non-cooperative thread on it, get a real RPC result back.
    @MainActor
    @Test func synchronousWaitDrivesARealRPC() throws {
        let tmpDir = NSTemporaryDirectory() + "/CacheServiceClientTests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: tmpDir) }

        // Not an async test method, and isolated to the main actor so that
        // `wait()` blocks an ordinary thread just as the C entry points do. The
        // tasks are detached so that they don't need the blocked main actor.
        let ready = DispatchSemaphore(value: 0)
        let box = ServiceBox()
        Task.detached {
            box.service = try? await MockCacheService(scratchDirectory: tmpDir)
            ready.signal()
        }
        try #require(ready.wait(timeout: .now() + 30) == .success, "mock service did not start")
        let service = try #require(box.service, "mock service did not start")
        defer {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await service.shutdown(); done.signal()
            }
            _ = done.wait(timeout: .now() + 30)
        }

        let options = CASOptions()
        options.dbPath = tmpDir + "/cas"
        try options.setOption(name: "service-path", value: service.socketPath)
        let db = try LLOnDiskCAS(path: options.onDiskCASPath())
        let cache = try UnmanagedCompilationCache.create(opts: options)
        defer { cache.dispose() }

        let root = try db.store("synchronous".utf8)
        let key = [UInt8](digestKey("sync-key", in: db))

        // Upload through the synchronous put, blocking on the task.
        try key.withUnsafeBufferPointer { keyBuf in
            let upload = try #require(
                try cache.cachePutGlobally(key: keyBuf, value: root, globally: true)
            )
            try upload.wait()
        }
        #expect(service.store.putValueCount == 1)

        // And read it back through the synchronous get.
        try key.withUnsafeBufferPointer { keyBuf in
            switch try cache.cacheGetGlobally(key: keyBuf, globally: true) {
            case .onDisk(let id):
                // Already satisfied from the on-disk CAS by the put above.
                #expect(id == root)
            case .service(let task):
                #expect(try task.wait() == root)
            }
        }
    }

    private final class ServiceBox: Sendable {
        private let value = Mutex<MockCacheService?>(nil)
        var service: MockCacheService? {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
    }
}

#endif

#endif  // GRPCSupport
