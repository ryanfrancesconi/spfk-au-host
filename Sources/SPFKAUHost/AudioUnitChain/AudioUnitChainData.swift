// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKBase

/// Actor managing the fixed-size effects slot array for an ``AudioUnitChain``.
///
/// Each slot in ``effectsChain`` is either `nil` (empty) or contains an ``AudioUnitDescription``
/// wrapping an `AVAudioUnit`. Methods validate slot indices and throw on out-of-bounds access.
public actor AudioUnitChainData {
    /// The fixed-size array of effect slots. `nil` entries are empty slots.
    public private(set) var effectsChain: [AudioUnitDescription?]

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

    /// Assigns an ``AudioUnitDescription`` to the given slot index.
    public func assign(audioUnitDescription: AudioUnitDescription, to index: Int) throws {
        try check(index: index)
        effectsChain[index] = audioUnitDescription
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
    public func bypass(index: Int) throws {
        try check(index: index)
        effectsChain[index]?.isBypassed = true
    }

    /// Enables (un-bypasses) the effect at the given slot index.
    public func enable(index: Int) throws {
        try check(index: index)
        effectsChain[index]?.isBypassed = false
    }

    /// Empties every slot and returns the effects removed, still attached; the caller disposes them.
    @discardableResult
    public func removeAll() -> [AudioUnitDescription] {
        let removed = linkedEffects
        effectsChain = effectsChain.map { _ in nil }
        return removed
    }

    /// Empties the given slot and returns its effect, still attached; the caller disposes it.
    @discardableResult
    public func remove(index: Int) throws -> AudioUnitDescription? {
        try check(index: index)
        let removed = effectsChain[index]
        effectsChain[index] = nil
        return removed
    }

    /// Sets the `AUAudioUnit.contextName` for the effect at the given slot index.
    public func setContextName(at index: Int, string: String?) throws {
        try check(index: index)
        effectsChain[index]?.avAudioUnit.auAudioUnit.contextName = string
    }

    /// Swaps the effects at two slot indices, preserving each effect's bypass state.
    public func swapEffects(from indexA: Int, to indexB: Int) throws {
        try check(index: indexA)
        try check(index: indexB)

        effectsChain.swapAt(indexA, indexB)
    }

    /// Appends one empty slot to the end of the effects chain.
    public func appendSlot() {
        effectsChain.append(nil)
    }

    /// Removes the last slot from the effects chain.
    /// - Throws: If the last slot is occupied or the chain is already at its minimum size.
    public func removeLastSlot() throws {
        guard effectsChain.count > minimumInsertCount else {
            throw NSError(description: "Cannot remove insert: chain is at minimum size of \(minimumInsertCount)")
        }

        if let last = effectsChain.last, last != nil {
            throw NSError(description: "Cannot remove insert: last slot is occupied")
        }

        effectsChain.removeLast()
    }
}

extension AudioUnitChainData {
    /// Attaches every unbypassed AU to the host's musical context and transport state.
    ///
    /// Allocation is `connect`'s job and must stay there: an `AUAudioUnit` with render resources
    /// allocated rejects a bus format change with `kAudioUnitErr_PropertyNotWritable`, so
    /// allocating before the graph connection fails the connection.
    public func update(hostAUState: HostAUState) async {
        for au in unbypassedAUAudioUnits {
            hostAUState.attach(to: au)
        }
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
