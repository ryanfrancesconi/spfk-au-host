// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import Foundation
import SPFKAudioBase
import SPFKAudioBaseC

/// The host transport as hosted Audio Units are told it: each render reports the position at its
/// own first sample, computed from this.
///
/// A mapping rather than a position, so the main actor publishes only when the transport changes,
/// and the render thread works out every position itself from its own sample time.
public struct HostTransportSnapshot: Equatable, Sendable {
    public enum Motion: Equatable, Sendable {
        /// Stopped, with the playhead at a reported position in seconds, to play at `rate`.
        case parked(at: TimeInterval, rate: Double = 1)

        /// Playing: the position at each render sample.
        case playing(TimelineMapping)
    }

    public var motion: Motion

    /// Added to a mapping position to give the reported position.
    public var positionOffset: TimeInterval

    /// In beats per minute of the source; units are told it scaled by the playing rate.
    public var tempo: Double
    public var timeSignatureNumerator: Int
    public var timeSignatureDenominator: Int

    /// In reported seconds; non-nil while cycling.
    public var cycleRange: ClosedRange<TimeInterval>?

    public var renderSampleRate: Double

    public init(
        motion: Motion,
        positionOffset: TimeInterval = 0,
        tempo: Double,
        timeSignatureNumerator: Int = 4,
        timeSignatureDenominator: Int = 4,
        cycleRange: ClosedRange<TimeInterval>? = nil,
        renderSampleRate: Double
    ) {
        self.motion = motion
        self.positionOffset = positionOffset
        self.tempo = tempo
        self.timeSignatureNumerator = timeSignatureNumerator
        self.timeSignatureDenominator = timeSignatureDenominator
        self.cycleRange = cycleRange
        self.renderSampleRate = renderSampleRate
    }
}

extension HostTransportSnapshot {
    /// Whether `next` continues this snapshot's play: the same mapping with rate changes added.
    func isContinued(by next: HostTransportSnapshot) -> Bool {
        guard case let .playing(current) = motion, case let .playing(following) = next.motion else { return false }

        return current.renderAnchor == following.renderAnchor
            && current.sourceAnchor == following.sourceAnchor
            && current.rate == following.rate
            && current.direction == following.direction
            && current.loop == following.loop
            && current.renderSampleRate == following.renderSampleRate
            && following.rateChanges.starts(with: current.rateChanges)
    }

    /// The snapshot as the render thread reads it, carrying the newest rate changes that fit.
    ///
    /// Built here, off the render thread, so the render side only ever copies a fixed-size struct.
    /// Anchors that need the render timeline (host times, adoption) stay unbound until a render
    /// adopts the snapshot.
    func renderSnapshot(identity: UInt64) -> HostTransportSnapshotC {
        var snapshot = HostTransportSnapshotC()
        snapshot.identity = identity
        snapshot.cycling = cycleRange != nil
        snapshot.positionOffset = positionOffset
        snapshot.tempo = tempo
        snapshot.timeSignatureNumerator = Double(timeSignatureNumerator)
        snapshot.timeSignatureDenominator = Int64(timeSignatureDenominator)
        snapshot.cycleStart = cycleRange?.lowerBound ?? 0
        snapshot.cycleEnd = cycleRange?.upperBound ?? 0
        snapshot.renderSampleRate = renderSampleRate

        switch motion {
        case let .parked(position, rate):
            snapshot.parkedPosition = position
            snapshot.mapping.rate = rate

        case let .playing(mapping):
            snapshot.moving = true
            snapshot.mapping = mapping.renderMapping(anchorSample: 0)
            (snapshot.anchorKind, snapshot.anchorSample, snapshot.anchorHostTime) = Self.anchor(mapping.renderAnchor)

            let capacity = Int(HostTransportMaxRateChanges)
            let first = max(0, mapping.rateChanges.count - capacity)
            let carried = mapping.rateChanges[first...]
            snapshot.firstChange = Int32(first)
            snapshot.changeCount = Int32(carried.count)

            withUnsafeMutablePointer(to: &snapshot.changes) {
                $0.withMemoryRebound(to: HostRateChangeC.self, capacity: capacity) { slots in
                    for (slot, change) in carried.enumerated() {
                        let (kind, sample, hostTime) = Self.anchor(change.effectiveFrom)
                        slots[slot] = HostRateChangeC(kind: kind, sample: sample, hostTime: hostTime, rate: change.rate)
                    }
                }
            }
        }

        return snapshot
    }

    private static func anchor(_ anchor: TimelineAnchor) -> (HostAnchorKindC, Int64, UInt64) {
        switch anchor {
        case let .sample(sample): (HostAnchorKindSample, sample, 0)
        case let .host(hostTime): (HostAnchorKindHostTime, 0, hostTime)
        case .atAdoption: (HostAnchorKindAdoption, 0, 0)
        }
    }
}
