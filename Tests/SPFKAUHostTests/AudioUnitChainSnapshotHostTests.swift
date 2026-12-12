// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import SPFKAUHostTesting
import Testing

@testable import SPFKAUHost

/// A state read that blocks its thread until released, standing in for a hung hosting process.
private final class HungRead: Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (isEntered: false, isReleased: false))

    var isEntered: Bool { state.withLock { $0.isEntered } }

    func block() -> Data? {
        state.withLock { $0.isEntered = true }

        while !state.withLock({ $0.isReleased }) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        return nil
    }

    func release() {
        state.withLock { $0.isReleased = true }
    }
}

@Suite(.serialized, .timeLimit(.minutes(1)), .tags(.audioUnit))
struct AudioUnitChainSnapshotHostTests {
    /// Slot 0 holds an AUDelay, counted as out of process; the chain's host check always passes.
    private func makeChain() async throws -> AudioUnitChain {
        let chain = AudioUnitChain(delegate: EngineChainDelegate())
        await chain.setHostCheck(isCheckedUnit: { _ in true }, hostCheck: { _ in })

        try await chain.updateIO(input: AVAudioPlayerNode(), output: AVAudioMixerNode())
        try await chain.insertAudioUnit(componentDescription: AudioUnitTestContent.auDelayDesc, at: 0)
        return chain
    }

    @Test func aBoundedReadKeepsTheUnitsState() async throws {
        let chain = try await makeChain()

        let snapshot = try await chain.snapshot()

        #expect(snapshot.inserts.count == 1)
        #expect(snapshot.inserts.first?.fullStatePlistData != nil)
        try await chain.dispose()
    }

    @Test func aHungReadFailsTheSnapshot() async throws {
        let chain = try await makeChain()
        let read = HungRead()
        defer { read.release() }

        await chain.setFullStateRead(timeout: .milliseconds(100)) { _ in read.block() }

        let clock = ContinuousClock()
        let start = clock.now

        await #expect(throws: AudioUnitHostNotResponding.self) {
            try await chain.snapshot()
        }
        #expect(clock.now - start < .seconds(10))

        read.release()
        await chain.setFullStateRead(timeout: .seconds(5)) { AudioUnitChain.fullStatePlistData(of: $0) }
        try await chain.dispose()
    }

    @Test func aHungReadLeavesTheChainFree() async throws {
        let chain = try await makeChain()
        let read = HungRead()
        defer { read.release() }

        await chain.setFullStateRead(timeout: .seconds(30)) { _ in read.block() }

        let snapshotTask = Task { try await chain.snapshot() }

        while !read.isEntered {
            try await Task.sleep(for: .milliseconds(10))
        }

        try await chain.bypassEffect(at: 0, isBypassed: true)
        #expect(try await chain.data.isBypassed(at: 0))

        read.release()
        let snapshot = try await snapshotTask.value

        // The snapshot keeps the slots linked when it began.
        #expect(snapshot.inserts.first?.isBypassed == false)
        try await chain.dispose()
    }
}
