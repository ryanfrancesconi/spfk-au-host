// Copyright Ryan Francesconi. All Rights Reserved. Revision History at https://github.com/ryanfrancesconi/spfk-au-host

import AVFoundation
import Foundation
import Testing

@testable import SPFKAUHost

@Suite(.timeLimit(.minutes(1)))
struct AudioUnitInstantiationFallbackTests {
    private struct Refused: Error {}

    #if os(macOS)
        private static let inProcess: AudioComponentInstantiationOptions = .loadInProcess
    #else
        private static let inProcess: AudioComponentInstantiationOptions = []
    #endif

    /// Runs `createEffect(instantiate:)` with an out-of-process attempt that throws `outOfProcessError`,
    /// returning the options of every attempt and what the call threw, if anything.
    private func attempts(
        whenOutOfProcessThrows outOfProcessError: Error
    ) async -> (options: [AudioComponentInstantiationOptions], error: Error?) {
        var options: [AudioComponentInstantiationOptions] = []

        do {
            _ = try await AudioUnitChain.createEffect { attempt in
                options.append(attempt)
                if attempt == .loadOutOfProcess { throw outOfProcessError }
                return nil
            }
            return (options, nil)
        } catch {
            return (options, error)
        }
    }

    @Test func aTimedOutHostIsNotRetriedInProcess() async {
        let result = await attempts(whenOutOfProcessThrows: AudioUnitHostingError.instantiationTimedOut)

        #expect(result.options == [.loadOutOfProcess])
        #expect(result.error as? AudioUnitHostingError == .instantiationTimedOut)
    }

    @Test func aDroppedHostConnectionIsNotRetriedInProcess() async {
        let invalidated = NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionInvalid)
        let result = await attempts(whenOutOfProcessThrows: invalidated)

        #expect(result.options == [.loadOutOfProcess])
        #expect((result.error as? NSError)?.code == NSXPCConnectionInvalid)
    }

    @Test func aUnitRefusingOutOfProcessIsRetriedInProcess() async {
        let result = await attempts(whenOutOfProcessThrows: Refused())

        #expect(result.options == [.loadOutOfProcess, Self.inProcess])
        #expect(result.error == nil)
    }
}
