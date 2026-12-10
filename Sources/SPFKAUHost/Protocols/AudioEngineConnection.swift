// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation

/// Protocol for connecting and attaching audio nodes within an audio engine.
public protocol AudioEngineConnection: Sendable {
    func connectAndAttach(_ node1: AVAudioNode, to node2: AVAudioNode, format: AVAudioFormat?) async throws
}

extension AudioEngineConnection {
    /// Connects and attaches two audio nodes using the system format.
    public func connectAndAttach(_ node1: AVAudioNode, to node2: AVAudioNode) async throws {
        try await connectAndAttach(node1, to: node2, format: nil) // use systemFormat
    }
}
