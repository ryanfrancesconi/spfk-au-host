// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import SPFKBase
import SPFKUtils

/// Manages loading and locating audio unit presets, including user presets on disk.
public enum AudioUnitPresets {
    /// Applies the given full state dictionary to the audio unit and notifies listeners of the change.
    /// The `fullState` setter is a synchronous call into the unit, so it runs off the caller's actor.
    @concurrent public static func loadPreset(for avAudioUnit: AVAudioUnit, fullState: [String: Any]) async {
        avAudioUnit.auAudioUnit.fullState = fullState

        let status = AudioUnitStateNotifier.notifyListeners(of: avAudioUnit.audioUnit)

        guard noErr == status else {
            Log.error("notifyAudioUnitListener returned error:", status.fourCC)
            return
        }
    }
}
