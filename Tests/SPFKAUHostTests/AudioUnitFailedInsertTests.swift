// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKAudioBase
import SPFKAUHostTesting
import SPFKBase
import Testing

@testable import SPFKAUHost

@Suite(.serialized, .timeLimit(.minutes(1)), .tags(.audioUnit))
final class AudioUnitFailedInsertTests {
    private let delay = AudioUnitTestContent.auDelayDesc

    /// The chain holds its delegate weakly, and makes no connection without one.
    private var delegates: [EngineChainDelegate] = []

    init() async throws {
        try await PassThroughAU.registerAll()
    }

    private func makeChain(sampleRate: Double = 48000) async throws -> AudioUnitChain {
        let delegate = EngineChainDelegate(sampleRate: sampleRate)
        delegates.append(delegate)

        let chain = AudioUnitChain(delegate: delegate)
        try await chain.updateIO(input: AVAudioPlayerNode(), output: AVAudioMixerNode())
        return chain
    }

    private func insert(_ description: AudioComponentDescription, at index: Int, state: [String: Any]? = nil) throws -> AudioUnitInsert {
        let data = try state.map { try PropertyListSerialization.data(fromPropertyList: $0, format: .xml, options: 0) }
        return AudioUnitInsert(uid: description.uid, index: index, isBypassed: false, name: "Saved", fullStatePlistData: data)
    }

    @Test(arguments: [RateRefusingAU.componentDescription, AllocationRefusingAU.componentDescription].map(\.uid))
    func aRefusedRateFailsOnlyItsOwnSlot(uid: String) async throws {
        let refusing = try #require(AudioComponentDescription(uid: uid))
        let chain = try await makeChain(sampleRate: 44100)

        let errors = try await chain.load(inserts: [insert(delay, at: 0), insert(refusing, at: 1), insert(delay, at: 2)])

        #expect(errors.map { $0 != nil } == [false, true, false, false])
        #expect(await chain.data.effectsChain.map { $0 != nil } == [true, false, true, false])
        try await chain.dispose()
    }

    @Test func aUnitThatDoesNotTakeItsStateIsNotLinked() async throws {
        let chain = try await makeChain(sampleRate: 48000)

        let errors = try await chain.load(inserts: [insert(StateRefusingAU.componentDescription, at: 0, state: ["a": 1])])

        #expect(errors[0] is AudioUnitHostingError)
        #expect(try await chain.data.effect(at: 0) == nil)
        try await chain.dispose()
    }

    // MARK: - Kept settings

    private let refusing = RateRefusingAU.componentDescription

    /// The refusing unit's settings in slot 1, as a workspace saves them, failed at 44.1 kHz.
    private func failedChain() async throws -> (AudioUnitChain, AudioUnitInsert) {
        let chain = try await makeChain(sampleRate: 44100)
        var saved = try insert(refusing, at: 1, state: ["a": 1])
        saved.isBypassed = false
        saved.isWindowVisible = true
        saved.windowFrame = CG.Rect(cgRect: CGRect(x: 10, y: 20, width: 300, height: 200))

        try await chain.load(inserts: [insert(delay, at: 0), saved])
        try #require(await chain.data.failedInserts.keys.sorted() == [1])
        return (chain, saved)
    }

    /// A rate change that the unit refuses, then the change back.
    @Test func aFailedUnitComesBackWithItsSettingsThroughSnapshots() async throws {
        let (chain, saved) = try await failedChain()

        let refused = try await chain.snapshot()
        #expect(refused.inserts.map(\.index) == [0])
        #expect(refused.failedInserts.map(\.insert) == [saved])

        let stillRefused = try await makeChain(sampleRate: 44100)
        try await stillRefused.restore(refused)
        #expect(try await stillRefused.snapshot().failedInserts.map(\.insert) == [saved])

        let accepted = try await makeChain()
        let errors = try await accepted.restore(stillRefused.snapshot())
        #expect(errors.allSatisfy { $0 == nil })
        #expect(await accepted.data.failedInserts.isEmpty)
        #expect(try await accepted.data.effect(at: 1)?.audioComponentDescription.uid == refusing.uid)

        for chain in [chain, stillRefused, accepted] { try await chain.dispose() }
    }

    /// The whole chain's bypass has nothing loaded to apply to, and must hold for the unit's return.
    @Test func aBypassedChainWithOnlyAFailedUnitStaysBypassed() async throws {
        let chain = try await makeChain(sampleRate: 44100)
        try await chain.load(inserts: [insert(refusing, at: 0)])
        try await chain.bypassEffects(state: true)

        let rebuilt = try await makeChain(sampleRate: 44100)
        try await rebuilt.restore(chain.snapshot())

        #expect(await rebuilt.isChainBypassed)
        try await chain.dispose()
        try await rebuilt.dispose()
    }

    // MARK: - Slot operations

    @Test func swappingMovesTheFailedUnit() async throws {
        let (chain, saved) = try await failedChain()

        try await chain.swapEffects(from: 1, to: 0)

        var moved = saved
        moved.index = 0
        #expect(await chain.data.failedInserts.mapValues(\.insert) == [0: moved])
        #expect(try await chain.data.effect(at: 1) != nil)
        try await chain.dispose()
    }

    @Test func removingAndReplacingClearTheFailedUnit() async throws {
        let (chain, _) = try await failedChain()

        try await chain.removeEffect(at: 1)
        #expect(await chain.data.failedInserts.isEmpty)

        try await chain.load(inserts: [insert(refusing, at: 1)])
        try #require(await chain.data.failedInserts.count == 1)
        try await chain.insertAudioUnit(componentDescription: delay, at: 1)
        #expect(await chain.data.failedInserts.isEmpty)

        try await chain.load(inserts: [insert(refusing, at: 2)])
        try #require(await chain.data.failedInserts.count == 1)
        try await chain.removeEffects()
        #expect(await chain.data.failedInserts.isEmpty)
        try await chain.dispose()
    }

    @Test func aLastSlotHoldingAFailedUnitIsNotRemoved() async throws {
        let chain = try await makeChain(sampleRate: 44100)
        await chain.appendInsert()
        let last = await chain.insertCount - 1
        try await chain.load(inserts: [insert(refusing, at: last)])

        await #expect(throws: (any Error).self) { try await chain.removeLastInsert() }

        try await chain.removeEffect(at: last)
        try await chain.removeLastInsert()
        try await chain.dispose()
    }

    // MARK: - Trying again

    @Test func aRetryThatWorksLoadsTheUnit() async throws {
        let chain = try await makeChain()
        try await chain.setFailed(insert(refusing, at: 1), at: 1)

        try await chain.retryInsert(at: 1)

        #expect(await chain.data.failedInserts.isEmpty)
        #expect(try await chain.data.effect(at: 1)?.avAudioUnit.engine === delegates.last?.engine)
        try await chain.dispose()
    }

    @Test(arguments: [RateRefusingAU.componentDescription, AllocationRefusingAU.componentDescription].map(\.uid))
    func aRetryThatFailsAgainKeepsTheUnitAndTheChain(uid: String) async throws {
        let refusing = try #require(AudioComponentDescription(uid: uid))
        let chain = try await makeChain(sampleRate: 44100)
        let saved = try insert(refusing, at: 1)
        try await chain.load(inserts: [insert(delay, at: 0), saved])

        await #expect(throws: (any Error).self) { try await chain.retryInsert(at: 1) }

        #expect(await chain.data.failedInserts.mapValues(\.insert) == [1: saved])
        let input = try #require(await chain.input)
        let delayUnit = try #require(await chain.data.effect(at: 0)).avAudioUnit
        #expect(input.engine?.outputConnectionPoints(for: input, outputBus: 0).first?.node === delayUnit)
        #expect(delayUnit.hasOutputConnection)
        try await chain.dispose()
    }

    // MARK: - Picking a unit

    @Test func aFailedPickIsKeptInAnEmptySlot() async throws {
        let chain = try await makeChain(sampleRate: 44100)

        await #expect(throws: (any Error).self) {
            try await chain.insertAudioUnit(componentDescription: refusing, at: 1)
        }

        let failed = try #require(await chain.data.failedInserts[1])
        #expect(failed.insert.uid == refusing.uid)
        #expect(failed.insert.name == "Rate Refusing")
        #expect(try await chain.data.effect(at: 1) == nil)
        try await chain.dispose()
    }

    @Test func aFailedPickLeavesAnEarlierFailedUnitsSettings() async throws {
        let (chain, saved) = try await failedChain()

        await #expect(throws: (any Error).self) {
            try await chain.insertAudioUnit(componentDescription: AllocationRefusingAU.componentDescription, at: 1)
        }

        #expect(await chain.data.failedInserts.mapValues(\.insert) == [1: saved])
        try await chain.dispose()
    }

    @Test(arguments: [RateRefusingAU.componentDescription, AllocationRefusingAU.componentDescription].map(\.uid))
    func aFailedPickLeavesTheWorkingUnitPlaying(uid: String) async throws {
        let refusing = try #require(AudioComponentDescription(uid: uid))
        let chain = try await makeChain(sampleRate: 44100)
        try await chain.insertAudioUnit(componentDescription: delay, at: 1)
        let working = try #require(await chain.data.effect(at: 1)).avAudioUnit

        await #expect(throws: (any Error).self) {
            try await chain.insertAudioUnit(componentDescription: refusing, at: 1)
        }

        #expect(try await chain.data.effect(at: 1)?.avAudioUnit === working)
        #expect(await chain.data.failedInserts.isEmpty)
        #expect(working.hasOutputConnection)
        #expect(working.auAudioUnit.renderResourcesAllocated)
        try await chain.dispose()
    }
}

extension AudioUnitChain {
    fileprivate func setFailed(_ insert: AudioUnitInsert, at index: Int) throws {
        try data.keepFailed(insert, error: AudioUnitHostingError.instantiationTimedOut, at: index)
    }
}
