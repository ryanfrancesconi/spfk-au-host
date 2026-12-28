// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import SPFKAudioBase
import SPFKBase

extension AudioUnitChain {
    /// Loads the failed unit in the given slot again, with its settings. Does nothing for a slot that
    /// has not failed.
    ///
    /// Throws when it fails again, leaving it in the slot with the new error.
    public func retryInsert(at index: Int) async throws {
        guard let insert = try data.failedInsert(at: index)?.insert else { return }

        do {
            let effect = try await link(insert, at: index)
            try await connect(inserted: effect, at: index)
        } catch {
            // Another unit's hung host refuses the retry without changing the slot.
            if try error.isUnitFailure || data.failedInsert(at: index) == nil {
                try data.keepFailed(insert, error: error, at: index)
            }

            throw error
        }
    }

    /// Links a saved unit with its state and bypass, leaving the connections to the caller. When any
    /// of it fails, the unit is not left linked.
    @discardableResult
    func link(_ insert: AudioUnitInsert, at index: Int) async throws -> AudioUnitDescription {
        let effect = try await insertAudioUnit(from: insert, reconnectChain: false, at: index)

        do {
            try await bypassEffect(at: index, isBypassed: insert.isBypassed, reconnectChain: false)
            return effect
        } catch {
            await takeOut(effect)
            throw error
        }
    }

    /// Connects the chain with `effect` newly linked. When a unit refuses its connection, `effect` is
    /// taken out and `replaced` put back, and the chain is connected so before this throws.
    func connect(
        inserted effect: AudioUnitDescription,
        replacing replaced: AudioUnitDescription? = nil,
        at index: Int
    ) async throws {
        do {
            try await connectEffects()
        } catch let refusal as RefusedConnection {
            await takeOut(effect)

            guard let replaced, try data.effect(at: index) == nil else {
                try await connect()
                throw refusal.error
            }

            try await putBack(replaced, at: index)
            throw refusal.error
        }
    }

    /// Links an effect its replacement had removed, and tells the delegate as for an insert.
    private func putBack(_ effect: AudioUnitDescription, at index: Int) async throws {
        // An allocated unit rejects a bus format change.
        try await performGraphWork { effect.avAudioUnit.auAudioUnit.deallocateRenderResources() }
        hostAUState?.attach(to: effect.avAudioUnit.auAudioUnit)

        connectionEpoch &+= 1
        try data.assign(audioUnitDescription: effect, to: index)
        try await connect()

        await delegate?.audioUnitChain(self, event: .didInsert(index: index))

        if effect.isBypassed {
            await delegate?.audioUnitChain(self, event: .didBypass(index: index, isBypassed: true))
        }
    }

    /// Unlinks an effect that failed to load. Its host is asked to answer before it is detached; one
    /// that does not is dropped without, since detaching it would wait on the host.
    func takeOut(_ effect: AudioUnitDescription) async {
        connectionEpoch &+= 1

        do {
            if let index = data.effectsChain.firstIndex(of: effect) {
                try data.remove(index: index)
            }

            if isCheckedUnit(effect.avAudioUnit) {
                try await hostCheck([effect.avAudioUnit])
            }

            try await dispose([effect])
        } catch {
            Log.error("Could not detach \(effect.name ?? "an Audio Unit") that failed to load:", error)
        }
    }

    /// Keeps `insert` in its slot as failed and reports it. A slot whose loaded unit was never
    /// replaced keeps that unit.
    func keepFailed(_ insert: AudioUnitInsert, error: any Error, at index: Int, isRepeat: Bool) async throws {
        Log.error("Failed to load \(insert.name ?? insert.uid) at index \(index):", error)

        try data.keepFailed(insert, error: error, at: index)

        await delegate?.audioUnitChain(
            self,
            event: .restoreFailed(index: index, name: insert.name, error: error, isRepeat: isRepeat)
        )
    }
}

extension Error {
    /// Whether this says the unit being loaded is at fault, rather than another unit's host or a
    /// cancelled caller.
    var isUnitFailure: Bool {
        !(self is AudioUnitHostNotResponding) && !(self is CancellationError)
    }
}
