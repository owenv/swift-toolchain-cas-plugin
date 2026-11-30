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

protocol Cancellable {
    func cancel()
}

/// Represents in-flight work against the cache service with cooperative
/// cancellation.
final class ServiceOperation<Value: Sendable>: Sendable, Cancellable {
    private enum State {
        case pending(completion: (@Sendable (Result<Value, Error>) -> Void)?)
        case done(Result<Value, Error>)
    }

    private let state = Mutex<State>(.pending(completion: nil))
    private let task = Mutex<Task<Void, Never>?>(nil)
    private let cancelRequested = Mutex(false)
    /// Opened once the result is available, and left open.
    private let finished = DispatchSemaphore(value: 0)

    fileprivate init() {}

    /// Starts the work. `whenFinished` runs last, after any completion handler.
    fileprivate func start(
        _ work: @escaping @Sendable () async throws -> Value,
        whenFinished: @escaping @Sendable () -> Void
    ) {
        let started = Task<Void, Never> { [self] in
            let result: Result<Value, Error>
            do {
                result = .success(try await work())
            } catch {
                result = .failure(error)
            }
            publish(result)
            whenFinished()
        }
        task.withLock { $0 = started }
        // A cancel that arrived before the handle was stored still has to land.
        if cancelRequested.withLock({ $0 }) {
            started.cancel()
        }
    }

    func cancel() {
        cancelRequested.withLock { $0 = true }
        task.withLock { $0 }?.cancel()
    }

    /// Delivers the result, immediately if it has already arrived.
    func onComplete(_ body: @escaping @Sendable (Result<Value, Error>) -> Void) {
        let alreadyDone: Result<Value, Error>? = state.withLock { state in
            switch state {
            case .pending:
                state = .pending(completion: body)
                return nil
            case .done(let result):
                return result
            }
        }
        if let alreadyDone {
            body(alreadyDone)
        }
    }

    /// Blocks the calling thread until the operation finishes.
    ///
    /// The synchronous plugin entry points are called from the host's own threads,
    /// which are not Swift concurrency threads, so blocking them is safe. Calling
    /// this from inside a task would block a cooperative thread.
    func wait() throws -> Value {
        if let result = currentResult() {
            return try result.get()
        }
        finished.wait()
        finished.signal()
        guard let result = currentResult() else {
            preconditionFailure("signalled completion without publishing a result")
        }
        return try result.get()
    }

    private func currentResult() -> Result<Value, Error>? {
        state.withLock { state in
            guard case .done(let result) = state else { return nil }
            return result
        }
    }

    private func publish(_ result: Result<Value, Error>) {
        let completion: (@Sendable (Result<Value, Error>) -> Void)? = state.withLock { state in
            switch state {
            case .pending(let completion):
                state = .done(result)
                return completion
            case .done:
                preconditionFailure("operation completed twice")
            }
        }
        finished.signal()
        // Runs on this operation's own task, so `drain()` covers it too.
        completion?(result)
    }

    /// Waits for the task, whatever `Value` is, so the tracker can hold these
    /// without caring about the type.
    fileprivate func waitForTask() async {
        if let task = task.withLock({ $0 }) {
            await task.value
        }
    }
}

/// The operations one CAS has in flight.
///
/// Each CAS owns its own tracker, so disposing one CAS neither waits for nor
/// cancels another's work.
final class OperationTracker: Sendable {
    private struct Entry {
        let cancel: @Sendable () -> Void
        let waitForTask: @Sendable () async -> Void
    }

    private struct State {
        var nextID = 0
        var live: [Int: Entry] = [:]
        var closed = false
    }

    private let state = Mutex(State())

    /// Starts `work` as a tracked operation.
    func start<Value: Sendable>(
        _ work: @escaping @Sendable () async throws -> Value
    ) throws -> ServiceOperation<Value> {
        let operation = ServiceOperation<Value>()
        let entry = Entry(
            cancel: { operation.cancel() },
            waitForTask: { await operation.waitForTask() }
        )

        let id: Int = try state.withLock { state in
            guard !state.closed else {
                throw CompilationCacheError("the CAS has been disposed")
            }
            let id = state.nextID
            state.nextID += 1
            state.live[id] = entry
            return id
        }

        // Captures the tracker, not its mutex, which is non-copyable. The entry
        // removes itself, so this does not keep the tracker alive for long.
        operation.start(work) { [self] in
            state.withLock { $0.live[id] = nil }
        }
        return operation
    }

    /// Cancels everything outstanding and blocks until none of it is running.
    ///
    /// Refuses new operations from here on, so this is one-way.
    func drain() {
        state.withLock { $0.closed = true }
        blockingWait { [self] in
            // An operation can finish while it is being awaited, and removes
            // itself only at the very end, so re-check until the set is empty
            // rather than draining a single snapshot.
            while true {
                let entries = state.withLock { Array($0.live.values) }
                if entries.isEmpty { break }
                for entry in entries { entry.cancel() }
                for entry in entries { await entry.waitForTask() }
            }
        }
    }
}

/// Runs `body` on a task and blocks the caller until it returns.
///
/// Only safe from a host thread, for the same reason as
/// ``ServiceOperation/wait()``.
func blockingWait(_ body: @escaping @Sendable () async -> Void) {
    let finished = DispatchSemaphore(value: 0)
    Task {
        await body()
        finished.signal()
    }
    finished.wait()
}
