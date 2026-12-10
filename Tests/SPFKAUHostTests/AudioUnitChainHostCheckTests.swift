// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import SPFKAudioBase
import SPFKAUHostTesting
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAUHost

/// Forwards to an `EngineChainDelegate` and records every call the chain makes into it.
private final class HostCheckChainDelegate: AudioUnitChainDelegate {
    let inner = EngineChainDelegate()
    private let state = OSAllocatedUnfairLock<[String]>(initialState: [])
    private let eventState = OSAllocatedUnfairLock<[AudioUnitChainEvent]>(initialState: [])

    var engine: AVAudioEngine { inner.engine }
    var calls: [String] { state.withLock { $0 } }
    var events: [AudioUnitChainEvent] { eventState.withLock { $0 } }

    func clear() {
        state.withLock { $0 = [] }
        eventState.withLock { $0 = [] }
    }

    func audioUnitChain(_ audioUnitChain: AudioUnitChain, event: AudioUnitChainEvent) async {
        state.withLock { $0.append("event \(event)") }
        eventState.withLock { $0.append(event) }
    }

    func connectAndAttach(_ node1: AVAudioNode, to node2: AVAudioNode, format: AVAudioFormat?) async throws {
        state.withLock { $0.append("connect") }
        try await inner.connectAndAttach(node1, to: node2, format: format)
    }

    func performGraphWork(_ work: @Sendable () throws -> Void) async throws {
        state.withLock { $0.append("graph work") }
        try await inner.performGraphWork(work)
    }

    var availableAudioUnitComponents: [AVAudioUnitComponent]? { [] }
    var audioUnitManufacturerCollection: [AudioUnitManufacturerCollection] { [] }
}

/// The units each host check was asked about, in call order.
private final class CheckRecorder: Sendable {
    private let state = OSAllocatedUnfairLock<[Set<ObjectIdentifier>]>(initialState: [])

    var calls: [Set<ObjectIdentifier>] { state.withLock { $0 } }

    /// Records `units` and returns how many checks have been made, this one included.
    @discardableResult
    func record(_ units: [AVAudioUnit]) -> Int {
        state.withLock {
            $0.append(Set(units.map(ObjectIdentifier.init)))
            return $0.count
        }
    }
}

/// Everything a refused edit must leave as it was.
private struct ChainState: Equatable {
    let linked: [ObjectIdentifier]
    let bypassed: [Bool]
    let isChainBypassed: Bool
    let attached: Set<ObjectIdentifier>
    let inputDestinations: [ObjectIdentifier?]
}

private enum Mutation: String, CaseIterable, Sendable {
    case remove, bypass, enable, bypassChain, swap, removeAll, dispose, insertIntoEmpty, insertIntoOccupied

    func run(on chain: AudioUnitChain) async throws {
        switch self {
        case .remove: try await chain.removeEffect(at: 0)
        case .bypass: try await chain.bypassEffect(at: 0, isBypassed: true)
        case .enable: try await chain.bypassEffect(at: 1, isBypassed: false)
        case .bypassChain: try await chain.bypassEffects(state: true)
        case .swap: try await chain.swapEffects(from: 0, to: 2)
        case .removeAll: try await chain.removeEffects()
        case .dispose: try await chain.dispose()
        case .insertIntoEmpty: try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auFilterDesc, at: 2)
        case .insertIntoOccupied: try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auFilterDesc, at: 0)
        }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)), .tags(.audioUnit))
struct AudioUnitChainHostCheckTests {
    /// Slot 0 holds an AUDelay, slot 1 a bypassed AUMatrixReverb, slots 2 and 3 are empty. Every
    /// linked unit counts as out of process, and the check passes until a test replaces it.
    private func makeChain() async throws -> (HostCheckChainDelegate, AudioUnitChain) {
        let delegate = HostCheckChainDelegate()
        let chain = AudioUnitChain(delegate: delegate)
        await chain.setHostCheck(isCheckedUnit: { _ in true }, hostCheck: { _ in })

        try await chain.updateIO(input: AVAudioPlayerNode(), output: AVAudioMixerNode())
        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auDelayDesc, at: 0)
        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auMatrixReverbDesc, at: 1)
        try await chain.bypassEffect(at: 1, isBypassed: true)

        delegate.clear()
        return (delegate, chain)
    }

    private func tearDown(_ chain: AudioUnitChain) async throws {
        await chain.setHostCheck(isCheckedUnit: { _ in true }, hostCheck: { _ in })
        try await chain.dispose()
    }

    private func state(of chain: AudioUnitChain, engine: AVAudioEngine) async throws -> ChainState {
        let data = await chain.data
        let input = try #require(await chain.input)
        var bypassed: [Bool] = []

        for index in 0 ..< (await data.insertCount) {
            try await bypassed.append(data.isBypassed(at: index))
        }

        return await ChainState(
            linked: data.linkedEffects.map { ObjectIdentifier($0.avAudioUnit) },
            bypassed: bypassed,
            isChainBypassed: chain.isChainBypassed,
            attached: Set(engine.attachedNodes.map(ObjectIdentifier.init)),
            inputDestinations: engine.outputConnectionPoints(for: input, outputBus: 0).map { $0.node.map(ObjectIdentifier.init) }
        )
    }

    private func ids(_ chain: AudioUnitChain) async -> Set<ObjectIdentifier> {
        await Set(chain.data.linkedEffects.map { ObjectIdentifier($0.avAudioUnit) })
    }

    // MARK: - Ordering

    @Test(arguments: Mutation.allCases)
    fileprivate func aRefusedEditChangesNothing(_ mutation: Mutation) async throws {
        let (delegate, chain) = try await makeChain()
        let before = try await state(of: chain, engine: delegate.engine)
        let linked = await ids(chain)
        let recorder = CheckRecorder()

        await chain.setHostCheck(isCheckedUnit: { _ in true }) { units in
            recorder.record(units)
            throw AudioUnitHostNotResponding(name: "hung")
        }

        await #expect(throws: AudioUnitHostNotResponding(name: "hung")) {
            try await mutation.run(on: chain)
        }

        #expect(try await state(of: chain, engine: delegate.engine) == before)
        #expect(delegate.calls.isEmpty, "the refused edit reached the delegate: \(delegate.calls)")
        #expect(recorder.calls == [linked])

        try await tearDown(chain)
    }

    /// `load(inserts:)` reports each slot's failure, so a refused slot keeps its unit and the
    /// chain still connects.
    @Test func aRefusedRestoreFailsTheSlotAndStillConnects() async throws {
        let (delegate, chain) = try await makeChain()
        let unit = try #require(await chain.data.effect(at: 0)).avAudioUnit

        await chain.setHostCheck(isCheckedUnit: { _ in true }) { _ in
            throw AudioUnitHostNotResponding(name: "hung")
        }

        let insert = AudioUnitInsert(uid: AudioUnitTestContent.auFilterDesc.uid, index: 0, isBypassed: false)
        let errors = try await chain.restore(insertCount: AudioUnitChain.defaultInsertCount, inserts: [insert])

        #expect(errors.first.flatMap { $0 as? AudioUnitHostNotResponding } == AudioUnitHostNotResponding(name: "hung"))
        #expect(try await chain.data.effect(at: 0)?.avAudioUnit === unit)

        let failures = delegate.events.compactMap { event -> (Int, Error)? in
            guard case let .restoreFailed(index, _, error) = event else { return nil }
            return (index, error)
        }
        #expect(failures.count == 1)
        #expect(failures.first?.0 == 0)
        #expect(failures.first?.1 is AudioUnitHostNotResponding)
        #expect(delegate.calls.contains("connect"), "the restore did not connect the chain")

        try await tearDown(chain)
    }

    // MARK: - Reentrancy

    /// An insert landing while a removal's check is suspended is checked before the removal proceeds.
    @Test func aUnitInsertedDuringTheCheckIsCheckedBeforeTheEdit() async throws {
        let (_, chain) = try await makeChain()
        let recorder = CheckRecorder()

        await chain.setHostCheck(isCheckedUnit: { _ in true }) { units in
            if recorder.record(units) == 1 {
                try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auFilterDesc, at: 2)
            }
        }

        let original = await ids(chain)
        try await chain.removeEffect(at: 0)

        let inserted = try #require(await chain.data.effect(at: 2)).avAudioUnit
        let calls = recorder.calls

        // The removal's, the nested insert's two (on entry and before assigning), the removal's again.
        #expect(calls.count == 4)
        #expect(calls.first == original)
        #expect(calls.last?.contains(ObjectIdentifier(inserted)) == true)
        #expect(try await chain.data.effect(at: 0) == nil)

        try await tearDown(chain)
    }

    @Test func aHungUnitInsertedDuringTheCheckRefusesTheEdit() async throws {
        let (_, chain) = try await makeChain()
        let original = await ids(chain)
        let recorder = CheckRecorder()

        await chain.setHostCheck(isCheckedUnit: { _ in true }) { units in
            if recorder.record(units) == 1 {
                try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auFilterDesc, at: 2)
            }

            if let added = units.first(where: { !original.contains(ObjectIdentifier($0)) }) {
                throw AudioUnitHostNotResponding(name: added.name)
            }
        }

        await #expect(throws: AudioUnitHostNotResponding.self) {
            try await chain.removeEffect(at: 0)
        }

        let inserted = try #require(await chain.data.effect(at: 2)).avAudioUnit
        #expect(await ids(chain) == original.union([ObjectIdentifier(inserted)]))
        #expect(try await chain.data.effect(at: 0) != nil)

        try await tearDown(chain)
    }
}
