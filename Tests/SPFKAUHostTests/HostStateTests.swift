import AudioToolbox
import AVFoundation
import Foundation
import SPFKAudioBase
import Testing

@testable import SPFKAUHost

/// A hosted AU's musical context and transport state, read through its own blocks after offline
/// renders, which is when its render observer binds the cycle's sample time.
@MainActor
struct HostAUStateTests {
    nonisolated static let auDelayDesc = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: 0x64656C79, // 'dely' - AUDelay
        componentManufacturer: kAudioUnitManufacturer_Apple,
        componentFlags: 0,
        componentFlagsMask: 0
    )

    nonisolated static let sampleRate: Double = 48000
    nonisolated static let blockSize: AVAudioFrameCount = 512

    /// An AUDelay rendered offline behind a silent player.
    @MainActor
    final class OfflineHost {
        let engine = AVAudioEngine()
        let unit: AVAudioUnit
        let buffer: AVAudioPCMBuffer

        init() async throws {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: HostAUStateTests.sampleRate, channels: 2))
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: HostAUStateTests.blockSize)

            unit = try await AVAudioUnit.instantiate(with: HostAUStateTests.auDelayDesc, options: [])
            let player = AVAudioPlayerNode()
            engine.attach(player)
            engine.attach(unit)
            engine.connect(player, to: unit, format: format)
            engine.connect(unit, to: engine.mainMixerNode, format: format)
            try engine.start()

            buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: HostAUStateTests.blockSize))
        }

        var au: AUAudioUnit { unit.auAudioUnit }

        func render(blocks: Int = 1) throws {
            for _ in 0 ..< blocks {
                #expect(try engine.renderOffline(HostAUStateTests.blockSize, to: buffer) == .success)
            }
        }

        /// The sample time of the block rendered last.
        var lastBlockStart: Int64 { engine.manualRenderingSampleTime - Int64(HostAUStateTests.blockSize) }

        func musicalContext() -> (result: Bool?, tempo: Double, numerator: Double, denominator: Int, beat: Double) {
            var tempo: Double = 0, numerator: Double = 0, denominator = 0, beat: Double = 0
            let result = au.musicalContextBlock?(&tempo, &numerator, &denominator, &beat, nil, nil)
            return (result, tempo, numerator, denominator, beat)
        }

        func transportState() -> (result: Bool?, flags: AUHostTransportStateFlags, samplePosition: Double) {
            var flags = AUHostTransportStateFlags(), samplePosition: Double = 0
            let result = au.transportStateBlock?(&flags, &samplePosition, nil, nil)
            return (result, flags, samplePosition)
        }
    }

    private func playing(_ mapping: TimelineMapping) -> HostTransportSnapshot {
        HostTransportSnapshot(motion: .playing(mapping), tempo: 120, renderSampleRate: Self.sampleRate)
    }

    @Test func beforeAPublishThereIsNoContext() async throws {
        let host = try await OfflineHost()
        let state = HostAUState()
        state.attach(to: host.au)
        try host.render()

        #expect(host.musicalContext().result == false)
        #expect(host.transportState().result == false)
    }

    @Test func aParkedPlayheadIsReported() async throws {
        let host = try await OfflineHost()
        let state = HostAUState()
        state.attach(to: host.au)
        state.publish(HostTransportSnapshot(
            motion: .parked(at: 2),
            tempo: 90,
            timeSignatureNumerator: 3,
            timeSignatureDenominator: 4,
            renderSampleRate: Self.sampleRate
        ))
        try host.render()

        let context = host.musicalContext()
        #expect(context.result == true)
        #expect(context.tempo == 90)
        #expect(context.numerator == 3)
        #expect(context.denominator == 4)
        #expect(context.beat == 3)

        let transport = host.transportState()
        #expect(!transport.flags.contains(.moving))
        #expect(transport.samplePosition == 2 * Self.sampleRate)
    }

    /// A unit attached after the publish gets the latest snapshot.
    @Test func aLateAttachGetsTheLatestSnapshot() async throws {
        let host = try await OfflineHost()
        let state = HostAUState()
        state.publish(HostTransportSnapshot(motion: .parked(at: 1), tempo: 120, renderSampleRate: Self.sampleRate))
        state.attach(to: host.au)
        try host.render()

        #expect(host.musicalContext().beat == 2)
    }

    /// Each render reports the position at its own first sample.
    @Test func thePositionFollowsTheRenderedSample() async throws {
        let host = try await OfflineHost()
        let state = HostAUState()
        state.attach(to: host.au)
        state.publish(playing(try TimelineMapping(renderAnchor: .sample(0), sourceAnchor: 0, renderSampleRate: Self.sampleRate)))

        for _ in 0 ..< 3 {
            try host.render()
            let expected = Double(host.lastBlockStart) / Self.sampleRate * 2
            #expect(abs(host.musicalContext().beat - expected) < 1e-9)
            #expect(host.transportState().flags.contains(.moving))
        }
    }

    /// A rate change published during a play folds at its sample rather than restarting the play.
    @Test func aRateChangeContinuesThePlay() async throws {
        let host = try await OfflineHost()
        let state = HostAUState()
        state.attach(to: host.au)

        let mapping = try TimelineMapping(renderAnchor: .sample(0), sourceAnchor: 0, renderSampleRate: Self.sampleRate)
        state.publish(playing(mapping))
        try host.render(blocks: 10)
        state.publish(playing(try mapping.changingRate(to: 2, from: .sample(48000))))

        // Past the change: one second at 1x, then the rest at 2x.
        try host.render(blocks: 180)
        let seconds = 1 + 2 * (Double(host.lastBlockStart) - Self.sampleRate) / Self.sampleRate
        let context = host.musicalContext()

        #expect(abs(context.beat - seconds * 2) < 1e-9)
        #expect(context.tempo == 240)
    }

    @Test func detachTakesTheBlocksBack() async throws {
        let host = try await OfflineHost()
        let state = HostAUState()
        state.attach(to: host.au)
        state.detach(from: host.au)

        #expect(host.au.musicalContextBlock == nil)
        #expect(host.au.transportStateBlock == nil)
    }

    /// The state never keeps a unit alive.
    @Test func anAttachedUnitIsFreed() async throws {
        let state = HostAUState()
        weak var unit: AUAudioUnit?

        try await {
            let host = try await OfflineHost()
            state.attach(to: host.au)
            unit = host.au
            host.engine.stop()
        }()

        #expect(unit == nil)
        state.publish(HostTransportSnapshot(motion: .parked(at: 0), tempo: 120, renderSampleRate: Self.sampleRate))
    }
}
