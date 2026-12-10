// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import AVFoundation
import Foundation
import SPFKBase

/// An Audio Unit whose hosting process did not answer within the host check's timeout.
public struct AudioUnitHostNotResponding: Error, Equatable {
    /// The unit's name, read locally so a hung host cannot hold it.
    public let name: String

    public init(name: String) {
        self.name = name
    }
}

/// Asks out-of-process units' hosts to answer before a caller makes a call that would wait on them
/// with no timeout, such as an engine connection.
public enum AudioUnitHostCheck {
    /// Returns once every unit's host has answered or been invalidated, probing them concurrently.
    ///
    /// Throws ``AudioUnitHostNotResponding`` for the first unit whose host outlasts `timeout`. That
    /// unit is then refused at once, without waiting, until its host answers or it is invalidated.
    public static func requireAnswer(
        from units: [AVAudioUnit],
        timeout: Duration = AudioUnitHostingError.hostCallTimeout
    ) async throws {
        try await requireAnswer(from: units, timeout: timeout, probe: probe)
    }

    /// Asks the unit's host for its latency, a round trip a hung host never answers. A unit whose
    /// host is gone fails it with an XPC connection error and is recorded as invalidated.
    static func probe(_ unit: AVAudioUnit) {
        var latency: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)

        let status = AudioUnitGetProperty(
            unit.audioUnit, kAudioUnitProperty_Latency, kAudioUnitScope_Global, 0, &latency, &size
        )

        let connectionLost = [CocoaError.Code.xpcConnectionInvalid, .xpcConnectionInterrupted].map { OSStatus($0.rawValue) }
        if connectionLost.contains(status) { InvalidatedAudioUnits.record(unit) }
    }

    /// Makes `body`, a synchronous call into `unit`, on a thread of its own, so a hung host costs the
    /// caller `timeout` rather than its thread.
    ///
    /// Throws ``AudioUnitHostNotResponding`` when the host outlasts `timeout`, or at once while an
    /// earlier call or check is still waiting on it. The abandoned call can still complete if the
    /// host later answers.
    public static func call<T: Sendable>(
        into unit: AVAudioUnit,
        timeout: Duration = AudioUnitHostingError.hostCallTimeout,
        _ body: @escaping @Sendable () throws -> T
    ) async throws -> T {
        if let refusal = UnresponsiveAudioUnits.refusal(for: [unit]) { throw refusal }

        do {
            return try await boundedHostCall(into: unit, timeout: timeout, body)
        } catch AudioUnitHostingError.hostCallTimedOut {
            UnresponsiveAudioUnits.remember(unit, name: unit.name, probe: probe)
            throw AudioUnitHostNotResponding(name: unit.name)
        }
    }

    static func requireAnswer(
        from units: [AVAudioUnit],
        timeout: Duration,
        probe: @escaping @Sendable (AVAudioUnit) -> Void
    ) async throws {
        guard units.isNotEmpty else { return }

        if let refusal = UnresponsiveAudioUnits.refusal(for: units) { throw refusal }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for unit in units {
                group.addTask {
                    do {
                        try await boundedHostCall(into: unit, timeout: timeout) { probe(unit) }

                    } catch AudioUnitHostingError.hostInvalidated {
                        // A dead host fails its calls fast rather than holding them.

                    } catch AudioUnitHostingError.hostCallTimedOut {
                        UnresponsiveAudioUnits.remember(unit, name: unit.name, probe: probe)
                        throw AudioUnitHostNotResponding(name: unit.name)
                    }
                }
            }

            try await group.waitForAll()
        }
    }
}

extension AVAudioUnit {
    /// Whether this unit runs in a hosting process of its own, answering calls over XPC.
    public var isOutOfProcess: Bool {
        #if os(macOS)
            !auAudioUnit.isLoadedInProcess
        #else
            true
        #endif
    }
}

extension AVAudioEngine {
    /// The attached Audio Units that run out of process.
    public var outOfProcessAudioUnits: [AVAudioUnit] {
        attachedNodes.compactMap { $0 as? AVAudioUnit }.filter(\.isOutOfProcess)
    }
}
