// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import AVFoundation
import Foundation
import SPFKAUHostTesting
import SPFKBase
import SPFKTesting
import Testing

@testable import SPFKAUHost

extension PassThroughAU {
    /// Registers the units below, and returns once they are listed as installed.
    static func registerAll() async throws {
        let units: [(PassThroughAU.Type, AudioComponentDescription, String)] = [
            (RateRefusingAU.self, RateRefusingAU.componentDescription, "Rate Refusing"),
            (AllocationRefusingAU.self, AllocationRefusingAU.componentDescription, "Allocation Refusing"),
            (StateRefusingAU.self, StateRefusingAU.componentDescription, "State Refusing")
        ]

        for (type, description, name) in units {
            AUAudioUnit.registerSubclass(type, as: description, name: "Test: \(name)", version: 1)
        }

        try await waitUntil("the test units are listed as installed") {
            units.allSatisfy { AudioUnitChain.isAvailable(componentDescription: $0.1) }
        }
    }
}

/// Refuses any rate but 48 kHz when it is connected.
final class RateRefusingAU: PassThroughAU {
    static let componentDescription = PassThroughAU.description(subType: "rrat")

    override func shouldChange(to format: AVAudioFormat, for bus: AUAudioUnitBus) -> Bool {
        format.sampleRate == 48000
    }
}

/// Takes any rate when it is connected, and refuses all but 48 kHz when it allocates.
final class AllocationRefusingAU: PassThroughAU {
    static let componentDescription = PassThroughAU.description(subType: "rall")

    override func allocateRenderResources() throws {
        guard outputBusses[0].format.sampleRate == 48000 else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_FormatNotSupported))
        }

        try super.allocateRenderResources()
    }
}

/// Reports its host gone whenever a state is set, as a unit whose hosting process dies then does.
final class StateRefusingAU: PassThroughAU {
    static let componentDescription = PassThroughAU.description(subType: "rsta")

    override var fullState: [String: Any]? {
        get { super.fullState }
        set {
            // Repeated, since the host starts listening while this runs.
            for _ in 0 ..< 50 {
                NotificationCenter.default.post(name: .componentInstanceInvalidation, object: self)
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }
}
