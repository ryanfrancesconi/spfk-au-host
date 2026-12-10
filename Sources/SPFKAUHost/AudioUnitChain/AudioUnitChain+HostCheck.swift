// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import SPFKBase

extension AudioUnitChain {
    /// Replaces the check ``requireUnitsAnswer()`` makes.
    func setHostCheck(
        isCheckedUnit: @escaping @Sendable (AVAudioUnit) -> Bool,
        hostCheck: @escaping @Sendable ([AVAudioUnit]) async throws -> Void
    ) {
        self.isCheckedUnit = isCheckedUnit
        self.hostCheck = hostCheck
    }

    /// Throws ``AudioUnitHostNotResponding`` when a linked out-of-process unit's host does not
    /// answer. Called first in every mutation that changes a slot, so a refused edit changes nothing.
    ///
    /// The check suspends, and a unit linked meanwhile is checked too before this returns.
    func requireUnitsAnswer() async throws {
        var units = await checkedUnits()

        while units.isNotEmpty {
            try await hostCheck(units)

            let current = await checkedUnits()
            guard Set(current.map(ObjectIdentifier.init)) != Set(units.map(ObjectIdentifier.init)) else { return }
            units = current
        }
    }

    private func checkedUnits() async -> [AVAudioUnit] {
        await data.linkedEffects.map(\.avAudioUnit).filter(isCheckedUnit)
    }
}
