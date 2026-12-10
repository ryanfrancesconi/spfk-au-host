// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import os
import Testing

@testable import SPFKAUHost

/// A synchronous call that blocks its thread until released, standing in for an AU call whose
/// hosting process stopped answering. Released at the end of each test so the thread ends.
private final class HungCall: Sendable {
    private let isReleased = OSAllocatedUnfairLock(initialState: false)

    func block() {
        while !isReleased.withLock({ $0 }) {
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func release() {
        isReleased.withLock { $0 = true }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AudioUnitBoundedHostCallTests {
    private let unit = AVAudioUnitDelay()

    @Test func aCallThatReturnsGivesItsValue() async throws {
        let value = try await boundedHostCall(into: unit, timeout: .seconds(30)) { 7 }

        #expect(value == 7)
    }

    @Test func aHungCallIsAbandonedAtTheTimeout() async throws {
        let call = HungCall()
        defer { call.release() }

        let clock = ContinuousClock()
        let start = clock.now

        await #expect(throws: AudioUnitHostingError.hostCallTimedOut) {
            try await boundedHostCall(into: unit, timeout: .milliseconds(100)) { call.block() }
        }

        #expect(clock.now - start < .seconds(10))
    }

    @Test func anInvalidatedUnitEndsTheCall() async throws {
        let call = HungCall()
        defer { call.release() }

        let unit = unit
        let isFinished = OSAllocatedUnfairLock(initialState: false)
        let caller = Task {
            defer { isFinished.withLock { $0 = true } }
            try await boundedHostCall(into: unit, timeout: .seconds(30)) { call.block() }
        }

        // Posted until the call ends, since the wait may not be observing yet.
        while !isFinished.withLock({ $0 }) {
            NotificationCenter.default.post(name: .componentInstanceInvalidation, object: unit.auAudioUnit)
            try await Task.sleep(for: .milliseconds(50))
        }

        await #expect(throws: AudioUnitHostingError.hostInvalidated) { try await caller.value }
    }

    @Test func cancellingTheCallerEndsAHungCall() async throws {
        let call = HungCall()
        defer { call.release() }

        let unit = unit
        let caller = Task {
            try await boundedHostCall(into: unit, timeout: .seconds(30)) { call.block() }
        }

        try await Task.sleep(for: .milliseconds(100))

        let clock = ContinuousClock()
        let cancelledAt = clock.now
        caller.cancel()

        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(clock.now - cancelledAt < .seconds(10))
    }
}
