//
//  TransferTask.swift
//  Hellfire
//
//  Created by Ed Hellyer on 12/9/26.
//

import Foundation
import Synchronization

/// The operations a `TransferTask` forwards to its manager.
internal struct TransferControl: Sendable {
    var cancel: @Sendable (TransferID) async -> Void
    var pause: @Sendable (TransferID) async throws -> Void
    var resume: @Sendable (TransferID) async throws -> Void

    /// Control used when the manager is gone.
    static let detached = TransferControl(cancel: { _ in },
                                          pause: { _ in throw TransferError.invalidated },
                                          resume: { _ in throw TransferError.invalidated })
}

/// A handle to a background upload or download.
///
/// Observe progress with `events` (each access creates an independent subscription) or await the outcome with `result()`.
///
/// ```swift
/// let task = try await manager.download(request, to: destination)
/// for await event in task.events {
///     if case .progress(let progress) = event { print(progress.fractionCompleted ?? 0) }
/// }
/// let response = try await task.result().get()
/// ```
public final class TransferTask: Sendable, Identifiable {

    init(id: TransferID,
         kind: TransferKind,
         state: TransferState = .running,
         control: TransferControl) {
        self.id = id
        self.kind = kind
        self.control = control
        self.storage = Mutex(Storage(state: state))
    }

    //MARK: - Private API

    private struct Storage {
        var state: TransferState
        var progress: TransferProgress = .zero
        var outcome: Result<TransferResponse, ServiceError>?
        var subscribers: [UUID: AsyncStream<TransferEvent>.Continuation] = [:]
        var waiters: [CheckedContinuation<Result<TransferResponse, ServiceError>, Never>] = []
    }

    private let control: TransferControl
    private let storage: Mutex<Storage>

    private func broadcast(_ event: TransferEvent, update: (inout Storage) -> Void) {
        let subscribers = storage.withLock { storage in
            update(&storage)
            return Array(storage.subscribers.values)
        }
        for subscriber in subscribers {
            subscriber.yield(event)
        }
    }

    //MARK: - Internal API (called by the transfer coordinator)

    func reportProgress(_ progress: TransferProgress) {
        broadcast(.progress(progress)) { $0.progress = progress }
    }

    func reportPaused() {
        broadcast(.paused) { $0.state = .paused }
    }

    func reportResumed() {
        broadcast(.resumed) { $0.state = .running }
    }

    /// Delivers the final outcome.  Later calls are ignored.
    func finish(_ outcome: Result<TransferResponse, ServiceError>) {
        let (subscribers, waiters) = storage.withLock { storage -> ([AsyncStream<TransferEvent>.Continuation], [CheckedContinuation<Result<TransferResponse, ServiceError>, Never>]) in
            guard storage.outcome == nil else { return ([], []) }
            storage.outcome = outcome
            storage.state = (try? outcome.get()) != nil ? .completed : .failed
            let result = (Array(storage.subscribers.values), storage.waiters)
            storage.subscribers = [:]
            storage.waiters = []
            return result
        }
        for subscriber in subscribers {
            subscriber.yield(.completed(outcome))
            subscriber.finish()
        }
        for waiter in waiters {
            waiter.resume(returning: outcome)
        }
    }

    //MARK: - Public API

    /// The identifier, stable across app launches.
    public let id: TransferID

    /// Upload or download.
    public let kind: TransferKind

    /// The current state.
    public var state: TransferState {
        storage.withLock { $0.state }
    }

    /// The most recent progress.
    public var progress: TransferProgress {
        storage.withLock { $0.progress }
    }

    /// A new stream of events for this transfer.  A finished transfer yields `.completed` immediately and ends.
    public var events: AsyncStream<TransferEvent> {
        let (stream, continuation) = AsyncStream<TransferEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let subscriberID = UUID()
        let outcome = storage.withLock { storage -> Result<TransferResponse, ServiceError>? in
            if storage.outcome == nil {
                storage.subscribers[subscriberID] = continuation
            }
            return storage.outcome
        }

        if let outcome {
            continuation.yield(.completed(outcome))
            continuation.finish()
        } else {
            continuation.onTermination = { [weak self] _ in
                self?.storage.withLock { _ = $0.subscribers.removeValue(forKey: subscriberID) }
            }
        }
        return stream
    }

    /// Waits for the transfer to finish and returns its outcome.
    public func result() async -> Result<TransferResponse, ServiceError> {
        await withCheckedContinuation { continuation in
            let outcome = storage.withLock { storage -> Result<TransferResponse, ServiceError>? in
                if let outcome = storage.outcome {
                    return outcome
                }
                storage.waiters.append(continuation)
                return nil
            }
            if let outcome {
                continuation.resume(returning: outcome)
            }
        }
    }

    /// Cancels the transfer.  It finishes with a cancelled `ServiceError`.
    public func cancel() async {
        await control.cancel(id)
    }

    /// Pauses a download, keeping resume data so it can continue later (even after relaunch).
    /// - Throws: `TransferError.notADownload` or `TransferError.noResumeData` if the server does not support resuming.
    public func pause() async throws {
        try await control.pause(id)
    }

    /// Resumes a paused download from its resume data.
    /// - Throws: `TransferError.noResumeData` if no resume data was stored.
    public func resume() async throws {
        try await control.resume(id)
    }
}
