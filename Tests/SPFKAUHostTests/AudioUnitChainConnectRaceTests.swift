// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import SPFKAudioBase
import SPFKAUHost
import SPFKBase
import SPFKTesting
import Testing
import SPFKAUHostTesting

/// Records what was connected, and runs a hook inside the next connection - the suspension a
/// concurrent `updateIO`/`dispose` reenters the actor through.
final class RecordingChainDelegate: AudioUnitChainDelegate {
    private struct State {
        var interpose: (@Sendable () async throws -> Void)?
        var connections: [(AVAudioNode, AVAudioNode)] = []
    }

    private let content = AudioUnitTestContent()
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Runs once, inside the next `connectAndAttach`, before the connection is recorded.
    var interposeOnNextConnect: (@Sendable () async throws -> Void)? {
        get { state.withLock { $0.interpose } }
        set { state.withLock { $0.interpose = newValue } }
    }

    var connections: [(AVAudioNode, AVAudioNode)] {
        get { state.withLock { $0.connections } }
        set { state.withLock { $0.connections = newValue } }
    }

    func audioUnitChain(_ audioUnitChain: AudioUnitChain, event: AudioUnitChainEvent) async {}

    func connectAndAttach(_ node1: AVAudioNode, to node2: AVAudioNode, format: AVAudioFormat?) async throws {
        let hook = state.withLock { state in
            defer { state.interpose = nil }
            return state.interpose
        }
        try await hook?()

        state.withLock { $0.connections.append((node1, node2)) }
    }

    func performGraphWork(_ work: @Sendable () throws -> Void) async throws {
        try work()
    }

    var availableAudioUnitComponents: [AVAudioUnitComponent]? {
        content.availableAudioUnitComponents
    }

    var audioUnitManufacturerCollection: [AudioUnitManufacturerCollection] {
        content.audioUnitManufacturerCollection
    }
}

@Suite(.serialized)
struct AudioUnitChainConnectRaceTests {
    /// `connect()` binds `input` and `output` once and then makes a chain of connections across
    /// suspensions. `AudioUnitChain` is an actor, so `dispose()` reenters it in that window and
    /// releases both - and the connections that follow would wire the chain to nodes it no longer
    /// holds, reporting success.
    @Test func connectReportsWhenDisposeReleasesTheIOWhileItIsSuspended() async throws {
        let delegate = RecordingChainDelegate()
        let chain = AudioUnitChain(delegate: delegate)

        let input = AVAudioPlayerNode()
        let output = AVAudioMixerNode()
        try await chain.updateIO(input: input, output: output)

        delegate.connections.removeAll()

        delegate.interposeOnNextConnect = {
            try await chain.dispose()
        }

        await #expect(throws: (any Error).self) {
            try await chain.connect()
        }
    }

    /// The inverse: `updateIO` replaces both nodes rather than clearing them, so the remaining
    /// connections have somewhere wrong to land rather than nowhere. The tail of the chain must not
    /// reach the output the chain has already replaced.
    @Test func connectDoesNotWireTheChainTailToAReplacedOutput() async throws {
        let delegate = RecordingChainDelegate()
        let chain = AudioUnitChain(delegate: delegate)

        let staleInput = AVAudioPlayerNode()
        let staleOutput = AVAudioMixerNode()
        try await chain.updateIO(input: staleInput, output: staleOutput)

        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auDelayDesc, at: 0)
        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auMatrixReverbDesc, at: 1)

        let currentInput = AVAudioPlayerNode()
        let currentOutput = AVAudioMixerNode()

        delegate.connections.removeAll()

        delegate.interposeOnNextConnect = {
            try await chain.updateIO(input: currentInput, output: currentOutput)
        }

        await #expect(throws: (any Error).self) {
            try await chain.connect()
        }

        let reachedStaleOutput = delegate.connections.contains { $0.1 === staleOutput }

        #expect(
            !reachedStaleOutput,
            "the chain tail was wired to the output that had already been replaced"
        )
    }
}
