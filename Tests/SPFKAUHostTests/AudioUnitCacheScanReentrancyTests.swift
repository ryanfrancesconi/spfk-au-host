// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

@preconcurrency import AVFoundation
import Foundation
import SPFKAudioBase
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAUHost

/// What reaches a scan from outside it while it is suspended in validation: the caller's
/// cancellation, a user's edit, and `dispose()`.
extension AudioUnitCacheLifecycleTests {
    private static func passed(_ component: AVAudioUnitComponent) -> ComponentValidationResult {
        ComponentValidationResult(
            audioComponentDescription: component.audioComponentDescription,
            component: component,
            validation: AudioUnitValidator.ValidationResult(result: .passed)
        )
    }

    @Test func cancellingTheCallerCancelsItsScan() async throws {
        try await setUp()
        defer { await tearDown() }

        let started = Locked(0)
        let sawCancellation = Locked(false)

        await manager.update(componentValidator: { component, _ in
            started.withLock { $0 += 1 }
            let deadline = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < deadline {
                if Task.isCancelled {
                    sawCancellation.withLock { $0 = true }
                    break
                }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return Self.passed(component)
        })

        let manager = manager
        let caller = Task { try await manager.createCache() }
        #expect(await poll { started.value > 0 })

        caller.cancel()

        #expect(await poll(timeout: .milliseconds(800)) { sawCancellation.value }, "the scan ran on after its caller was cancelled")
        _ = await caller.result
    }

    @Test func disablingAComponentDuringAFullScanSurvivesIt() async throws {
        try await setUp()
        defer { await tearDown() }

        try await manager.createCache()

        let gate = Gate()
        await useGatedValidator(gate)

        let manager = manager
        let scan = Task { try await manager.createCache() }
        #expect(await poll { gate.waiting > 0 })

        let target = components[0].audioComponentDescription
        await manager.update(audioComponentDescription: target, isEnabled: false)

        gate.open()
        try await scan.value

        let entry = await manager.componentCollection?.validationResults.first { $0.audioComponentDescription.uid == target.uid }
        #expect(entry?.isEnabled == false, "a change made during the scan was replaced by the scan's snapshot")
    }

    @Test func disablingAComponentDuringAnUpdateSurvivesIt() async throws {
        try await setUp()
        defer { await tearDown() }

        try await manager.createCache()

        let gate = Gate()
        await useGatedValidator(gate)

        let extra = components[Self.initialCount]
        registry.withLock { $0.append(extra) }
        await manager.invalidateCachedComponents()

        let manager = manager
        let update = Task { try await manager.refreshCache() }
        #expect(await poll { gate.waiting > 0 })

        let target = components[0].audioComponentDescription
        await manager.update(audioComponentDescription: target, isEnabled: false)

        gate.open()
        try await update.value

        let entry = await manager.componentCollection?.validationResults.first { $0.audioComponentDescription.uid == target.uid }
        #expect(entry?.isEnabled == false, "a change made during the update was replaced by the update's copy")
    }

    @Test func noScanStartsAfterDispose() async throws {
        try await setUp()
        defer { await tearDown() }

        let gate = Gate()
        await useGatedValidator(gate)

        let manager = manager
        let first = Task { try await manager.createCache() }
        #expect(await poll { gate.waiting > 0 })

        let second = Task { try await manager.createCache() }
        try await Task.sleep(for: .milliseconds(200))

        let disposal = Task { await manager.dispose() }
        try await Task.sleep(for: .milliseconds(100))

        gate.open()
        await disposal.value
        _ = await first.result
        _ = await second.result

        #expect(recorder.cachingStartedCount == 1, "a scan waiting behind the disposed one started after dispose()")
        #expect(await manager.componentCollection == nil, "dispose() released the collection and a later scan rebuilt it")
    }

    @Test func validationReportArrivesAfterTheScanEnds() async throws {
        try await setUp()
        defer { await tearDown() }

        await manager.update(componentValidator: { component, _ in
            ComponentValidationResult(
                audioComponentDescription: component.audioComponentDescription,
                component: component,
                validation: AudioUnitValidator.ValidationResult(result: .failed)
            )
        })

        let manager = manager
        let scanningAtReport = Locked<Bool?>(nil)

        recorder.onEvent = { event in
            guard case .validationComplete = event else { return }
            let isScanning = await manager.isScanning
            scanningAtReport.withLock { $0 = isScanning }
        }

        try await manager.createCache()

        #expect(scanningAtReport.value == false, "the scan stayed open while the delegate handled its report")
    }
}
