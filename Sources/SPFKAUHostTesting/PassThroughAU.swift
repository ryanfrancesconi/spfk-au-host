// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import AVFoundation
import SPFKAudioBase
import SPFKBase

/// A stereo effect that passes audio through. A test registers it, or a subclass that refuses
/// something, with `AUAudioUnit.registerSubclass`, and it is then hosted in process.
open class PassThroughAU: AUAudioUnit {
    private var _inputBusses: AUAudioUnitBusArray?
    private var _outputBusses: AUAudioUnitBusArray?

    override open var inputBusses: AUAudioUnitBusArray { _inputBusses ?? super.inputBusses }
    override open var outputBusses: AUAudioUnitBusArray { _outputBusses ?? super.outputBusses }
    override open var canProcessInPlace: Bool { true }
    override open var channelCapabilities: [NSNumber] { [2, 2] }

    override public init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
        try super.init(componentDescription: componentDescription, options: options)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2) else { return }
        _inputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [try AUAudioUnitBus(format: format)])
        _outputBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [try AUAudioUnitBus(format: format)])
        parameterTree = AUParameterTree.createTree(withChildren: [])
    }

    override open var internalRenderBlock: AUInternalRenderBlock {
        { actionFlags, timestamp, frameCount, _, outputData, _, pullInputBlock in
            pullInputBlock?(actionFlags, timestamp, frameCount, 0, outputData) ?? noErr
        }
    }

    public static func description(subType: String) -> AudioComponentDescription {
        AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: subType.fourCC ?? 0,
            componentManufacturer: "SPFK".fourCC ?? 0,
            componentFlags: AudioComponentFlags.sandboxSafe.rawValue,
            componentFlagsMask: 0
        )
    }
}
