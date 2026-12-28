// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKAudioBase
import SPFKBase
import SPFKUtils

extension AudioUnitChain {
    /// Loads a complete effects chain from an array of insert DTOs, replacing any existing effects.
    ///
    /// A slot that fails to load keeps its insert as an ``AudioUnitFailedInsert`` and is reported at
    /// its index in the returned array; the remaining slots are still loaded. A plugin that refuses
    /// the current sample rate must not take the rest of the chain with it.
    @discardableResult
    public func load(inserts: [AudioUnitInsert]) async throws -> [Error?] {
        try await load(inserts: inserts, failedBefore: [])
    }

    /// - Parameter failedBefore: the slots whose failure is a repeat, already reported.
    func load(inserts: [AudioUnitInsert], failedBefore: Set<Int>) async throws -> [Error?] {
        guard inserts.isNotEmpty else {
            try await removeEffects()
            return []
        }

        var errors = [Error?](repeating: nil, count: data.insertCount)
        var loaded: [Int: AudioUnitInsert] = [:]

        for insert in inserts {
            let index = insert.index

            guard errors.indices.contains(index) else {
                Log.error("invalid index in", insert)
                continue
            }

            do {
                try await link(insert, at: index)
                loaded[index] = insert
            } catch {
                errors[index] = error
                try await keepFailed(insert, error: error, at: index, isRepeat: failedBefore.contains(index))
            }
        }

        // Each pass takes one refused unit out, so this ends.
        while true {
            do {
                try await connectEffects()
                return errors
            } catch let refusal as RefusedConnection {
                guard let index = data.effectsChain.firstIndex(of: refusal.effect), let insert = loaded[index] else {
                    throw refusal.error
                }

                await takeOut(refusal.effect)
                errors[index] = refusal.error
                try await keepFailed(insert, error: refusal.error, at: index, isRepeat: failedBefore.contains(index))
            }
        }
    }

    /// Inserts an audio unit from a DTO at the given index, applying any saved state.
    ///
    /// Throws ``AudioUnitHostingError`` when the unit's hosting process does not take the state, and
    /// takes the unit out again.
    @discardableResult
    public func insertAudioUnit(
        from insert: AudioUnitInsert,
        reconnectChain: Bool = true,
        at index: Int
    ) async throws -> AudioUnitDescription {
        guard let componentDescription = insert.componentDescription else {
            throw NSError(description: "Failed to create AudioComponentDescription")
        }

        let effect = try await insertUnit(
            componentDescription: componentDescription,
            reconnectChain: reconnectChain,
            at: index
        )

        if insert.fullStatePlistData != nil {
            let avAudioUnit = effect.avAudioUnit

            do {
                try await boundedHostCall(into: avAudioUnit) {
                    if let fullState = insert.fullStateDictionary {
                        avAudioUnit.auAudioUnit.fullState = fullState
                    }
                }
            } catch {
                await takeOut(effect)
                if reconnectChain { try await connect() }
                throw error
            }
        }

        return effect
    }

    /// Create the Audio Unit at the specified index of the chain
    ///
    /// A unit that fails to load into an empty slot is kept there as an ``AudioUnitFailedInsert``. A
    /// slot that holds a loaded or an earlier failed unit keeps that one.
    ///
    /// - Returns: the inserted effect. The slot may hold another by the time this returns, if the
    ///   chain was changed while it was suspended.
    @discardableResult
    public func insertAudioUnit(
        componentDescription: AudioComponentDescription,
        reconnectChain: Bool = true,
        at index: Int
    ) async throws -> AudioUnitDescription {
        let earlier = data.failedInserts[index]

        do {
            return try await insertUnit(componentDescription: componentDescription, reconnectChain: reconnectChain, at: index)
        } catch {
            guard data.effectsChain.indices.contains(index) else { throw error }

            if let earlier {
                try data.keepFailed(earlier.insert, error: earlier.error, at: index)

            } else if error.isUnitFailure {
                // A unit that loads opens its window.
                let insert = AudioUnitInsert(
                    uid: componentDescription.uid,
                    index: index,
                    isBypassed: false,
                    name: AVAudioUnitComponent.component(matching: componentDescription)?.resolvedName,
                    isWindowVisible: true
                )
                try data.keepFailed(insert, error: error, at: index)
            }

            throw error
        }
    }

    private func insertUnit(
        componentDescription: AudioComponentDescription,
        reconnectChain: Bool,
        at index: Int
    ) async throws -> AudioUnitDescription {
        try await requireUnitsAnswer()

        try data.check(index: index)

        await delegate?.audioUnitChain(self, event: .willInsert(index: index))

        let ctype = componentDescription.componentType

        var audioUnit: AVAudioUnit?

        switch ctype {
        case kAudioUnitType_Effect, kAudioUnitType_MusicEffect, kAudioUnitType_FormatConverter:
            audioUnit = try await Self.createEffect(componentDescription: componentDescription)

        case kAudioUnitType_MusicDevice, kAudioUnitType_Generator:
            audioUnit = try await Self.createInstrument(componentDescription: componentDescription)

        default:
            throw NSError(description: "Unsupported component type of \(ctype) \(ctype.fourCC)")
        }

        guard let audioUnit else {
            guard Self.isAvailable(componentDescription: componentDescription) else {
                throw NSError(description: "The Audio Unit is not installed")
            }

            throw NSError(description: "Failed to create audio unit from \(componentDescription)")
        }

        let (effect, replaced) = try await insert(audioUnit: audioUnit, at: index)

        if reconnectChain {
            try await connect(inserted: effect, replacing: replaced, at: index)
        }

        await delegate?.audioUnitChain(self, event: .didInsert(index: index))

        return effect
    }

    private func insert(
        audioUnit: AVAudioUnit,
        at index: Int
    ) async throws -> (inserted: AudioUnitDescription, replaced: AudioUnitDescription?) {
        // if it has inputs, verify it supports stereo
        if audioUnit.numberOfInputs > 0 {
            guard audioUnit.inputFormat(forBus: 0).channelCount > 1 else {
                throw NSError(description: "\(audioUnit.name) is a Mono effect. Please select a stereo version of it.")
            }
        }

        // Before the unit is in a slot, so no connection allocates it first: a unit may cache the
        // blocks when its render resources are allocated.
        hostAUState?.attach(to: audioUnit.auAudioUnit)

        let desc = AudioUnitDescription(avAudioUnit: audioUnit)

        let replaced = try await update(
            audioUnit: desc,
            at: index
        )

        Log.debug("* Audio Unit created at index \(index): \(desc.name ?? "")")

        return (desc, replaced)
    }

    /// - Returns: the effect `audioUnit` replaced, no longer in the graph.
    private func update(audioUnit: AudioUnitDescription, at index: Int) async throws -> AudioUnitDescription? {
        // Checked again: instantiation can hold this edit for up to `instantiationTimeout`.
        try await requireUnitsAnswer()

        let replaced = try data.effect(at: index)

        if replaced != nil {
            try await removeEffect(at: index, reconnectChain: true, sendEvent: true)
        }

        connectionEpoch &+= 1
        try data.assign(audioUnitDescription: audioUnit, to: index)

        return replaced
    }
}
