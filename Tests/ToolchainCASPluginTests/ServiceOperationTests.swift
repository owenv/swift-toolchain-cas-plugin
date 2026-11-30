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

import Dispatch
import Synchronization
import Testing

@testable import ToolchainCASPlugin

// These block the calling thread on work running in Swift concurrency, as the
// C entry points do. Run them on the main actor rather than on a cooperative
// thread that the work may need.
@MainActor
struct ServiceOperationTests {
    private struct TestError: Error, Equatable {
        let value: Int
    }

    private func begin<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) throws -> ServiceOperation<Value> {
        try OperationTracker().start(work)
    }

    // MARK: wait

    @Test func waitReturnsValue() throws {
        #expect(try begin { 42 }.wait() == 42)
    }

    @Test func waitRethrows() throws {
        let operation: ServiceOperation<Int> = try begin { throw TestError(value: 7) }
        #expect(throws: TestError(value: 7)) { try operation.wait() }
    }

    @Test func waitBlocksUntilTheWorkFinishes() throws {
        let startedAt = DispatchTime.now()
        let operation = try begin {
            try await Task.sleep(for: .milliseconds(100))
            return "done"
        }
        #expect(try operation.wait() == "done")

        let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
        #expect(
            elapsed >= 90_000_000,
            "wait() returned before the work had finished"
        )
    }

    @Test func waitIsRepeatable() throws {
        let operation = try begin { 5 }
        #expect(try operation.wait() == 5)
        #expect(try operation.wait() == 5)
    }

    @Test func concurrentWaitsDoNotDeadlock() throws {
        let operations = try (0..<32).map { index in try begin { index * 2 } }
        let results = Mutex<[Int: Int]>([:])

        DispatchQueue.concurrentPerform(iterations: operations.count) { index in
            let value = (try? operations[index].wait()) ?? -1
            results.withLock { $0[index] = value }
        }

        let collected = results.withLock { $0 }
        #expect(collected.count == operations.count)
        for index in 0..<operations.count {
            #expect(collected[index] == index * 2)
        }
    }

    // MARK: onComplete

    @Test func onCompleteDeliversSuccess() throws {
        let delivered = DispatchSemaphore(value: 0)
        try begin { "value" }.onComplete { result in
            #expect((try? result.get()) == "value")
            delivered.signal()
        }
        #expect(delivered.wait(timeout: .now() + 5) == .success, "callback ran")
    }

    @Test func onCompleteDeliversFailure() throws {
        let operation: ServiceOperation<Int> = try begin { throw TestError(value: 3) }
        let delivered = DispatchSemaphore(value: 0)
        operation.onComplete { result in
            switch result {
            case .success(let value):
                Issue.record("expected a failure, got \(value)")
            case .failure(let error):
                #expect(error as? TestError == TestError(value: 3))
            }
            delivered.signal()
        }
        #expect(delivered.wait(timeout: .now() + 5) == .success, "callback ran")
    }

    @Test func onCompleteAfterCompletionStillDelivers() throws {
        let operation = try begin { "late" }
        #expect(try operation.wait() == "late")

        let delivered = DispatchSemaphore(value: 0)
        operation.onComplete { result in
            #expect((try? result.get()) == "late")
            delivered.signal()
        }
        #expect(delivered.wait(timeout: .now() + 5) == .success, "callback ran")
    }

    // MARK: cancel

    @Test func cancelStopsWorkInFlight() throws {
        let started = DispatchSemaphore(value: 0)
        let operation: ServiceOperation<Int> = try begin {
            started.signal()
            try await Task.sleep(for: .seconds(60))
            return 1
        }
        started.wait()

        operation.cancel()
        #expect(throws: CancellationError.self) { try operation.wait() }
    }

    /// `llcas_cancellable_cancel` may arrive after the work has finished.
    @Test func cancelAfterCompletionIsHarmless() throws {
        let operation = try begin { 5 }
        #expect(try operation.wait() == 5)
        operation.cancel()
        #expect(try operation.wait() == 5)
    }

    // MARK: drain

    @Test func drainWaitsForOutstandingWork() throws {
        let tracker = OperationTracker()
        let started = Mutex(0)
        let finished = Mutex(0)

        for _ in 0..<16 {
            _ = try tracker.start { () -> Int in
                started.withLock { $0 += 1 }
                defer { finished.withLock { $0 += 1 } }
                try? await Task.sleep(for: .seconds(30))
                return 0
            }
        }

        tracker.drain()
        #expect(
            finished.withLock { $0 } == started.withLock { $0 },
            "drain() returned while work was still running"
        )
    }

    @Test func drainCancelsOutstandingWork() throws {
        let tracker = OperationTracker()
        let operation: ServiceOperation<Int> = try tracker.start {
            try await Task.sleep(for: .seconds(60))
            return 1
        }

        let startedAt = DispatchTime.now()
        tracker.drain()
        let elapsed = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
        #expect(elapsed < 5_000_000_000, "drain() waited instead of cancelling")

        #expect(throws: (any Error).self) { try operation.wait() }
    }

    @Test func drainIsIdempotentAndRefusesNewWork() throws {
        let tracker = OperationTracker()
        _ = try tracker.start { 1 }
        tracker.drain()
        tracker.drain()

        #expect(throws: CompilationCacheError.self) { try tracker.start { 2 } }
    }

    @Test func drainWithNothingOutstandingReturnsImmediately() throws {
        let tracker = OperationTracker()
        let startedAt = DispatchTime.now()
        tracker.drain()
        #expect(
            DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds < 2_000_000_000
        )
    }

    @Test func trackersAreIndependent() throws {
        let first = OperationTracker()
        let second = OperationTracker()

        let ongoing: ServiceOperation<Int> = try second.start {
            try await Task.sleep(for: .milliseconds(400))
            return 7
        }
        _ = try first.start { 1 }

        first.drain()
        // The other tracker's work is untouched and still completes.
        #expect(try ongoing.wait() == 7)
        second.drain()
    }
}
