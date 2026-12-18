// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKBaseTesting
import os
import SPFKAudioBase
import SPFKBase
import SPFKTesting
import SPFKUtils
import Testing

@testable import SPFKAUHost

@Suite(.tags(.file))
final class AudioUnitCacheTests: BinTestCase {
    lazy var manager = AudioUnitCacheManager(cachesDirectory: bin)

    /// Held here because the manager keeps its delegate weakly.
    private let delegate = IgnoringCacheDelegate()

    override init() async {
        await super.init()
    }

    func tearDown() async {
        await manager.dispose()
    }

    let cacheJSON = """
    {
        "cachedComponentUIDs": ["61756678687368666170706c", "6175667864656c796170706c"],
        "audioUnits": [
            {
                "name": "AUHighShelfFilter",
                "manufacturerName": "Apple",
                "typeName": "Effect",
                "version": "1.6.0",
                "componentType": 1635083896,
                "componentSubType": 1752393830,
                "componentManufacturer": 1634758764,
                "componentFlags": 2,
                "componentFlagsMask": 0,
                "validation": "Passed",
                "isEnabled": true
            },
            {
                "name": "AUDelay",
                "manufacturerName": "Apple",
                "typeName": "Effect",
                "version": "1.6.0",
                "componentType": 1635083896,
                "componentSubType": 1684368505,
                "componentManufacturer": 1634758764,
                "componentFlags": 2,
                "componentFlagsMask": 0,
                "validation": "Passed",
                "isEnabled": true
            }
        ]
    }
    """

    // MARK: - Parse

    @Test func parseCache() async throws {
        defer { await tearDown() }

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        try cacheJSON.write(to: cacheURL, atomically: true, encoding: .utf8)

        await manager.update(cacheURL: cacheURL)

        let response = try await manager.loadCache()

        #expect(response.results.map(\.name) == ["AUHighShelfFilter", "AUDelay"])
    }

    @Test func parseCacheRestoresUIDs() async throws {
        defer { await tearDown() }

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        try cacheJSON.write(to: cacheURL, atomically: true, encoding: .utf8)

        await manager.update(cacheURL: cacheURL)

        _ = try await manager.loadCache()

        let uids = await manager.cachedComponentUIDs
        #expect(uids == Set(["61756678687368666170706c", "6175667864656c796170706c"]))
    }

    @Test func parseCacheRestoresValidation() async throws {
        defer { await tearDown() }

        let json = """
        {
            "cachedComponentUIDs": [],
            "audioUnits": [
                {
                    "name": "FailedAU",
                    "manufacturerName": "Test",
                    "typeName": "Effect",
                    "version": "1.0",
                    "componentType": 0,
                    "componentSubType": 0,
                    "componentManufacturer": 0,
                    "componentFlags": 0,
                    "componentFlagsMask": 0,
                    "validation": "Failed",
                    "isEnabled": false
                }
            ]
        }
        """

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)

        let response = try await manager.loadCache()

        let result = try #require(response.results.first)
        #expect(result.validation.result == .failed)
        #expect(result.isEnabled == false)
        #expect(result.name == "FailedAU")
        #expect(result.manufacturerName == "Test")
    }

    @Test func parseCacheReadsNewFormat() async throws {
        defer { await tearDown() }

        let json = """
        {
            "cachedComponentUIDs": [],
            "audioUnits": [
                {
                    "name": "FailedAU",
                    "manufacturerName": "Test",
                    "typeName": "Effect",
                    "version": "1.0",
                    "componentType": 0,
                    "componentSubType": 0,
                    "componentManufacturer": 0,
                    "componentFlags": 0,
                    "componentFlagsMask": 0,
                    "validationResult": \(AudioComponentValidationResult.unauthorizedError_Init.rawValue),
                    "reason": "Initialize returned -50",
                    "isEnabled": true
                }
            ]
        }
        """

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)

        let result = try #require(try await manager.loadCache().results.first)
        #expect(result.validation.result == .unauthorizedError_Init)
        #expect(result.validation.reason == "Initialize returned -50")
    }

    @Test func writeCacheRoundTripsTheReason() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil)

        let desc = AudioComponentDescription(
            componentType: 1635083896,
            componentSubType: 1684368505,
            componentManufacturer: 0x1234_5678,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let result = ComponentValidationResult(
            audioComponentDescription: desc,
            validation: AudioUnitValidator.ValidationResult(result: .failed, reason: "Parameter did not retain set value"),
            name: "FailingAU",
            typeName: "Effect",
            manufacturerName: "Vendor",
            versionString: "1.0"
        )

        await manager.update(componentCollection: ComponentCollection(results: [result]))
        try await manager.writeCache(componentUIDs: [desc.uid])

        let loaded = try #require(try await manager.loadCache().results.first)
        #expect(loaded.validation.result == .failed)
        #expect(loaded.validation.reason == "Parameter did not retain set value")
    }

    // MARK: - Validation Is Needed

    @Test func validationIsNeededWhenUIDsMatch() async throws {
        defer { await tearDown() }

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")

        // Build UIDs from the actual system compatible components
        let systemUIDs = AudioUnitCacheManager.compatibleComponents
            .map(\.audioComponentDescription.uid)
            .sorted()

        let json = """
        {
            "cachedComponentUIDs": \(jsonArray(systemUIDs)),
            "audioUnits": []
        }
        """

        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)

        _ = try await manager.loadCache()

        let needed = await manager.validationIsNeeded
        #expect(needed == false)
    }

    @Test func validationIsNeededWhenUIDsDiffer() async throws {
        defer { await tearDown() }

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")

        let json = """
        {
            "cachedComponentUIDs": ["bogus_uid_1", "bogus_uid_2"],
            "audioUnits": []
        }
        """

        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)

        _ = try await manager.loadCache()

        let needed = await manager.validationIsNeeded
        #expect(needed == true)
    }

    @Test func validationIsNeededWhenUIDsNil() async throws {
        defer { await tearDown() }

        // cachedComponentUIDs is nil before loadCache is called
        let needed = await manager.validationIsNeeded
        #expect(needed == true)
    }

    // MARK: - Write + Round-Trip

    @Test func writeCacheRoundTrip() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil)

        let desc = AudioComponentDescription(
            componentType: 1635083896,
            componentSubType: 1684368505,
            componentManufacturer: 1634758764,
            componentFlags: 2,
            componentFlagsMask: 0
        )

        let validation = AudioUnitValidator.ValidationResult(result: .passed)
        let result = ComponentValidationResult(
            audioComponentDescription: desc,
            validation: validation,
            isEnabled: false,
            name: "TestAU",
            typeName: "Effect",
            manufacturerName: "TestMfg",
            versionString: "2.0"
        )

        let collection = ComponentCollection(results: [result])
        await manager.update(componentCollection: collection)

        try await manager.writeCache(componentUIDs: [desc.uid])

        // Read back
        let response = try await manager.loadCache()

        let loaded = try #require(response.results.first)
        #expect(loaded.name == "TestAU")
        #expect(loaded.manufacturerName == "TestMfg")
        #expect(loaded.typeName == "Effect")
        #expect(loaded.versionString == "2.0")
        #expect(loaded.isEnabled == false)
        #expect(loaded.validation.result == .passed)

        // Verify UIDs were persisted
        let uids = await manager.cachedComponentUIDs
        #expect(uids != nil)
        #expect(uids?.isEmpty == false)
    }

    @Test func writeCacheSerializesJSON() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil)

        let desc = AudioComponentDescription(
            componentType: 1635083896,
            componentSubType: 1684368505,
            componentManufacturer: 1634758764,
            componentFlags: 0,
            componentFlagsMask: 0
        )

        let validation = AudioUnitValidator.ValidationResult(result: .timedOut)
        let result = ComponentValidationResult(
            audioComponentDescription: desc,
            validation: validation,
            name: "TimeoutAU",
            typeName: "Effect",
            manufacturerName: "Vendor",
            versionString: "1.0"
        )

        await manager.update(componentCollection: ComponentCollection(results: [result]))

        try await manager.writeCache(componentUIDs: [desc.uid])

        let cacheURL = await manager.cacheURL
        let url = try #require(cacheURL)
        let data = try Data(contentsOf: url)
        let json = try #require(String(data: data, encoding: .utf8))

        #expect(json.contains("\"cachedComponentUIDs\""))
        #expect(json.contains("\"audioUnits\""))
        #expect(json.contains("TimeoutAU"))
        #expect(json.contains("\"validationResult\" : \(AudioComponentValidationResult.timedOut.rawValue)"))
        #expect(!json.contains("\"validation\""))
    }

    // MARK: - Remove Cache

    @Test func removeCache() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil)

        let cacheURL = await manager.cacheURL
        let url = try #require(cacheURL)

        // Write something
        try "test".write(to: url, atomically: true, encoding: .utf8)
        #expect(url.exists)

        await manager.removeCache()
        #expect(!url.exists)
    }

    // MARK: - Load Lifecycle

    @Test func loadSetsComponentCollectionAndStartsObservation() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        try cacheJSON.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)

        try await manager.load()

        let collection = await manager.componentCollection
        #expect(collection != nil)
        #expect(collection?.isEmpty == false)

        let isObserving = await manager.isCacheObserving
        #expect(isObserving == true)
    }

    @Test func disposeStopsObservationAndAllowsReload() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        try cacheJSON.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)

        try await manager.load()
        await manager.dispose()

        #expect(await manager.componentCollection == nil)
        #expect(await manager.isCacheObserving == false)

        try await manager.load()

        #expect(await manager.componentCollection?.isEmpty == false)
        #expect(await manager.isCacheObserving == true)
    }

    @Test(.tags(.slow)) func stopCancelsPendingRegistrationEvent() async throws {
        let observation = AudioUnitCacheObservation()
        let count = OSAllocatedUnfairLock(initialState: 0)

        observation.eventHandler = { _ in
            count.withLock { $0 += 1 }
        }

        observation.start()
        NotificationCenter.default.post(name: .componentRegistrationsChanged, object: nil)
        observation.stop()

        // The event is delivered after a 2 second delay.
        try await Task.sleep(seconds: 2.5)

        #expect(count.withLock { $0 } == 0)
    }

    // MARK: - Incremental Update

    @Test func updateCacheNoOpWhenUIDsUnchanged() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil)

        let systemUIDs = AudioUnitCacheManager.compatibleComponents
            .map(\.audioComponentDescription.uid)
            .sorted()

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        let json = """
        {
            "cachedComponentUIDs": \(jsonArray(systemUIDs)),
            "audioUnits": []
        }
        """
        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)
        _ = try await manager.loadCache()

        await manager.update(componentCollection: ComponentCollection(results: []))

        // updateCache should detect no net change and return early
        try await manager.updateCache()

        // Collection must be untouched (still empty)
        let collection = await manager.componentCollection
        #expect(collection?.isEmpty == true)

        // writeCache was skipped: the file should still contain the original content
        let fileContent = try String(contentsOf: cacheURL, encoding: .utf8)
        #expect(fileContent.contains("\"cachedComponentUIDs\""))
        #expect(!fileContent.contains("\"prettyPrinted\"")) // JSONEncoder output marker absent
    }

    @Test func updateCacheRemovesStaleEntry() async throws {
        defer { await tearDown() }

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil)

        // Fake UID built from known 32-bit constants whose hex encodes cleanly
        // componentType=0x61756678 ("aufx"), subType=0xDEADBEEF, mfr=0xCAFEBABE
        let fakeUID = "61756678deadbeefcafebabe"

        let systemUIDs = AudioUnitCacheManager.compatibleComponents
            .map(\.audioComponentDescription.uid)
            .sorted()
        let allUIDs = (systemUIDs + [fakeUID]).sorted()

        let cacheURL = bin.appendingPathComponent("AudioUnitCache.json")
        let json = """
        {
            "cachedComponentUIDs": \(jsonArray(allUIDs)),
            "audioUnits": []
        }
        """
        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
        await manager.update(cacheURL: cacheURL)
        _ = try await manager.loadCache()

        let fakeDesc = AudioComponentDescription(
            componentType: 0x61756678,
            componentSubType: 0xDEADBEEF,
            componentManufacturer: 0xCAFEBABE,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let fakeResult = ComponentValidationResult(
            audioComponentDescription: fakeDesc,
            validation: AudioUnitValidator.ValidationResult(result: .passed),
            name: "StaleAU",
            typeName: "Effect",
            manufacturerName: "Fake",
            versionString: "1.0"
        )
        await manager.update(componentCollection: ComponentCollection(results: [fakeResult]))

        try await manager.updateCache()

        let collection = await manager.componentCollection
        let stale = collection?.validationResults.first { $0.audioComponentDescription.uid == fakeUID }
        #expect(stale == nil)

        // cachedComponentUIDs must now match the real system (fake UID evicted)
        let uids = await manager.cachedComponentUIDs
        #expect(uids?.contains(fakeUID) == false)
    }

    // MARK: - Helpers

    private func jsonArray(_ values: [String]) -> String {
        let items = values.map { "\"\($0)\"" }.joined(separator: ", ")
        return "[\(items)]"
    }
}
