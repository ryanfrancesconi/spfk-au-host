// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import Foundation
import os
import SPFKBase
import Testing

@testable import SPFKAUHost

/// The registration callback runs on whichever thread posts, while `stop()` runs on the owner's.
@Suite(.serialized, .tags(.notification))
struct AudioUnitCacheObservationRaceTests {
    /// Registration notifications posted from many threads at once, with `stop()` landing among them.
    @Test(arguments: 0 ..< 20) func concurrentRegistrationNotificationsAndStop(round: Int) async throws {
        let observation = AudioUnitCacheObservation()
        let deliveries = OSAllocatedUnfairLock(initialState: 0)

        observation.eventHandler = { _ in deliveries.withLock { $0 += 1 } }
        observation.start()

        let posted = OSAllocatedUnfairLock(initialState: 0)
        let finishedThreads = OSAllocatedUnfairLock(initialState: 0)

        // Threads of their own, so the posters neither take nor wait for cooperative pool threads.
        for _ in 0 ..< 16 {
            Thread {
                for _ in 0 ..< 200 {
                    NotificationCenter.default.post(name: .componentRegistrationsChanged, object: nil)
                    posted.withLock { $0 += 1 }
                }
                finishedThreads.withLock { $0 += 1 }
            }.start()
        }

        while posted.withLock({ $0 }) < 800 {
            try await Task.sleep(for: .microseconds(100))
        }

        observation.stop()

        while finishedThreads.withLock({ $0 }) < 16 {
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(observation.isObserving == false)
    }
}
