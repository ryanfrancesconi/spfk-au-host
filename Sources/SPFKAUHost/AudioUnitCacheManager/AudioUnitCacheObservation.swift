// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import SPFKBase

/// Observes system notifications for Audio Unit component registration changes and invalidations.
///
/// The callbacks run on whichever thread posts the notification, so all state lives in one lock.
public final class AudioUnitCacheObservation: Sendable {
    /// Events that can occur when the system's Audio Unit registrations change.
    public enum Event: Sendable {
        /// The set of available audio components on the system has changed.
        case componentRegistrationsChanged
        /// A specific audio component instance was invalidated (e.g., crashed).
        case componentInvalidated(AudioComponentDescription)
    }

    private struct State: Sendable {
        var eventHandler: (@Sendable (Event) -> Void)?
        /// The debounced registration event, replaced by each new notification.
        var notificationTask: Task<Void, Error>?
        var isObserving = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Closure invoked when an observation event occurs.
    public var eventHandler: (@Sendable (Event) -> Void)? {
        get { state.withLock { $0.eventHandler } }
        set { state.withLock { $0.eventHandler = newValue } }
    }

    var isObserving: Bool {
        state.withLock { $0.isObserving }
    }

    /// Creates a new cache observation instance.
    public init() {}

    /// Begins observing system notifications for component registration and invalidation changes.
    public func start() {
        let didStart = state.withLock { state in
            guard !state.isObserving else { return false }
            state.isObserving = true
            return true
        }

        guard didStart else { return }

        // Sign up for a notification when the list of available components changes.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(componentRegistrationObserver),
            name: .componentRegistrationsChanged,
            object: nil
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(componentInstanceObserver),
            name: .componentInstanceInvalidation,
            object: nil
        )
    }

    /// Stops observing system notifications and removes all registered observers.
    /// Cancels a registration event still in its debounce delay.
    public func stop() {
        let (didStop, pending) = state.withLock { state -> (Bool, Task<Void, Error>?) in
            guard state.isObserving else { return (false, nil) }
            state.isObserving = false
            defer { state.notificationTask = nil }
            return (true, state.notificationTask)
        }

        guard didStop else { return }

        NotificationCenter.default.removeObserver(self, name: .componentRegistrationsChanged, object: nil)
        NotificationCenter.default.removeObserver(self, name: .componentInstanceInvalidation, object: nil)

        pending?.cancel()
    }

    @objc private func componentInstanceObserver(notification: Notification) {
        guard let crashedAU = notification.object as? AUAudioUnit else {
            return
        }

        Log.error("* Audio Unit Crashed: \(crashedAU.debugDescription)")

        let eventHandler = state.withLock { $0.isObserving ? $0.eventHandler : nil }

        eventHandler?(.componentInvalidated(crashedAU.componentDescription))
    }

    @objc private func componentRegistrationObserver(notification: Foundation.Notification) {
        triggerComponentRegistrationEvent()
    }

    private func triggerComponentRegistrationEvent() {
        // delay the event, it comes in fairly early before some installations are complete
        let replaced = state.withLock { state -> Task<Void, Error>? in
            guard state.isObserving, let eventHandler = state.eventHandler else { return nil }

            let previous = state.notificationTask
            state.notificationTask = Task<Void, Error> { [eventHandler] in
                try await Task.sleep(seconds: 2)
                try Task.checkCancellation()

                eventHandler(.componentRegistrationsChanged)
            }
            return previous
        }

        replaced?.cancel()
    }
}

extension Notification.Name {
    /// Notification generated when the set of available AudioComponents changes.
    static let componentRegistrationsChanged = Notification.Name(
        rawValue: kAudioComponentRegistrationsChangedNotification as String
    )

    /// This notification can happen for several reasons, for instance the connection being
    /// invalidated or the process abnormally ending. There can be multiple notifications for
    /// the same event (i.e. a terminated process will also invalidate the connection).
    static let componentInstanceInvalidation = Notification.Name(
        rawValue: kAudioComponentInstanceInvalidationNotification as String
    )
}
