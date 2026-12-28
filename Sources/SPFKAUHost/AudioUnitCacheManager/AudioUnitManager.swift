// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

@preconcurrency import AVFoundation
import SPFKBase
import SPFKUtils

/// Holds the Audio Units that passed validation, grouped by manufacturer, and keeps them current
/// from its cache manager's events.
///
/// Call ``setup()`` before ``load()``: it is what makes this the cache manager's delegate.
@MainActor
public final class AudioUnitManager {
    public let cacheManager: AudioUnitCacheManager

    /// Master collection of compatible Audio Unit Components --
    private var _availableComponents: [AVAudioUnitComponent]?
    private var _audioUnitManufactererCollection: [AudioUnitManufacturerCollection]?

    public weak var delegate: (any AudioUnitManagerDelegate)?

    public init(cachesDirectory: URL? = nil, delegate: AudioUnitManagerDelegate? = nil) {
        self.delegate = delegate

        cacheManager = AudioUnitCacheManager(cachesDirectory: cachesDirectory)
    }

    public func setup() async {
        await cacheManager.update(cacheURL: nil)
        await cacheManager.update(delegate: self)
    }

    public func load() async throws {
        do {
            try await cacheManager.load()
        } catch {
            // Cache file missing or unreadable - not fatal; refreshCache() below will rebuild it.
            Log.error(error)
        }

        // The collection is rebuilt from the .cacheLoaded / .cacheUpdated events these send.
        try await cacheManager.refreshCache()
    }

    /// Stops tracking system Audio Unit changes and releases the loaded components.
    /// `load()` may be called again afterwards.
    public func unload() async {
        await cacheManager.dispose()
        _availableComponents = nil
        _audioUnitManufactererCollection = nil
    }

    private func updateCollection() async {
        guard let collection = await cacheManager.componentCollection else {
            assertionFailure("collection is nil")
            return
        }

        // ComponentCollection is Sendable, so capturing it in the detached task is safe.
        // All filtering, sorting (passedEffects), channel-capability queries (isFormatCompatible),
        // and bundle inspection (createGroup / CFBundleCopyExecutableArchitecturesForURL) run
        // off the main actor. nonisolated(unsafe) on the components result suppresses the
        // AVAudioUnitComponent Sendable check, consistent with the rest of the AU host codebase.
        nonisolated(unsafe) var availableComponents: [AVAudioUnitComponent] = []
        let manufacturerCollection = await Task.detached(priority: .userInitiated) {
            let passedEffects = collection.passedEffects.filter(\.isEnabled)
            availableComponents = passedEffects.compactMap(\.component)
            return AudioUnitManufacturerCollection.createGroup(from: availableComponents)
        }.value

        _availableComponents = availableComponents
        _audioUnitManufactererCollection = manufacturerCollection

        Log.debug(
            "*AU updateAvailableEffects with \(_audioUnitManufactererCollection?.count ?? 0) manufacturers \(availableComponents.count) and total AU\(availableComponents.pluralString)"
        )
    }
}

extension AudioUnitManager: AudioUnitCacheManagerDelegate {
    public func handleAudioUnitCacheManager(event: AudioUnitCacheEvent) async {
        switch event {
        case .cachingStarted:
            break

        case .validating:
            break

        case .cacheUpdated, .cacheLoaded:
            await updateCollection()

        case .error:
            break

        case .validationComplete:
            break
        }

        // After the collection, so a delegate reading it on this event finds it current.
        await delegate?.handleAudioUnitCacheManager(event: event)
    }
}

extension AudioUnitManager: AudioUnitAvailability {
    public nonisolated var availableAudioUnitComponents: [AVAudioUnitComponent]? {
        MainActor.assumeIsolated { _availableComponents }
    }

    public nonisolated var audioUnitManufacturerCollection: [AudioUnitManufacturerCollection] {
        MainActor.assumeIsolated { _audioUnitManufactererCollection ?? [] }
    }
}

/// Receives the cache manager's events, once the manager has handled each itself.
public protocol AudioUnitManagerDelegate: AudioUnitCacheManagerDelegate {}
