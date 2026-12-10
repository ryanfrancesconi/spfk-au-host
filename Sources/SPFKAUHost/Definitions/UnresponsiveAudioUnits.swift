// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import SPFKBase

/// Units whose host outlasted a host check, refused at once by later checks until the host answers
/// or the unit is invalidated.
///
/// Keyed by the `AUAudioUnit`'s identity: nothing identifies the hosting process, and a host that
/// replaces a dead one serves new unit instances, which start unremembered. Each remembered unit is
/// held by its watch, so its identity is not reused while it is listed.
enum UnresponsiveAudioUnits {
    private static let names = OSAllocatedUnfairLock<[ObjectIdentifier: String]>(initialState: [:])

    /// The refusal for the first of `units` still waiting on its host.
    static func refusal(for units: [AVAudioUnit]) -> AudioUnitHostNotResponding? {
        let targets = units.map { ObjectIdentifier($0.auAudioUnit) }

        let name = names.withLock { names in
            targets.first { names[$0] != nil }.flatMap { names[$0] }
        }

        return name.map(AudioUnitHostNotResponding.init(name:))
    }

    /// Lists `unit` and watches it with one `probe` on a thread of its own, raced against the unit's
    /// invalidation; either end takes it off the list.
    ///
    /// One call stays in flight per unit rather than one per interval, so a long hang holds one
    /// thread. It returns as soon as the host answers again.
    static func remember(_ unit: AVAudioUnit, name: String, probe: @escaping @Sendable (AVAudioUnit) -> Void) {
        let target = ObjectIdentifier(unit.auAudioUnit)

        let isNew = names.withLock { names in
            defer { names[target] = name }
            return names[target] == nil
        }

        guard isNew else { return }

        Task.detached {
            do {
                try await firstToFinish {
                    try await BlockingCallAdmission.ownThread.admit { probe(unit) }
                } or: {
                    await waitForInvalidation(of: target)
                }
            } catch {
                Log.error("Watching \(name)'s host:", error)
            }

            _ = names.withLock { $0.removeValue(forKey: target) }
        }
    }
}
