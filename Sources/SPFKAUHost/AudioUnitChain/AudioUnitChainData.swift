// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKAudioBase
import SPFKBase

/// The effects slot array of an ``AudioUnitChain``, held in its isolation.
///
/// Each slot in ``effectsChain`` is either `nil` (empty) or contains an ``AudioUnitDescription``
/// wrapping an `AVAudioUnit`. Methods validate slot indices and throw on out-of-bounds access.
public struct AudioUnitChainData: Sendable {
    /// The fixed-size array of effect slots. `nil` entries are empty slots.
    public private(set) var effectsChain: [AudioUnitDescription?]

    /// The slots whose unit failed to load, by index. ``effectsChain`` is `nil` at each.
    public private(set) var failedInserts: [Int: AudioUnitFailedInsert] = [:]

    /// The minimum number of slots; the chain cannot shrink below this.
    public let minimumInsertCount: Int

    /// The total number of slots (occupied and empty) in the chain.
    public var insertCount: Int { effectsChain.count }

    /// A non-nil variable-length array of Audio Units that are currently in the chain.
    public var linkedEffects: [AudioUnitDescription] {
        effectsChain.compactMap(\.self)
    }

    /// Effects that are neither bypassed nor lacking I/O support.
    public var unbypassedEffects: [AudioUnitDescription] {
        linkedEffects.filter {
            !$0.isBypassed && $0.audioComponentDescription.supportsIO
        }
    }

    /// The `AUAudioUnit` instances from ``unbypassedEffects``.
    public var unbypassedAUAudioUnits: [AUAudioUnit] {
        unbypassedEffects.compactMap(\.avAudioUnit.auAudioUnit)
    }

    /// How many effects are active (occupied slots).
    public var effectsCount: Int { linkedEffects.count }

    /// Creates a chain data instance with `insertCount` empty slots.
    public init(insertCount: Int) {
        self.minimumInsertCount = insertCount
        effectsChain = [AudioUnitDescription?](repeating: nil, count: insertCount)
    }

    /// Returns the effect at the given slot index, or `nil` if the slot is empty.
    public func effect(at index: Int) throws -> AudioUnitDescription? {
        try check(index: index)
        return effectsChain[index]
    }

    /// Returns the unit that failed to load into the given slot, or `nil` if none did.
    public func failedInsert(at index: Int) throws -> AudioUnitFailedInsert? {
        try check(index: index)
        return failedInserts[index]
    }

    /// Keeps `insert` in the given slot as failed. A slot holding a loaded effect is left alone.
    mutating func keepFailed(_ insert: AudioUnitInsert, error: any Error, at index: Int) throws {
        guard try effect(at: index) == nil else { return }

        var insert = insert
        insert.index = index
        failedInserts[index] = AudioUnitFailedInsert(insert: insert, error: error)
    }

    /// Assigns an ``AudioUnitDescription`` to the given slot index, in place of a failed one too.
    public mutating func assign(audioUnitDescription: AudioUnitDescription, to index: Int) throws {
        try check(index: index)
        effectsChain[index] = audioUnitDescription
        failedInserts[index] = nil
    }

    /// The combined latency of all unbypassed effects in the chain.
    public var totalLatency: TimeInterval {
        unbypassedEffects.compactMap(\.avAudioUnit.latency).reduce(0, +)
    }

    /// Returns the latency of the effect at the given slot index.
    public func latency(at index: Int) throws -> TimeInterval {
        try check(index: index)
        return try effect(at: index)?.avAudioUnit.latency ?? 0
    }

    /// Returns whether the effect at the given slot index is bypassed.
    public func isBypassed(at index: Int) throws -> Bool {
        try check(index: index)
        return effectsChain[index]?.isBypassed == true
    }

    /// Bypasses the effect at the given slot index.
    public mutating func bypass(index: Int) throws {
        try check(index: index)
        effectsChain[index]?.isBypassed = true
    }

    /// Enables (un-bypasses) the effect at the given slot index.
    public mutating func enable(index: Int) throws {
        try check(index: index)
        effectsChain[index]?.isBypassed = false
    }

    /// Empties every slot and returns the effects removed, still attached; the caller disposes them.
    @discardableResult
    public mutating func removeAll() -> [AudioUnitDescription] {
        let removed = linkedEffects
        effectsChain = effectsChain.map { _ in nil }
        failedInserts = [:]
        return removed
    }

    /// Empties the given slot and returns its effect, still attached; the caller disposes it.
    @discardableResult
    public mutating func remove(index: Int) throws -> AudioUnitDescription? {
        try check(index: index)
        let removed = effectsChain[index]
        effectsChain[index] = nil
        failedInserts[index] = nil
        return removed
    }

    /// Sets the `AUAudioUnit.contextName` for the effect at the given slot index.
    public mutating func setContextName(at index: Int, string: String?) throws {
        try check(index: index)
        effectsChain[index]?.avAudioUnit.auAudioUnit.contextName = string
    }

    /// Swaps the effects at two slot indices, preserving each effect's bypass state.
    public mutating func swapEffects(from indexA: Int, to indexB: Int) throws {
        try check(index: indexA)
        try check(index: indexB)

        effectsChain.swapAt(indexA, indexB)

        let failedA = failedInserts.removeValue(forKey: indexA)
        let failedB = failedInserts.removeValue(forKey: indexB)

        if let failedA { try keepFailed(failedA.insert, error: failedA.error, at: indexB) }
        if let failedB { try keepFailed(failedB.insert, error: failedB.error, at: indexA) }
    }

    /// Appends one empty slot to the end of the effects chain.
    public mutating func appendSlot() {
        effectsChain.append(nil)
    }

    /// Removes the last slot from the effects chain.
    /// - Throws: If the last slot is occupied, by a failed unit too, or the chain is already at its minimum size.
    public mutating func removeLastSlot() throws {
        guard effectsChain.count > minimumInsertCount else {
            throw NSError(description: "Cannot remove insert: chain is at minimum size of \(minimumInsertCount)")
        }

        if let last = effectsChain.last, last != nil || failedInserts[effectsChain.count - 1] != nil {
            throw NSError(description: "Cannot remove insert: last slot is occupied")
        }

        effectsChain.removeLast()
    }
}

extension AudioUnitChainData {
    /// Validates that the given index is within bounds of the effects chain.
    public func check(index: Int) throws {
        guard effectsChain.indices.contains(index) else { throw indexError(index: index) }
    }

    private func indexError(index: Int) -> NSError {
        NSError(description: "Invalid index requested: \(index)")
    }
}
