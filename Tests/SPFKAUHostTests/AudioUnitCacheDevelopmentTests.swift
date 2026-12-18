// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AEXML
import AVFoundation
import Foundation
import SPFKBase
import SPFKBaseTesting
import SPFKTesting
import SPFKUtils
import Testing

@testable import SPFKAUHost

@Suite(.serialized, .tags(.development, .slow, .realtime))
final class AudioUnitCacheDevelopmentTests: BinTestCase {
    lazy var manager = AudioUnitCacheManager(cachesDirectory: bin)

    /// Held here because the manager keeps its delegate weakly.
    private let delegate = LoggingCacheDelegate()

    @Test
    func createCache() async throws {
        deleteBinOnExit = true

        await manager.update(delegate: delegate)
        await manager.update(cacheURL: nil) // updates to default

        try await manager.createCache()
    }
}

private final class LoggingCacheDelegate: AudioUnitCacheManagerDelegate {
    func handleAudioUnitCacheManager(event: AudioUnitCacheEvent) async {
        Log.default(event)
    }
}
