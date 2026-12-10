// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import AVFoundation
import SPFKBase

extension AudioUnitChain {
    /// Returns whether an audio component matching the given description is available on the system.
    public static func isAvailable(componentDescription: AudioComponentDescription) -> Bool {
        AVAudioUnitComponent.component(matching: componentDescription) != nil
    }

    /// Creates the effect out of process, or in process if the unit refuses out of process.
    ///
    /// A hosting process that hung or dropped its connection throws instead: loading that plugin
    /// into the caller's own process is what out-of-process hosting exists to prevent.
    public static func createEffect(
        componentDescription: AudioComponentDescription
    ) async throws -> AVAudioUnit? {
        //
        guard isAvailable(componentDescription: componentDescription) else {
            return nil
        }

        return try await createEffect { options in
            try await createEffect(componentDescription: componentDescription, options: options)
        }
    }

    /// Out of process first, then in process through the same `instantiate`, unless the
    /// out-of-process attempt failed with a hosting failure (`isHostingFailure`).
    static func createEffect(
        instantiate: (AudioComponentInstantiationOptions) async throws -> AVAudioUnit?
    ) async throws -> AVAudioUnit? {
        do {
            if let value = try await instantiate(.loadOutOfProcess) {
                return value
            }
        } catch let error where error.isHostingFailure {
            throw error
        } catch {
            Log.debug("Out-of-process instantiation failed, trying in process:", error)
        }

        #if os(macOS)
            let options: AudioComponentInstantiationOptions = .loadInProcess

        #else
            let options: AudioComponentInstantiationOptions = []
        #endif

        return try await instantiate(options)
    }

    /// How long an instantiation may take before it is treated as lost.
    ///
    /// `AVAudioUnit.instantiate` never calls back when the AU's hosting process dies mid-call, so
    /// without a limit the caller waits forever.
    static let instantiationTimeout: Duration = .seconds(15)

    /// Creates an effect audio unit with the specified instantiation options.
    ///
    /// Throws ``AudioUnitHostingError/instantiationTimedOut`` after ``instantiationTimeout``.
    public static func createEffect(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions
    ) async throws -> AVAudioUnit? {
        try await firstToFinish {
            try await AVAudioUnit.instantiate(with: componentDescription, options: options)
        } or: {
            try await Task.sleep(for: instantiationTimeout)
            throw AudioUnitHostingError.instantiationTimedOut
        }
    }

    /// Creates a MIDI instrument audio unit from the given component description.
    public static func createInstrument(
        componentDescription: AudioComponentDescription
    ) async throws -> AVAudioUnitMIDIInstrument? {
        try await createEffect(componentDescription: componentDescription) as? AVAudioUnitMIDIInstrument
    }

    /// Creates a MIDI instrument audio unit with the specified instantiation options.
    public static func createInstrument(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions
    ) async throws -> AVAudioUnitMIDIInstrument? {
        try await createEffect(componentDescription: componentDescription, options: options) as? AVAudioUnitMIDIInstrument
    }
}
