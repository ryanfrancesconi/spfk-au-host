// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import Testing

@testable import SPFKAUHost

/// Probes that block their thread until released, for the units named; every other probe answers.
private final class HangingProbes: Sendable {
    private let hung: Set<ObjectIdentifier>
    private let isReleased = OSAllocatedUnfairLock(initialState: false)

    init(_ units: [AVAudioUnit]) {
        hung = Set(units.map(ObjectIdentifier.init))
    }

    func probe(_ unit: AVAudioUnit) {
        guard hung.contains(ObjectIdentifier(unit)) else { return }

        while !isReleased.withLock({ $0 }) {
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func release() {
        isReleased.withLock { $0 = true }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AudioUnitHostCheckTests {
    @Test func aHungUnitIsNamed() async throws {
        let answering = AVAudioUnitDelay()
        let hung = AVAudioUnitReverb()
        let probes = HangingProbes([hung])
        defer { probes.release() }

        await #expect(throws: AudioUnitHostNotResponding(name: hung.name)) {
            try await AudioUnitHostCheck.requireAnswer(
                from: [answering, hung], timeout: .milliseconds(200), probe: probes.probe
            )
        }
    }

    @Test func everyUnitAnswering() async throws {
        let probes = HangingProbes([])

        try await AudioUnitHostCheck.requireAnswer(
            from: [AVAudioUnitDelay(), AVAudioUnitReverb()], timeout: .seconds(30), probe: probes.probe
        )
    }

    @Test func anInvalidatedUnitCountsAsAnswering() async throws {
        let unit = AVAudioUnitDelay()
        let probes = HangingProbes([unit])
        defer { probes.release() }

        let isFinished = OSAllocatedUnfairLock(initialState: false)
        let caller = Task {
            defer { isFinished.withLock { $0 = true } }
            try await AudioUnitHostCheck.requireAnswer(from: [unit], timeout: .seconds(30), probe: probes.probe)
        }

        // Posted until the check ends, since the wait may not be observing yet.
        while !isFinished.withLock({ $0 }) {
            NotificationCenter.default.post(name: .componentInstanceInvalidation, object: unit.auAudioUnit)
            try await Task.sleep(for: .milliseconds(50))
        }

        try await caller.value
    }

    /// A slow answer followed by a hang: probed one after the other, the two take their sum.
    @Test func unitsAreProbedConcurrently() async throws {
        let slow = AVAudioUnitDelay()
        let hung = AVAudioUnitReverb()
        let probes = HangingProbes([hung])
        defer { probes.release() }

        let timeout = Duration.seconds(1)
        let clock = ContinuousClock()
        let start = clock.now

        await #expect(throws: AudioUnitHostNotResponding(name: hung.name)) {
            try await AudioUnitHostCheck.requireAnswer(from: [slow, hung], timeout: timeout) { unit in
                if unit === slow { Thread.sleep(forTimeInterval: 0.8) }
                probes.probe(unit)
            }
        }

        #expect(clock.now - start < .milliseconds(1600))
    }

    @Test func aHungCallIsAbandonedAndNamesTheUnit() async throws {
        let unit = AVAudioUnitReverb()
        let probes = HangingProbes([unit])
        defer { probes.release() }

        await #expect(throws: AudioUnitHostNotResponding(name: unit.name)) {
            try await AudioUnitHostCheck.call(into: unit, timeout: .milliseconds(200)) { probes.probe(unit) }
        }
    }

    @Test func anAnsweringCallReturnsItsResult() async throws {
        let unit = AVAudioUnitDelay()
        let latency = try await AudioUnitHostCheck.call(into: unit, timeout: .seconds(30)) { unit.auAudioUnit.latency }
        #expect(latency == unit.auAudioUnit.latency)
    }

    @Test func noUnitsReturnsAtOnce() async throws {
        try await AudioUnitHostCheck.requireAnswer(from: [], timeout: .milliseconds(1)) { _ in
            Issue.record("probed with no units")
        }
    }

    #if os(macOS)
        @Test func onlyOutOfProcessUnitsAreListed() async throws {
            let engine = AVAudioEngine()
            let inProcess = AVAudioUnitDelay()
            let player = AVAudioPlayerNode()
            let outOfProcess = try #require(
                try await AudioUnitChain.createEffect(
                    componentDescription: inProcess.audioComponentDescription, options: .loadOutOfProcess
                )
            )
            try #require(outOfProcess.isOutOfProcess, "AUDelay did not load out of process")

            for node in [inProcess, player, outOfProcess] {
                engine.attach(node)
            }

            #expect(!inProcess.isOutOfProcess)

            let listed = engine.outOfProcessAudioUnits
            #expect(listed.count == 1)
            #expect(listed.first === outOfProcess)
        }
    #endif
}
