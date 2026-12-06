// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import AVFoundation

extension AVAudioUnit {
    /// The value `parameter` declares as its default, from `kAudioUnitProperty_ParameterInfo`.
    ///
    /// `AUParameter` carries no default, so this asks the unit's v2 interface. Nil when the unit
    /// does not answer for the parameter's address or reports a default outside its range.
    public func defaultValue(of parameter: AUParameter) -> AUValue? {
        var info = AudioUnitParameterInfo()
        var size = UInt32(MemoryLayout<AudioUnitParameterInfo>.size)

        let status = AudioUnitGetProperty(
            audioUnit,
            kAudioUnitProperty_ParameterInfo,
            kAudioUnitScope_Global,
            AudioUnitParameterID(truncatingIfNeeded: parameter.address),
            &info,
            &size
        )

        guard status == noErr,
              info.defaultValue.isFinite,
              (parameter.minValue ... parameter.maxValue).contains(info.defaultValue)
        else { return nil }

        return info.defaultValue
    }
}
