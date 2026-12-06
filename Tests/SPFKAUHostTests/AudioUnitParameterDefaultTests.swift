// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKAUHost
import Testing

@Suite
struct AudioUnitParameterDefaultTests {
    /// A fresh Apple unit starts at its defaults, so moving every parameter must leave the defaults
    /// where the values began: what is read is the declared default, not the current value.
    @Test func theDefaultIsTheDeclaredValueNotTheCurrentOne() throws {
        let unit = AVAudioUnitDelay()
        let parameters = try #require(unit.auAudioUnit.parameterTree?.allParameters)
        try #require(!parameters.isEmpty)

        let initial = parameters.map(\.value)

        for parameter in parameters {
            parameter.value = parameter.value == parameter.maxValue ? parameter.minValue : parameter.maxValue
        }

        for (parameter, value) in zip(parameters, initial) {
            #expect(parameter.value != value, "\(parameter.displayName) did not move")
            #expect(unit.defaultValue(of: parameter) == value, "\(parameter.displayName)")
        }
    }
}
