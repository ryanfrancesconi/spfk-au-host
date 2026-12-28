// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import SPFKAudioBase

/// An Audio Unit that could not be loaded into its slot, with everything needed to load it again.
public struct AudioUnitFailedInsert: Sendable {
    /// Saved in place of a loaded unit's state. Its `index` follows the slot.
    public internal(set) var insert: AudioUnitInsert

    public let error: any Error

    public init(insert: AudioUnitInsert, error: any Error) {
        self.insert = insert
        self.error = error
    }
}
