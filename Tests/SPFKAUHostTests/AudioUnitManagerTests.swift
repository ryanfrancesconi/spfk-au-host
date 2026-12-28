// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKBase
import SPFKBaseTesting
import SPFKTesting
import Testing

@testable import SPFKAUHost

/// Load and unload against a cache file written for the test. A full validation would
/// re-validate `AUHighShelfFilter`, so a cached "Failed" surviving a load shows that none ran.
@Suite(.tags(.file)) @MainActor
final class AudioUnitManagerTests: BinTestCase {
    private lazy var manager = AudioUnitManager(cachesDirectory: bin)

    private var cacheURL: URL { bin.appendingPathComponent("AudioUnitCache.json") }

    private static let delayUID = "6175667864656c796170706c"
    private static let highShelfUID = "61756678687368666170706c"
    /// Fader as released builds registered it: `aumf`/`fder`/`SpFk`.
    private static let faderUID = "61756d66666465725370466b"

    private static var systemUIDs: [String] {
        AudioUnitCacheManager.compatibleComponents.map(\.audioComponentDescription.uid)
    }

    private static let delayEntry = """
    {
        "name": "AUDelay", "manufacturerName": "Apple", "typeName": "Effect", "version": "1.6.0",
        "componentType": 1635083896, "componentSubType": 1684368505, "componentManufacturer": 1634758764,
        "componentFlags": 2, "componentFlagsMask": 0, "validation": "Passed", "isEnabled": true
    }
    """

    private static let failedHighShelfEntry = """
    {
        "name": "AUHighShelfFilter", "manufacturerName": "Apple", "typeName": "Effect", "version": "1.6.0",
        "componentType": 1635083896, "componentSubType": 1752393830, "componentManufacturer": 1634758764,
        "componentFlags": 2, "componentFlagsMask": 0, "validation": "Failed", "isEnabled": true
    }
    """

    private static let faderEntry = """
    {
        "name": "Fader", "manufacturerName": "Spongefork", "typeName": "Music Effect", "version": "0.0.1",
        "componentType": 1635085670, "componentSubType": 1717855602, "componentManufacturer": 1399866987,
        "componentFlags": 2, "componentFlagsMask": 0, "validation": "Passed", "isEnabled": true
    }
    """

    private func writeCache(uids: [String] = systemUIDs, entries: [String] = [delayEntry]) throws {
        let json = """
        {
            "cachedComponentUIDs": [\(uids.sorted().map { "\"\($0)\"" }.joined(separator: ", "))],
            "audioUnits": [\(entries.joined(separator: ", "))]
        }
        """

        try json.write(to: cacheURL, atomically: true, encoding: .utf8)
    }

    private func result(named name: String) async -> ComponentValidationResult? {
        await manager.cacheManager.componentCollection?.validationResults.first { $0.name == name }
    }

    @Test func unloadReleasesTheComponentsAndAllowsLoadingAgain() async throws {
        try writeCache()
        await manager.setup()

        try await manager.load()
        #expect(manager.availableAudioUnitComponents?.isEmpty == false)

        await manager.unload()
        #expect(manager.availableAudioUnitComponents == nil)
        #expect(manager.audioUnitManufacturerCollection.isEmpty)
        #expect(await manager.cacheManager.componentCollection == nil)

        try await manager.load()
        #expect(manager.availableAudioUnitComponents?.isEmpty == false)

        await manager.unload()
    }

    /// The app fills its insert menus from the manager when it hears that the cache loaded.
    @Test func theDelegateHearsOfALoadOnceTheComponentsAreAvailable() async throws {
        try writeCache()
        let delegate = CollectionReadingDelegate(manager: manager)
        manager.delegate = delegate
        await manager.setup()

        try await manager.load()

        #expect(delegate.manufacturerCountAtLoad == 1)

        await manager.unload()
    }

    /// A cache from a released build lists the Fader, which no longer registers. Launch drops it
    /// without validating anything.
    @Test func upgradingFromACacheThatListsTheFaderDoesNotRescan() async throws {
        try writeCache(uids: Self.systemUIDs + [Self.faderUID], entries: [Self.failedHighShelfEntry, Self.faderEntry])
        await manager.setup()

        try await manager.load()

        #expect(await result(named: "AUHighShelfFilter")?.validation.result == .failed)
        #expect(await result(named: "Fader") == nil)

        let written = try String(contentsOf: cacheURL, encoding: .utf8)
        #expect(!written.contains(Self.faderUID))

        await manager.unload()
    }

    /// A component installed since the cache was written is validated on its own.
    @Test func aComponentAddedSinceTheCacheIsValidatedAlone() async throws {
        let uids = Self.systemUIDs.filter { $0 != Self.delayUID }
        try #require(uids.count == Self.systemUIDs.count - 1)
        try writeCache(uids: uids, entries: [Self.failedHighShelfEntry])
        await manager.setup()

        try await manager.load()

        #expect(await result(named: "AUHighShelfFilter")?.validation.result == .failed)
        #expect(await result(named: "AUDelay")?.validation.result == .passed)

        await manager.unload()
    }
}

/// Reads the manager's collection inside the load event, as a menu does.
@MainActor
private final class CollectionReadingDelegate: AudioUnitManagerDelegate {
    private let manager: AudioUnitManager
    private(set) var manufacturerCountAtLoad: Int?

    init(manager: AudioUnitManager) {
        self.manager = manager
    }

    func handleAudioUnitCacheManager(event: AudioUnitCacheEvent) async {
        guard case .cacheLoaded = event else { return }
        manufacturerCountAtLoad = manager.audioUnitManufacturerCollection.count
    }
}
