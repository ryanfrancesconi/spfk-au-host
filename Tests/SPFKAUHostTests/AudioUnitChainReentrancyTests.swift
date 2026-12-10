// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import SPFKAudioBase
import SPFKAUHost
import SPFKAUHostTesting
import SPFKBase
import Testing

/// Attaches and connects into a real engine, and runs a hook inside the next connection: the
/// suspension a concurrent chain mutation reenters the actor through.
final class EngineChainDelegate: AudioUnitChainDelegate {
    let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)
    private let hook = OSAllocatedUnfairLock<(@Sendable () async throws -> Void)?>(initialState: nil)
    private let withholding = OSAllocatedUnfairLock(initialState: false)

    /// When set, graph work handed to the delegate is dropped instead of run.
    var withholdsGraphWork: Bool {
        get { withholding.withLock { $0 } }
        set { withholding.withLock { $0 = newValue } }
    }

    /// Runs once, inside the next `connectAndAttach`, before the connection is made.
    func interposeOnNextConnect(_ body: @escaping @Sendable () async throws -> Void) {
        hook.withLock { $0 = body }
    }

    func audioUnitChain(_ audioUnitChain: AudioUnitChain, event: AudioUnitChainEvent) async {}

    func connectAndAttach(_ node1: AVAudioNode, to node2: AVAudioNode, format: AVAudioFormat?) async throws {
        let pending = hook.withLock { hook in
            defer { hook = nil }
            return hook
        }
        try await pending?()

        guard let resolved = format ?? self.format else { return }
        let engine = engine
        try ExceptionTrap.withThrowing {
            engine.connectAndAttach(node1, to: node2, format: resolved)
        }
    }

    func performGraphWork(_ work: @Sendable () throws -> Void) async throws {
        guard !withholdsGraphWork else { return }
        try work()
    }

    var availableAudioUnitComponents: [AVAudioUnitComponent]? { [] }
    var audioUnitManufacturerCollection: [AudioUnitManufacturerCollection] { [] }
}

@Suite(.serialized, .tags(.audioUnit))
struct AudioUnitChainReentrancyTests {
    private func makeChain() async throws -> (EngineChainDelegate, AudioUnitChain) {
        let delegate = EngineChainDelegate()
        let chain = AudioUnitChain(delegate: delegate)
        try await chain.updateIO(input: AVAudioPlayerNode(), output: AVAudioMixerNode())
        return (delegate, chain)
    }

    /// `connect()` reads the effects once and suspends per edge. A unit removed in that window is
    /// detached by its removal and must stay detached.
    @Test func aUnitRemovedWhileConnectIsSuspendedStaysDetached() async throws {
        let (delegate, chain) = try await makeChain()

        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auDelayDesc, at: 0)
        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auMatrixReverbDesc, at: 1)

        let removed = try #require(await chain.data.effect(at: 0)).avAudioUnit
        #expect(removed.engine === delegate.engine)

        delegate.interposeOnNextConnect {
            try await chain.removeEffect(at: 0)
        }

        try await chain.connect()

        #expect(removed.engine == nil, "the removed unit was attached to the engine again")
        try await chain.dispose()
    }

    /// `insertAudioUnit(from:)` applies the saved state after its insert returns. A remove and a
    /// different insert at the same slot in that window must not receive it.
    @Test func aRestoredStateGoesOnlyToTheUnitItWasSavedFor() async throws {
        let (delegate, chain) = try await makeChain()
        let desc = AudioUnitTestContent.auDelayDesc

        let template = try #require(try await AudioUnitChain.createEffect(componentDescription: desc))
        let parameter = try #require(template.auAudioUnit.parameterTree?.allParameters.first)
        let saved = parameter.value == parameter.maxValue ? parameter.minValue : parameter.maxValue
        parameter.value = saved
        let fullState = try #require(template.auAudioUnit.fullState)

        // The parameter read reflects a state applied through `fullState`.
        let control = try #require(try await AudioUnitChain.createEffect(componentDescription: desc))
        control.auAudioUnit.fullState = fullState
        try #require(control.auAudioUnit.parameterTree?.parameter(withAddress: parameter.address)?.value == saved)

        let plist = try PropertyListSerialization.data(fromPropertyList: fullState, format: .xml, options: 0)
        let insert = AudioUnitInsert(uid: desc.uid, index: 0, isBypassed: false, fullStatePlistData: plist)

        delegate.interposeOnNextConnect {
            try await chain.removeEffect(at: 0)
            try await chain.insertAudioUnit(componentDescription: desc, at: 0)
        }

        try await chain.insertAudioUnit(from: insert, at: 0)

        let current = try #require(await chain.data.effect(at: 0)).avAudioUnit
        let value = current.auAudioUnit.parameterTree?.parameter(withAddress: parameter.address)?.value

        #expect(value != saved, "the state saved for one unit was applied to the unit that replaced it")
        try await chain.dispose()
    }

    /// Detaching and allocating are graph changes, made only through the delegate, in the domain
    /// that makes its connections.
    @Test func theChainDetachesAndAllocatesOnlyThroughItsDelegate() async throws {
        let (delegate, chain) = try await makeChain()

        delegate.withholdsGraphWork = true
        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auDelayDesc, at: 0)
        let unit = try #require(await chain.data.effect(at: 0)).avAudioUnit

        #expect(unit.engine === delegate.engine)
        #expect(!unit.auAudioUnit.renderResourcesAllocated, "the chain allocated the unit itself")

        try await chain.removeEffect(at: 0)
        #expect(unit.engine === delegate.engine, "the chain detached the unit itself")

        delegate.withholdsGraphWork = false
        try await chain.dispose()
    }
}
