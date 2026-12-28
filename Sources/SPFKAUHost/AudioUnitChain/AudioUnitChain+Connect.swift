// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

@preconcurrency import AVFoundation
import AudioToolbox
import SPFKBase

extension AudioUnitChain {
    /// Removes all effects from the effectsChain and detach Audio Units from the engine
    public func removeEffects(reconnectChain: Bool = true) async throws {
        try await removeAllEffects()

        if reconnectChain {
            try await connect()
        }
    }

    /// Removes the effect at the specified index from the chain.
    public func removeEffect(at index: Int, reconnectChain: Bool = true, sendEvent: Bool = true) async throws {
        try await requireUnitsAnswer()

        if sendEvent {
            await delegate?.audioUnitChain(self, event: .willRemove(index: index))
        }

        connectionEpoch &+= 1

        if let removed = try data.remove(index: index) {
            try await dispose([removed])
        }

        if reconnectChain {
            try await connect()
        }

        if sendEvent {
            await delegate?.audioUnitChain(self, event: .didRemove(index: index))
        }
    }

    /// Bypass entire effects chain
    public func bypassEffects(state: Bool) async throws {
        try await requireUnitsAnswer()

        guard data.effectsCount > 0 || data.failedInserts.isNotEmpty else { return }

        connectionEpoch &+= 1
        isChainBypassed = state

        try await connect()
    }

    /// Sets the bypass state of the effect at the specified index.
    public func bypassEffect(at index: Int, isBypassed: Bool, reconnectChain: Bool = true) async throws {
        try await requireUnitsAnswer()

        await delegate?.audioUnitChain(self, event: .willBypass(index: index, isBypassed: isBypassed))

        connectionEpoch &+= 1

        try isBypassed ? data.bypass(index: index) : data.enable(index: index)

        if reconnectChain {
            try await connect()
        }

        await delegate?.audioUnitChain(self, event: .didBypass(index: index, isBypassed: isBypassed))
    }

    /// Swaps the effects at two positions in the chain and reconnects.
    public func swapEffects(from indexA: Int, to indexB: Int) async throws {
        try await requireUnitsAnswer()

        connectionEpoch &+= 1

        try data.swapEffects(from: indexA, to: indexB)

        let moved = try [data.effect(at: indexA), data.effect(at: indexB)].compactMap(\.self)

        try await performGraphWork {
            for effect in moved {
                effect.avAudioUnit.auAudioUnit.reset()
            }
        }

        try await connect()
        await delegate?.audioUnitChain(self, event: .effectMoved(from: indexA, to: indexB))
    }

    // MARK: - Chain Resize

    /// Appends an empty insert slot to the end of the chain.
    public func appendInsert() async {
        data.appendSlot()
        insertCount = data.insertCount
        await delegate?.audioUnitChain(self, event: .didAppendInsert(count: insertCount))
    }

    /// Removes the last insert slot if it is empty and the chain is above its minimum size.
    public func removeLastInsert() async throws {
        try data.removeLastSlot()
        insertCount = data.insertCount
        await delegate?.audioUnitChain(self, event: .didRemoveInsert(count: insertCount))
    }

    /// Main effects chain connection method
    /// Called from client to hook the chain together
    /// firstNode would be something like a player, and last something like a mixer that's headed
    /// to the output.
    ///
    /// A change to the effects while this is suspended restarts it from the changed list, and an
    /// effect removed in that window is detached again if this connection re-attached it.
    public func connect() async throws {
        do {
            try await connectEffects(refusingUnallocated: false)
        } catch let refusal as RefusedConnection {
            throw refusal.error
        }
    }
}

/// A unit's refusal of the connection's format, raised by Core Audio as it connects or thrown by the
/// unit as it allocates.
struct RefusedConnection: Error {
    /// The unit at fault. A unit is connected as a destination first, so an edge between two blames
    /// the one it leads to.
    let effect: AudioUnitDescription

    let error: any Error
}

extension AudioUnitChain {
    /// ``connect()``, throwing ``RefusedConnection`` when a unit refuses its connection.
    ///
    /// - Parameter refusingUnallocated: whether a unit that takes the format and then refuses to
    ///   allocate for it throws too. The engine cannot start with one in its graph.
    func connectEffects(refusingUnallocated: Bool = true) async throws {
        guard let input else {
            throw NSError(description: "input is nil - no connection will be made")
        }

        guard let output else {
            throw NSError(description: "output is nil - no connection will be made")
        }

        while true {
            let epoch = connectionEpoch

            // A unit whose host died is left out like a bypassed one, its output disconnected
            // first: reconnecting around a dead unit still wired in re-initializes it, which raises.
            try await disconnectInvalidatedEffects()

            let effects = data.unbypassedEffects.filter { !InvalidatedAudioUnits.contains($0.avAudioUnit) }

            if try await connect(effects, input: input, output: output, epoch: epoch) {
                if refusingUnallocated { try await requireAllocated(effects) }

                let latency = isChainBypassed ? 0 : effects.map(\.avAudioUnit.latency).reduce(0, +)
                connectedLatency.withLock { $0 = latency }
                break
            }

            let linked = data.linkedEffects
            try await dispose(effects.filter { !linked.contains($0) && $0.avAudioUnit.engine != nil })
        }

        // NOTE: copy values out of concurrency

        effectsCount = data.effectsCount
    }
}

extension AudioUnitChain {
    /// One pass of ``connect()``. Returns `false` when the effects changed during it.
    private func connect(
        _ effects: [AudioUnitDescription],
        input: AVAudioNode,
        output: AVAudioNode,
        epoch: UInt64
    ) async throws -> Bool {
        func isCurrent() throws -> Bool {
            try requireCurrentIO(input: input, output: output)
            return connectionEpoch == epoch
        }

        guard try isCurrent() else { return false }

        // if there are no fx or the chain is bypassed connect input to output directly
        guard !isChainBypassed, let firstEffect = effects.first, let lastEffect = effects.last else {
            try await connect(input, to: output)
            return try isCurrent()
        }

        Log.debug("🔌 Connecting \(effects.count) unbypassed.")

        try await connect(input, to: firstEffect.avAudioUnit, blaming: firstEffect)
        guard try isCurrent() else { return false }

        for (source, destination) in zip(effects, effects.dropFirst()) {
            try await connect(source.avAudioUnit, to: destination.avAudioUnit, blaming: destination)
            guard try isCurrent() else { return false }
        }

        try await connect(lastEffect.avAudioUnit, to: output, blaming: lastEffect)
        guard try isCurrent() else { return false }

        // Allocation follows the connections: an allocated unit rejects a bus format change.
        try await performGraphWork {
            for effect in effects where !effect.avAudioUnit.auAudioUnit.renderResourcesAllocated {
                do {
                    try effect.avAudioUnit.auAudioUnit.allocateRenderResources()
                } catch {
                    Log.error(error)
                }
            }
        }

        return try isCurrent()
    }

    /// Throws for an effect that refuses to allocate for the format it was connected with.
    private func requireAllocated(_ effects: [AudioUnitDescription]) async throws {
        guard !isChainBypassed else { return }

        try await performGraphWork {
            for effect in effects where !effect.avAudioUnit.auAudioUnit.renderResourcesAllocated {
                do {
                    try effect.avAudioUnit.auAudioUnit.allocateRenderResources()
                } catch where (error as NSError).code == Int(kAudioUnitErr_FormatNotSupported) {
                    throw RefusedConnection(effect: effect, error: error)
                } catch {
                    Log.error(error)
                }
            }
        }
    }

    private func disconnectInvalidatedEffects() async throws {
        let dead = data.linkedEffects.map(\.avAudioUnit).filter {
            $0.engine != nil && InvalidatedAudioUnits.contains($0)
        }

        guard dead.isNotEmpty else { return }

        try await performGraphWork {
            for unit in dead where unit.engine != nil {
                try unit.disconnectOutput()
            }
        }
    }

    private func connect(
        _ firstNode: AVAudioNode,
        to secondNode: AVAudioNode,
        blaming effect: AudioUnitDescription? = nil
    ) async throws {
        do {
            try await delegate?.connectAndAttach(firstNode, to: secondNode, format: nil)
        } catch {
            guard let effect, error.exceptionOSStatus != nil else { throw error }
            throw RefusedConnection(effect: effect, error: error)
        }
    }

    /// Checked after every connection ``connect()`` makes.
    ///
    /// This is an actor, so `updateIO` and `dispose()` reenter it while a connection is suspended
    /// and replace both nodes. The remaining connections would otherwise wire the chain to nodes it
    /// no longer holds - a graph reaching no output, which nothing downstream can tell from a
    /// working one. Reported rather than reconnected: the caller that replaced the IO is already
    /// connecting the chain on its own path.
    private func requireCurrentIO(input: AVAudioNode, output: AVAudioNode) throws {
        guard self.input === input, self.output === output else {
            throw NSError(description: "The audio unit chain's IO was replaced while it was connecting")
        }
    }
}
