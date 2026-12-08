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
public final class HostAUState: Sendable {
    private struct Listener: Sendable {
        weak var channel: HostTransportChannel?
        let observerToken: Int
    }

    private struct State: Sendable {
        var published: HostTransportSnapshot?
        var renderSnapshot = HostTransportSnapshotC()
        var identity: UInt64 = 0
        var listeners: [ObjectIdentifier: Listener] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var snapshot: HostTransportSnapshot? {
        state.withLock { $0.published }
    }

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
