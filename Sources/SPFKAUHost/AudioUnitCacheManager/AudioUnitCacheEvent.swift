// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation

/// Events emitted during audio unit cache discovery and validation.
public enum AudioUnitCacheEvent: Sendable {
    case cachingStarted

    /// Progress update: name of the AU just validated, how many completed so far, total count
    case validating(name: String, completed: Int, count: Int)

    /// The cache has be newly written
    case cacheUpdated

    /// Cache is loaded from disk
    case cacheLoaded(SystemComponentsResponse)

    /// An error occurred that the user should be notified about
    case error(any Error)

    /// Emitted once a scan has ended, if any components failed validation. A delegate may
    /// hold it (a modal report) without holding the scan open.
    case validationComplete(failed: [ComponentValidationResult])
}
