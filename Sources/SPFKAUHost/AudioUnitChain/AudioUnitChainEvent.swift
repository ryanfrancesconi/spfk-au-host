// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import Foundation

/// The events this actor will generate
public enum AudioUnitChainEvent: Sendable {
    case connectionError(error: Error)

    case willBypass(index: Int, isBypassed: Bool)
    case didBypass(index: Int, isBypassed: Bool)

    case willRemove(index: Int)
    case didRemove(index: Int)

    case willInsert(index: Int)
    case didInsert(index: Int)

    case effectMoved(from: Int, to: Int)

    /// A saved Audio Unit could not be loaded into its slot. The slot keeps it as an
    /// ``AudioUnitFailedInsert``. `name` is the unit's, when the state recorded one, and `isRepeat`
    /// is true when it had already failed in the chain the state was captured from.
    case restoreFailed(index: Int, name: String?, error: Error, isRepeat: Bool)

    /// An empty slot was appended. `count` is the new total insert count.
    case didAppendInsert(count: Int)
    /// The last empty slot was removed. `count` is the new total insert count.
    case didRemoveInsert(count: Int)
}
