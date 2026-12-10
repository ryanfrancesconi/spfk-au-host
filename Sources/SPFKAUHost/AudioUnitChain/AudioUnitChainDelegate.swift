// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

/// Delegate protocol for receiving events and managing connections within an `AudioUnitChain`.
public protocol AudioUnitChainDelegate: AnyObject, AudioEngineConnection, AudioUnitAvailability {
    func audioUnitChain(_ audioUnitChain: AudioUnitChain, event: AudioUnitChainEvent) async

    /// Runs `work` before returning, in the isolation domain that makes this delegate's connections.
    ///
    /// The chain detaches, allocates and resets its units through this, so those calls are ordered
    /// with every attach and connect rather than racing them from the chain's own actor.
    func performGraphWork(_ work: @Sendable () throws -> Void) async throws
}
