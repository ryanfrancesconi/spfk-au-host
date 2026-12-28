// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import os
import SPFKBase

/// Audio Unit v3 Host for loading external Audio Units and connecting them together
public actor AudioUnitChain {
    /// The default amount of inserts
    public static let defaultInsertCount = 4

    /// Delegate that will be sent notifications
    public weak var delegate: AudioUnitChainDelegate?

    /// first node in chain, generally a player or instrument
    public var input: AVAudioNode?

    /// last node in chain, generally a mixer or some kind of output
    public var output: AVAudioNode?

    /// The actor managing the effects slot array and per-slot state.
    public internal(set) var data: AudioUnitChainData

    /// The number of active effects, copied for synchronous access.
    public internal(set) var effectsCount: Int = 0

    /// The combined latency, in seconds, of the effects the signal passes through: 0 while the chain
    /// is bypassed. As of the last ``connect()``, and readable without waiting on the chain.
    public nonisolated var effectsLatency: TimeInterval { connectedLatency.withLock { $0 } }

    let connectedLatency = OSAllocatedUnfairLock<TimeInterval>(initialState: 0)

    /// flag if the entire effects chain is bypassed
    public internal(set) var isChainBypassed: Bool = false

    /// Amount of inserts available in this instance
    public internal(set) var insertCount = AudioUnitChain.defaultInsertCount

    /// Given to each unit as it is inserted, before the chain connects and allocates it, and taken
    /// back when the unit is removed.
    public let hostAUState: HostAUState?

    /// Moved by every change to the chain's effects, so a ``connect()`` suspended across the change
    /// knows its list is stale.
    var connectionEpoch: UInt64 = 0

    /// Which linked units ``requireUnitsAnswer()`` asks to answer before a slot changes.
    var isCheckedUnit: @Sendable (AVAudioUnit) -> Bool = { $0.isOutOfProcess }

    /// Throws when a unit's host does not answer.
    var hostCheck: @Sendable ([AVAudioUnit]) async throws -> Void = { units in
        try await AudioUnitHostCheck.requireAnswer(from: units)
    }

    /// Reads a unit's state for ``snapshot()``, bounded by `fullStateReadTimeout` for a checked unit.
    var readFullState: @Sendable (AVAudioUnit) -> Data? = { AudioUnitChain.fullStatePlistData(of: $0) }
    var fullStateReadTimeout: Duration = AudioUnitHostingError.hostCallTimeout

    // MARK: - Initialization

    /// Create a chain with the default number of inserts
    public init(delegate: AudioUnitChainDelegate, hostAUState: HostAUState? = nil) {
        self.delegate = delegate
        self.hostAUState = hostAUState
        data = AudioUnitChainData(insertCount: AudioUnitChain.defaultInsertCount)
        InvalidatedAudioUnits.startObserving()
    }

    /// Initialize the manager with an arbritary amount of inserts
    public init(delegate: AudioUnitChainDelegate, inserts: Int, hostAUState: HostAUState? = nil) {
        self.delegate = delegate
        self.hostAUState = hostAUState

        data = AudioUnitChainData(insertCount: inserts)
        InvalidatedAudioUnits.startObserving()
    }

    /// Create a chain with the default number of inserts, input, and output nodes.
    public init(
        delegate: AudioUnitChainDelegate,
        input: AVAudioNode,
        output: AVAudioNode,
        hostAUState: HostAUState? = nil
    ) async throws {
        self.delegate = delegate
        self.hostAUState = hostAUState

        data = AudioUnitChainData(insertCount: AudioUnitChain.defaultInsertCount)
        InvalidatedAudioUnits.startObserving()

        try await updateIO(input: input, output: output)
    }

    /// Updates the input and output nodes and reconnects the chain.
    public func updateIO(input: AVAudioNode, output: AVAudioNode) async throws {
        self.input = input
        self.output = output

        try await connect()
    }

    /// Clear all linked units previous processing state. IE, Panic button.
    public func reset() async throws {
        let effects = data.linkedEffects

        try await performGraphWork {
            for effect in effects {
                effect.avAudioUnit.reset()
            }
        }
    }

    // MARK: - Dispose

    /// Should be called when done with this class to release references
    public func dispose() async throws {
        try await removeAllEffects()
        delegate = nil
        input = nil
        output = nil
    }
}

extension AudioUnitChain {
    /// Runs `work` through the delegate, where it makes its connections. With no delegate there are
    /// no connections to order against, so `work` runs here.
    func performGraphWork(_ work: @Sendable () throws -> Void) async throws {
        if let delegate {
            try await delegate.performGraphWork(work)
        } else {
            try work()
        }
    }

    /// Takes back the host's blocks and render observer from `effects` and detaches them from the graph.
    func dispose(_ effects: [AudioUnitDescription]) async throws {
        guard effects.isNotEmpty else { return }

        let hostAUState = hostAUState

        // Every effect is detached even when one throws, so none is left in the graph.
        try await performGraphWork {
            var firstError: (any Error)?

            for effect in effects {
                hostAUState?.detach(from: effect.avAudioUnit.auAudioUnit)

                do {
                    try effect.dispose()
                } catch {
                    firstError = firstError ?? error
                }
            }

            if let firstError { throw firstError }
        }
    }

    func removeAllEffects() async throws {
        try await requireUnitsAnswer()

        connectionEpoch &+= 1
        try await dispose(data.removeAll())
    }
}

extension AudioUnitChain {
    /// A human-readable summary of the effects chain, e.g. `"2/6 Audio Units: AUDelay, AUReverb"`.
    public var effectsDescription: String {
        get async {
            let count = data.insertCount
            let effects = data.linkedEffects
            let audioUnitNames: [String] = effects.compactMap(\.name)

            var value = "\(effects.count)/\(count) Audio Unit\(effects.pluralString)"

            if effects.count > 0 {
                value += ": \(audioUnitNames.joined(separator: ", "))"
            }

            return value
        }
    }

    /// A multi-line description of the chain's input, effects, and output connections.
    public var connectionDescription: String {
        get async {
            guard let input, let output else { return "no I/O set" }

            let inputDesc = input.ioConnectionDescription
            let outputDesc = output.ioConnectionDescription
            let effectsDesc = await effectsDescription

            return """
              Input: \(inputDesc)
            Effects: \(effectsDesc)
             Output: \(outputDesc)
            """
        }
    }
}
