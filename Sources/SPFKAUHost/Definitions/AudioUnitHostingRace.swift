// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import AVFoundation
import CoreAudioKit
import Foundation
import os
import SPFKBase

/// Returns what `operation` produces, unless `abandon` finishes first or the caller is cancelled.
///
/// For Apple's async AU calls, which never return when the AU's hosting process dies mid-call. A task
/// group cannot race one, since it waits for every child, so the loser is cancelled and left behind.
func firstToFinish<T>(
    _ operation: @escaping @Sendable () async throws -> sending T,
    or abandon: @escaping @Sendable () async throws -> sending T
) async throws -> sending T {
    let gate = ResumeOnce<T>()

    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            guard gate.start(continuation) else {
                continuation.resume(throwing: CancellationError())
                return
            }

            gate.hold([operation, abandon].map { body in
                Task {
                    do {
                        try await gate.resume(with: .success(body()))
                    } catch {
                        gate.resume(with: .failure(error))
                    }
                }
            })
        }
    } onCancel: {
        gate.resume(with: .failure(CancellationError()))
    }
}

/// Runs `body`, a synchronous call into `avAudioUnit`, on a thread of its own, abandoning it when
/// the unit is invalidated or `timeout` passes first.
///
/// An out-of-process unit answers these calls over a synchronous XPC reply, which a hung hosting
/// process never sends. An abandoned call keeps its thread until the process answers or dies.
func boundedHostCall<T: Sendable>(
    into avAudioUnit: AVAudioUnit,
    timeout: Duration = AudioUnitHostingError.hostCallTimeout,
    _ body: @escaping @Sendable () throws -> T
) async throws -> T {
    let target = ObjectIdentifier(avAudioUnit.auAudioUnit)

    return try await firstToFinish {
        try await BlockingCallAdmission.ownThread.admit(body)
    } or: {
        try await firstToFinish {
            await waitForInvalidation(of: target)
            try Task.checkCancellation()
            throw AudioUnitHostingError.hostInvalidated
        } or: {
            try await Task.sleep(for: timeout)
            throw AudioUnitHostingError.hostCallTimedOut
        }
    }
}

/// Returns when the object `target` identifies is reported invalidated -- its hosting process died
/// or dropped the connection -- or when the calling task is cancelled. The caller keeps the object
/// alive for the wait, so its identifier is not reused.
func waitForInvalidation(of target: ObjectIdentifier) async {
    let wait = InvalidationWait(target: target)

    await withTaskCancellationHandler {
        await withCheckedContinuation { wait.start($0) }
    } onCancel: {
        wait.finish()
    }
}

// MARK: -

/// Resumes a continuation once, from whichever task gets there first, and cancels the rest.
private final class ResumeOnce<T>: Sendable {
    private struct State: Sendable {
        var continuation: CheckedContinuation<T, Error>?
        var tasks: [Task<Void, Never>] = []
        var isFinished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Stores `continuation`, returning `false` if the race already finished (its caller was cancelled
    /// before it started).
    func start(_ continuation: CheckedContinuation<T, Error>) -> Bool {
        state.withLock { state in
            if !state.isFinished { state.continuation = continuation }
            return !state.isFinished
        }
    }

    func hold(_ tasks: [Task<Void, Never>]) {
        let isResumed = state.withLock { state in
            if !state.isFinished { state.tasks = tasks }
            return state.isFinished
        }

        if isResumed { tasks.forEach { $0.cancel() } }
    }

    func resume(with result: sending Result<T, Error>) {
        let (continuation, tasks) = state.withLock { state in
            defer { state = State(isFinished: true) }
            return (state.continuation, state.tasks)
        }

        continuation?.resume(with: result)
        tasks.forEach { $0.cancel() }
    }
}

/// One wait on `componentInstanceInvalidation` for one object. Either side may finish first:
/// the notification, or cancellation of the waiting task.
private final class InvalidationWait: Sendable {
    /// `@unchecked Sendable` for the observer token; read and written only under `state`'s lock.
    private struct State: @unchecked Sendable {
        var continuation: CheckedContinuation<Void, Never>?
        var observer: NSObjectProtocol?
        var isFinished = false
    }

    private let target: ObjectIdentifier
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(target: ObjectIdentifier) {
        self.target = target
    }

    func start(_ continuation: CheckedContinuation<Void, Never>) {
        let isFinished = state.withLock { state in
            if !state.isFinished { state.continuation = continuation }
            return state.isFinished
        }

        guard !isFinished else {
            continuation.resume()
            return
        }

        let observer = NotificationCenter.default.addObserver(
            forName: .componentInstanceInvalidation, object: nil, queue: nil
        ) { [weak self, target] notification in
            guard let invalidated = notification.object as AnyObject?,
                  ObjectIdentifier(invalidated) == target
            else { return }

            self?.finish()
        }

        let finishedMeanwhile = state.withLockUnchecked { state in
            if !state.isFinished { state.observer = observer }
            return state.isFinished
        }

        if finishedMeanwhile { NotificationCenter.default.removeObserver(observer) }
    }

    func finish() {
        let (continuation, observer) = state.withLockUnchecked { state in
            guard !state.isFinished else { return (CheckedContinuation<Void, Never>?.none, NSObjectProtocol?.none) }
            defer { state = State(isFinished: true) }
            return (state.continuation, state.observer)
        }

        if let observer { NotificationCenter.default.removeObserver(observer) }
        continuation?.resume()
    }
}

/// An AU call abandoned because its hosting process stopped answering.
public enum AudioUnitHostingError: Error, Equatable {
    case instantiationTimedOut

    /// A synchronous call into the unit outlasted ``hostCallTimeout``.
    case hostCallTimedOut

    /// The unit was invalidated during a synchronous call into it.
    case hostInvalidated

    /// How long a synchronous call into a unit may take before its host is treated as hung.
    public static let hostCallTimeout: Duration = .seconds(5)
}

extension Error {
    /// Whether this says the unit's hosting process hung or dropped its connection.
    var isHostingFailure: Bool {
        if self is AudioUnitHostingError { return true }

        let error = self as NSError

        return error.domain == NSCocoaErrorDomain
            && [NSXPCConnectionInterrupted, NSXPCConnectionInvalid].contains(error.code)
    }
}

#if os(macOS)
extension AUAudioUnit {
    /// How long a view request may take before it is treated as lost.
    public static let viewRequestTimeout: Duration = .seconds(15)

    /// `requestViewController()`, answering `nil` if this instance is invalidated or
    /// ``viewRequestTimeout`` passes first -- either of which leaves Apple's call waiting forever.
    @MainActor
    public func requestViewControllerUnlessInvalidated() async -> NSViewController? {
        let target = ObjectIdentifier(self)

        do {
            return try await firstToFinish {
                @MainActor in await self.requestViewController()
            } or: {
                try await firstToFinish {
                    await waitForInvalidation(of: target)
                    return nil
                } or: {
                    try await Task.sleep(for: Self.viewRequestTimeout)
                    return nil
                }
            }
        } catch {
            Log.error("* AU view request abandoned:", error)
            return nil
        }
    }
}
#endif
