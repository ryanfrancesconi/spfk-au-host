// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os

/// The units whose hosting process died or dropped the connection: reported invalidated since
/// ``startObserving()``, or found so by a host check's probe. Held weakly, so a freed unit's identity
/// is never mistaken for a new one.
enum InvalidatedAudioUnits {
    /// `@unchecked Sendable` for the hash table and the observer token; both are read and written
    /// only under `state`'s lock.
    private struct State: @unchecked Sendable {
        var units = NSHashTable<AUAudioUnit>.weakObjects()
        var observer: NSObjectProtocol?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Starts recording invalidations, once per process. A unit invalidated before this is not seen.
    static func startObserving() {
        state.withLockUnchecked { state in
            guard state.observer == nil else { return }

            state.observer = NotificationCenter.default.addObserver(
                forName: .componentInstanceInvalidation, object: nil, queue: nil
            ) { notification in
                guard let unit = notification.object as? AUAudioUnit else { return }

                Self.state.withLockUnchecked { $0.units.add(unit) }
            }
        }
    }

    /// A host killed while stopped posts no invalidation; its units' calls fail with an XPC
    /// connection error instead.
    static func record(_ unit: AVAudioUnit) {
        let auAudioUnit = unit.auAudioUnit
        state.withLockUnchecked { $0.units.add(auAudioUnit) }
    }

    static func contains(_ unit: AVAudioUnit) -> Bool {
        let auAudioUnit = unit.auAudioUnit
        return state.withLockUnchecked { $0.units.contains(auAudioUnit) }
    }
}
