// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import SPFKBase
import SwiftExtensions

/// Manages caching and validation of Audio Unit components on the system.
public actor AudioUnitCacheManager {
    /// The delegate that receives cache manager events.
    public weak var delegate: AudioUnitCacheManagerDelegate?
    /// Updates the delegate reference.
    public func update(delegate: AudioUnitCacheManagerDelegate?) {
        self.delegate = delegate
    }

    /// Where it writes its cache file. Can be set to an alternate directory for testing. `nil` by default.
    public var cachesDirectory: URL?

    /// Updates the directory used for writing the cache file.
    public func update(cachesDirectory: URL) async {
        var creationError: Error?

        if !cachesDirectory.exists {
            do {
                try cachesDirectory.createDirectory()
            } catch {
                Log.fault(error)
                creationError = error
            }
        }

        self.cachesDirectory = cachesDirectory

        // The cache file lives inside this directory, so a derived URL has to follow it.
        // Otherwise the two updates are order-dependent, and setting the directory after
        // update(cacheURL:) leaves cacheURL nil for good.
        if !hasExplicitCacheURL {
            cacheURL = Self.defaultCacheURL(in: cachesDirectory)
        }

        if let creationError {
            await send(event: .error(creationError))
        }
    }

    var cacheURL: URL?

    /// Whether a caller supplied its own cache URL, which `update(cachesDirectory:)` leaves alone.
    private var hasExplicitCacheURL = false

    /// Updates the URL used for the cache file, falling back to the default location if nil.
    public func update(cacheURL: URL?) {
        hasExplicitCacheURL = cacheURL != nil
        self.cacheURL = cacheURL ?? Self.defaultCacheURL(in: cachesDirectory)
    }

    private static func defaultCacheURL(in cachesDirectory: URL?) -> URL? {
        guard let folder = cachesDirectory else {
            // No cache location means caching is disabled, which is a supported setup - the
            // tests run this way. createCache() reports it where it actually matters.
            Log.debug("cachesDirectory is nil")
            return nil
        }

        let filename = "AudioUnitCache.json"

        // the caches folder might not yet exist
        if !folder.exists {
            do {
                try FileManager.default.createDirectory(
                    at: folder,
                    withIntermediateDirectories: true,
                    attributes: nil
                )
            } catch {
                Log.error("Unable to create folder at \(folder.path)")
                return nil
            }
        }

        return folder.appendingPathComponent(filename)
    }

    var cachedComponentUIDs: Set<String>?

    /// All results including effects that are incompatible
    public private(set) var componentCollection: ComponentCollection?
    func update(componentCollection: ComponentCollection?) {
        self.componentCollection = componentCollection
    }

    func updateEnabled(from value: ComponentCollection) {
        componentCollection?.updateEnabled(from: value)
    }

    /// Updates a specific validation result within the component collection.
    public func update(componentCollectionResult result: ComponentValidationResult) {
        componentCollection?.update(result: result)
    }

    /// Updates the enabled state for a component matching the given audio component description.
    public func update(audioComponentDescription: AudioComponentDescription, isEnabled: Bool) {
        componentCollection?.update(audioComponentDescription: audioComponentDescription, isEnabled: isEnabled)
    }

    /// The scan in flight: a whole `createCache()` or `updateCache()`, returning the components that failed.
    var scanTask: Task<[ComponentValidationResult], Error>?

    /// Advanced by `dispose()`, so a scan or event that began before it does not run on after it.
    private var generation = 0

    // MARK: - Observation

    var isScanning: Bool { scanTask != nil }

    /// Set when a registration change arrives mid-scan, which then runs `updateCache()` once it ends.
    var registrationChangedDuringScan = false

    /// Cached result of the compatible components query. Invalidated on componentRegistrationsChanged.
    private var _cachedCompatibleComponents: [AVAudioUnitComponent]?

    /// The system's compatible components. Replaceable so tests need not validate every installed plugin.
    var componentProvider: @Sendable () -> [AVAudioUnitComponent] = { AudioUnitCacheManager.compatibleComponents }

    func update(componentProvider: @escaping @Sendable () -> [AVAudioUnitComponent]) {
        self.componentProvider = componentProvider
        invalidateCachedComponents()
    }

    /// Validates one component during a scan; the flag is the scan's `forceExternal`.
    var componentValidator: @Sendable (AVAudioUnitComponent, Bool) async -> ComponentValidationResult = {
        await AudioUnitCacheManager.validate(component: $0, forceExternal: $1)
    }

    func update(componentValidator: @escaping @Sendable (AVAudioUnitComponent, Bool) async -> ComponentValidationResult) {
        self.componentValidator = componentValidator
    }

    /// Returns the cached compatible components, querying the system if not yet cached.
    public func cachedCompatibleComponents() -> [AVAudioUnitComponent] {
        if let cached = _cachedCompatibleComponents {
            return cached
        }

        let components = componentProvider()
        _cachedCompatibleComponents = components

        Log.debug("_cachedCompatibleComponents = \(components.count) AUs")

        return components
    }

    /// Invalidates the cached compatible components, forcing a fresh query on next access.
    func invalidateCachedComponents() {
        _cachedCompatibleComponents = nil
    }

    /// A textual description of all compatible Audio Units and the cache file path.
    public var debugDescription: String {
        let names = cachedCompatibleComponents().map(\.name).sorted()

        var out = "\(names.count) total Audio Unit\(names.pluralString) found\n\n"
        out += names.joined(separator: ", ")
        out += "\n\n"

        if let path = cacheURL?.path {
            out += "Cached at: \(path)"
        }

        return out
    }

    var cacheObservation: AudioUnitCacheObservation = .init()

    /// Handles observation events one at a time; ended by `dispose()`.
    private var observationTask: Task<Void, Never>?

    /// Whether the cache observation is currently active.
    var isCacheObserving: Bool { cacheObservation.isObserving }

    /// Creates a new cache manager with an optional caches directory and delegate.
    public init(cachesDirectory: URL? = nil, delegate: AudioUnitCacheManagerDelegate? = nil) {
        self.cachesDirectory = cachesDirectory
        self.cacheURL = Self.defaultCacheURL(in: cachesDirectory)
        self.delegate = delegate
    }

    deinit {
        observationTask?.cancel()
    }

    /// Stops observation, cancels any scan in progress, waits for it to end and releases the
    /// component collection. A scan still waiting its turn does not start. `load()` may be called
    /// again afterwards.
    public func dispose() async {
        generation += 1

        cacheObservation.stop()
        cacheObservation.eventHandler = nil
        observationTask?.cancel()
        observationTask = nil
        registrationChangedDuringScan = false

        if let scanTask {
            scanTask.cancel()
            _ = await scanTask.result
            // runScan clears it too, but may resume after this returns.
            if self.scanTask == scanTask { self.scanTask = nil }
        }

        componentCollection = nil
        cachedComponentUIDs = nil
    }

    /// Runs `operation` as the only scan, once any scan already in flight has ended. Cancelling
    /// the caller cancels the scan; `dispose()` meanwhile ends it with a `CancellationError`.
    func runScan(
        _ operation: @escaping @Sendable () async throws -> [ComponentValidationResult]
    ) async throws -> [ComponentValidationResult] {
        let generation = generation

        while let existing = scanTask {
            _ = await existing.result
            if scanTask == existing { scanTask = nil }
        }

        guard generation == self.generation else { throw CancellationError() }
        try Task.checkCancellation()

        let task = Task(priority: .high) { try await operation() }
        scanTask = task

        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }

        if scanTask == task { scanTask = nil }

        guard generation == self.generation else { throw CancellationError() }
        return try result.get()
    }

    /// Cancels any in-progress component validation scan.
    public func cancelScan() {
        guard isScanning else {
            Log.error("isScanning is false")
            return
        }

        scanTask?.cancel()
    }

    /// load effects cache document
    public func load() async throws {
        // already loaded
        guard componentCollection == nil else {
            assertionFailure("already loaded")
            return
        }

        // request plugins
        // Use defer so observation always starts after loadCache() regardless of success or
        // failure. Starting it before loadCache() caused audio-engine init notifications
        // (componentRegistrationsChanged) to trigger a spurious full rescan on every launch.
        defer { startObservation() }

        let systemComponentsResponse = try await loadCache()

        let componentCollection = ComponentCollection(results: systemComponentsResponse.results)
        self.componentCollection = componentCollection

        Log.debug("*AU \(systemComponentsResponse.results.count) Effects are available now.")

        await send(event: .cacheLoaded(systemComponentsResponse))
    }

    private func startObservation() {
        let (events, continuation) = AsyncStream.makeStream(of: AudioUnitCacheObservation.Event.self)

        cacheObservation.eventHandler = { continuation.yield($0) }

        observationTask?.cancel()
        observationTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                await self.handle(observationEvent: event)
            }
        }

        cacheObservation.start()
    }

    private func handle(observationEvent event: AudioUnitCacheObservation.Event) async {
        switch event {
        case .componentRegistrationsChanged:
            await handleComponentRegistrationsChanged()
        case .componentInvalidated:
            invalidateCachedComponents()
        }
    }

    func handleComponentRegistrationsChanged() async {
        invalidateCachedComponents()

        guard !isScanning else {
            Log.debug("*AU component change detected during a scan, deferring until it ends")
            registrationChangedDuringScan = true
            return
        }

        do {
            try await updateCache()
        } catch is CancellationError {
            Log.debug("*AU scan cancelled")
        } catch {
            Log.error(error)
            await send(event: .error(error))
        }
    }

    func send(event: AudioUnitCacheEvent) async {
        guard let delegate else {
            assertionFailure("delegate is nil")
            return
        }

        await delegate.handleAudioUnitCacheManager(event: event)
    }
}

/// Delegate protocol for receiving Audio Unit cache manager events.
public protocol AudioUnitCacheManagerDelegate: AnyObject, Sendable {
    /// Called when the cache manager produces an event such as loading or validation progress.
    func handleAudioUnitCacheManager(event: AudioUnitCacheEvent) async
}
