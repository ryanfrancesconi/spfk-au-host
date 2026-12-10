// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import os
import SPFKAUHostTesting
import Testing

@testable import SPFKAUHost

/// The chain and the cache call into audio units synchronously on their actors' pool threads, unadmitted.
/// For an out-of-process unit each call crosses into the hosting process; if it waited on Dispatch work
/// that needs a thread of its own, more such calls at once than there are cooperative threads would never
/// finish. Each case starts that many and requires every one to finish. The overlap reached is printed, not
/// asserted, since a loaded machine need not run every call at once.
@Suite(.tags(.audioUnit, .exclusive), .serialized)
struct AudioUnitSynchronousCallConcurrencyTests {
    private static var callCount: Int { ProcessInfo.processInfo.activeProcessorCount + 2 }

    /// One out-of-process AUDelay per concurrent call.
    private func outOfProcessUnits() async throws -> [AVAudioUnit] {
        var units: [AVAudioUnit] = []

        for _ in 0 ..< Self.callCount {
            let unit = try await AVAudioUnit.instantiate(with: AudioUnitTestContent.auDelayDesc, options: .loadOutOfProcess)
            #if os(macOS)
                #expect(unit.auAudioUnit.isLoadedInProcess == false)
            #endif
            units.append(unit)
        }

        return units
    }

    /// Runs `body` with each unit from its own task-group child, `repeats` times each, and returns how many
    /// finished and the most that were inside `body` together.
    private func callConcurrently(
        _ what: String,
        units: [AVAudioUnit],
        repeats: Int = 20,
        body: @escaping @Sendable (AVAudioUnit) throws -> Void
    ) async throws -> (finished: Int, peak: Int) {
        let watchdog = CallWatchdog(seconds: 60, message: "\(units.count) concurrent \(what) calls never finished")
        defer { watchdog.cancel() }

        let inFlight = OSAllocatedUnfairLock(initialState: (current: 0, peak: 0))

        let finished = try await withThrowingTaskGroup(of: Bool.self) { group in
            for unit in units {
                group.addTask {
                    for _ in 0 ..< repeats {
                        inFlight.withLock {
                            $0.current += 1
                            $0.peak = max($0.peak, $0.current)
                        }
                        defer { inFlight.withLock { $0.current -= 1 } }

                        try body(unit)
                    }

                    return true
                }
            }

            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }

        let peak = inFlight.withLock { $0.peak }
        print("\(what): \(finished) of \(units.count) finished, peak \(peak) at once on \(ProcessInfo.processInfo.activeProcessorCount) cores")
        return (finished, peak)
    }

    private func expectAllFinished(_ result: (finished: Int, peak: Int)) {
        #expect(result.finished == Self.callCount)
    }

    /// The preset load, and the chain's restore of a saved insert. Each restores the state it read.
    @Test func moreFullStateRestoresThanCoresAllFinish() async throws {
        let units = try await outOfProcessUnits()

        try await expectAllFinished(callConcurrently("fullState setter", units: units) { unit in
            let state = unit.auAudioUnit.fullState
            unit.auAudioUnit.fullState = state
        })
    }

    /// The chain snapshot's read of each slot.
    @Test func moreFullStateReadsThanCoresAllFinish() async throws {
        let units = try await outOfProcessUnits()

        try await expectAllFinished(callConcurrently("fullState getter", units: units) { unit in
            _ = unit.auAudioUnit.fullState
        })
    }

    /// The chain's connect, and its swap and reset.
    @Test func moreRenderResourceCyclesThanCoresAllFinish() async throws {
        let units = try await outOfProcessUnits()

        try await expectAllFinished(callConcurrently("allocateRenderResources", units: units) { unit in
            try unit.auAudioUnit.allocateRenderResources()
            unit.auAudioUnit.reset()
            unit.reset()
            unit.auAudioUnit.deallocateRenderResources()
        })
    }

    /// The cache's component listing.
    @Test func moreComponentListingsThanCoresAllFinish() async throws {
        let units = try await outOfProcessUnits()

        try await expectAllFinished(callConcurrently("components(matching:)", units: units, repeats: 3) { _ in
            _ = AudioUnitCacheManager.compatibleComponents
        })
    }
}

/// Stops the process when not cancelled in time. A plain `Thread`, because a deadlocked cooperative pool
/// cannot run the task a Swift Testing time limit would need.
private final class CallWatchdog: Sendable {
    private let isCancelled = OSAllocatedUnfairLock(initialState: false)

    init(seconds: TimeInterval, message: String) {
        let isCancelled = isCancelled

        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: seconds)
            guard !isCancelled.withLock({ $0 }) else { return }
            fatalError("Deadlock: \(message)")
        }
    }

    func cancel() {
        isCancelled.withLock { $0 = true }
    }
}
