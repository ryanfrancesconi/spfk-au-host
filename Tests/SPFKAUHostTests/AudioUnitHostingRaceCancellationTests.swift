// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import Foundation
import os
import Testing

@testable import SPFKAUHost

@Suite(.timeLimit(.minutes(1)))
struct AudioUnitHostingRaceCancellationTests {
    private struct Abandoned: Error {}

    /// A caller cancelled while racing a call that never returns gets control back without
    /// waiting out the race's limit.
    @Test func cancellingTheCallerEndsTheRace() async throws {
        let parked = OSAllocatedUnfairLock<CheckedContinuation<Int, Never>?>(initialState: nil)
        defer { parked.withLock { $0.take() }?.resume(returning: -1) }

        let limit: Duration = .seconds(5)
        let caller = Task {
            try await firstToFinish {
                await withCheckedContinuation { continuation in
                    parked.withLock { $0 = continuation }
                }
            } or: {
                try await Task.sleep(for: limit)
                throw Abandoned()
            }
        }

        try await Task.sleep(for: .milliseconds(100))

        let clock = ContinuousClock()
        let cancelledAt = clock.now
        caller.cancel()
        _ = await caller.result
        let elapsed = clock.now - cancelledAt

        #expect(elapsed < .seconds(1), "the cancelled caller waited \(elapsed) for the race's limit")
    }
}
