// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKAudioBase
import SPFKBase

/// A `Sendable` snapshot of a single audio unit insert slot,
/// safe to pass across actor boundaries.
public struct AudioUnitInsertSnapshot: Sendable {
    /// The hex UID identifying the audio component.
    public let uid: String

    /// The slot index in the effects chain.
    public let index: Int

    /// Whether this insert is bypassed.
    public let isBypassed: Bool

    /// The resolved display name.
    public let name: String?

    /// The full AU state serialized as property list XML `Data`.
    public let fullStatePlistData: Data?
}

/// A `Sendable` snapshot of the full audio unit chain state.
public struct AudioUnitChainSnapshot: Sendable {
    /// The total number of insert slots (including empty ones).
    public let insertCount: Int

    /// Snapshots of occupied slots only.
    public let inserts: [AudioUnitInsertSnapshot]

    /// Whether the whole chain is out of the signal path, apart from each insert's own bypass.
    public let isChainBypassed: Bool
}

extension AudioUnitInsertSnapshot {
    /// The persistable form of this slot. Window placement belongs to the UI layer and is
    /// not captured here, so a caller that has it must fill those fields in.
    public var insert: AudioUnitInsert {
        AudioUnitInsert(
            uid: uid,
            index: index,
            isBypassed: isBypassed,
            name: name,
            fullStatePlistData: fullStatePlistData
        )
    }
}

extension AudioUnitChain {
    /// Captures the current chain state as a `Sendable` snapshot.
    ///
    /// Throws ``AudioUnitHostNotResponding`` when an out-of-process unit's host does not give its
    /// state within the timeout. The slots are those linked when the call began.
    public func snapshot() async throws -> AudioUnitChainSnapshot {
        let captured = data
        let isChainBypassed = isChainBypassed
        let read = readFullState
        let timeout = fullStateReadTimeout
        var states: [Int: Data] = [:]

        for (index, slot) in captured.effectsChain.enumerated() {
            guard let unit = slot?.avAudioUnit else { continue }

            if isCheckedUnit(unit) {
                states[index] = try await AudioUnitHostCheck.call(into: unit, timeout: timeout) { read(unit) }
            } else {
                states[index] = read(unit)
            }
        }

        return captured.snapshot(isChainBypassed: isChainBypassed, states: states)
    }

    /// Replaces the state read ``snapshot()`` makes into each unit, and its timeout.
    func setFullStateRead(timeout: Duration, _ read: @escaping @Sendable (AVAudioUnit) -> Data?) {
        fullStateReadTimeout = timeout
        readFullState = read
    }

    /// The unit's `fullState` as property list XML.
    static func fullStatePlistData(of unit: AVAudioUnit) -> Data? {
        guard let fullState = unit.auAudioUnit.fullState else { return nil }

        return try? PropertyListSerialization.data(fromPropertyList: fullState, format: .xml, options: 0)
    }

    /// Reinstates a saved chain: resizes the slot array to `insertCount`, then loads the inserts.
    ///
    /// Returns each slot's failure at its own index - see `load(inserts:)`.
    @discardableResult
    public func restore(insertCount: Int, inserts: [AudioUnitInsert]) async throws -> [Error?] {
        let currentCount = data.insertCount

        if insertCount > currentCount {
            for _ in currentCount ..< insertCount {
                await appendInsert()
            }

        } else if insertCount < currentCount {
            for _ in insertCount ..< currentCount {
                do {
                    try await removeLastInsert()
                } catch {
                    // Occupied or already at the minimum. An extra empty slot is cosmetic and
                    // must not cost the caller the inserts that follow.
                    Log.debug("Stopped shrinking chain:", error)
                    break
                }
            }
        }

        return try await load(inserts: inserts)
    }

    /// Reinstates a chain captured by `snapshot()`.
    @discardableResult
    public func restore(_ snapshot: AudioUnitChainSnapshot) async throws -> [Error?] {
        let errors = try await restore(insertCount: snapshot.insertCount, inserts: snapshot.inserts.map(\.insert))

        if snapshot.isChainBypassed {
            try await bypassEffects(state: true)
        }

        return errors
    }
}

extension AudioUnitChainData {
    /// Captures all occupied slots as a `Sendable` snapshot, with each slot's state from `states`,
    /// keyed by slot index.
    func snapshot(isChainBypassed: Bool, states: [Int: Data]) -> AudioUnitChainSnapshot {
        let inserts: [AudioUnitInsertSnapshot] = effectsChain.enumerated().compactMap { index, slot in
            guard let slot else { return nil }

            return AudioUnitInsertSnapshot(
                uid: slot.audioComponentDescription.uid,
                index: index,
                isBypassed: slot.isBypassed,
                name: slot.name,
                fullStatePlistData: states[index]
            )
        }

        return AudioUnitChainSnapshot(
            insertCount: insertCount,
            inserts: inserts,
            isChainBypassed: isChainBypassed
        )
    }
}
