// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AudioToolbox
import os
import SPFKAudioBaseC
import SPFKAUHostC

/// Publishes the host transport to hosted Audio Units.
///
/// Each attached unit computes its musical context and transport state on the render thread, at
/// the sample time of the render asking, from the latest ``HostTransportSnapshot``. Publish when
/// the transport changes: play, stop, seek, loop, rate, tempo or time signature.
///
/// A unit holds its own line to the host, so one that is discarded without ``detach(from:)``
/// drops out on its own.
///
/// Everything here runs off the render thread. The render side is each unit's
/// `HostTransportChannel` (SPFKAUHostC), which reads what this publishes without ever taking this
/// type's lock.
public final class HostAUState: Sendable {
    private struct Listener: Sendable {
        /// Weak: the unit's blocks own the channel, so a discarded unit's entry empties itself.
        weak var channel: HostTransportChannel?
        let observerToken: Int
    }

    private struct State: Sendable {
        var published: HostTransportSnapshot?
        var renderSnapshot = HostTransportSnapshotC()
        var identity: UInt64 = 0
        var listeners: [ObjectIdentifier: Listener] = [:]
    }

    /// Serializes publishers, which the channels' triple buffers require: one writer at a time.
    /// The render thread never takes it. `OSAllocatedUnfairLock` rather than `Mutex`, which needs
    /// macOS 15; this package supports 13.
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var snapshot: HostTransportSnapshot? {
        state.withLock { $0.published }
    }

    /// Converts once to the plain C snapshot, then copies it into every channel. Wait-free for the
    /// render thread, which picks it up at its next render.
    public func publish(_ snapshot: HostTransportSnapshot) {
        state.withLock { state in
            guard state.published != snapshot else { return }

            if state.published?.isContinued(by: snapshot) != true {
                state.identity += 1
            }

            state.published = snapshot
            state.renderSnapshot = snapshot.renderSnapshot(identity: state.identity)
            state.listeners = state.listeners.filter { $0.value.channel != nil }

            for listener in state.listeners.values {
                listener.channel?.publish(&state.renderSnapshot)
            }
        }
    }

    /// Gives `unit` the host's musical context and transport state. Attaching twice does nothing.
    public func attach(to unit: AUAudioUnit) {
        let key = ObjectIdentifier(unit)
        guard state.withLock({ $0.listeners[key]?.channel == nil }) else { return }

        // The AU copies the observer and blocks, and that copy is the channel's only strong owner.
        let channel = HostTransportChannel()
        let token = unit.token(byAddingRenderObserver: channel.makeRenderObserver())
        unit.musicalContextBlock = channel.makeMusicalContextBlock()
        unit.transportStateBlock = channel.makeTransportStateBlock()

        state.withLock { state in
            state.listeners[key] = Listener(channel: channel, observerToken: token)
            if state.published != nil { channel.publish(&state.renderSnapshot) }
        }
    }

    /// Takes the host's blocks and render observer back from `unit`.
    public func detach(from unit: AUAudioUnit) {
        let key = ObjectIdentifier(unit)
        guard let listener = state.withLock({ $0.listeners.removeValue(forKey: key) }) else { return }

        unit.removeRenderObserver(listener.observerToken)
        unit.musicalContextBlock = nil
        unit.transportStateBlock = nil
    }
}
