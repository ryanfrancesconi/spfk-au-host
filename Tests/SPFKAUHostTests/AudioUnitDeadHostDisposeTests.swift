// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import SPFKAUHostTesting
import SPFKTesting
import Testing

@testable import SPFKAUHost

#if os(macOS)
    /// Removing units whose hosting process was killed while they rendered in a chain.
    ///
    /// Kills the out-of-process host this test process starts, which every out-of-process unit in the
    /// process shares, so it runs alone (`exclusive`) and outside `spfk-fast` (`slow`).
    @Suite(.serialized, .tags(.exclusive, .slow, .audioUnit), .timeLimit(.minutes(1)))
    @MainActor
    struct AudioUnitDeadHostDisposeTests {

        private static func hostPIDs() throws -> Set<Int32> {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            process.arguments = ["-f", "AUHostingService"]
            let pipe = Pipe()
            process.standardOutput = pipe
            try process.run()
            process.waitUntilExit()

            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            return Set(output.split(separator: "\n").compactMap { Int32($0) })
        }

        @Test func everyDeadUnitInAChainDetaches() async throws {
            let before = try Self.hostPIDs()

            var units: [AVAudioUnit] = []
            for _ in 0 ..< 3 {
                let unit = try #require(
                    try await AudioUnitChain.createEffect(
                        componentDescription: AudioUnitTestContent.auDelayDesc, options: .loadOutOfProcess
                    ))
                try #require(unit.isOutOfProcess, "AUDelay did not load out of process")
                units.append(unit)
            }

            let started = try Self.hostPIDs().subtracting(before)
            let host = try #require(
                started.count == 1 ? started.first : nil, "this process's host could not be told apart: \(started)")

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            let chain: [AVAudioNode] = [player] + units + [engine.mainMixerNode]

            for node in [player] + units { engine.attach(node) }
            for (source, destination) in zip(chain, chain.dropFirst()) {
                engine.connect(source, to: destination, format: format)
            }

            engine.mainMixerNode.outputVolume = 0
            try engine.start()
            defer { engine.stop() }

            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
            buffer.frameLength = 4800
            player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            player.play()

            let target = ObjectIdentifier(units[0].auAudioUnit)
            let invalidated = Task { await waitForInvalidation(of: target) }
            try await Task.sleep(for: .milliseconds(300))

            #expect(kill(host, SIGKILL) == 0)
            await invalidated.value

            for unit in units {
                #expect(throws: Never.self) { try AudioUnitDescription(avAudioUnit: unit).dispose() }
            }

            #expect(units.allSatisfy { $0.engine == nil })
            #expect(!engine.attachedNodes.contains { node in units.contains { $0 === node } })
        }
    }

#endif
