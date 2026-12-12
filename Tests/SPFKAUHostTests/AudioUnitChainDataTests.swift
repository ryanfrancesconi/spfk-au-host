import AVFoundation
import Foundation
import SPFKAUHost
import Testing

@testable import SPFKAUHost

struct AudioUnitChainDataTests {
    @Test func checkValidIndex() async throws {
        let data = AudioUnitChainData(insertCount: 3)
        try data.check(index: 0)
        try data.check(index: 2)
    }

    @Test func checkInvalidIndexThrows() async {
        let data = AudioUnitChainData(insertCount: 3)
        #expect(throws: (any Error).self) {
            try data.check(index: 3)
        }
    }

    @Test func checkNegativeIndexThrows() async {
        let data = AudioUnitChainData(insertCount: 3)
        #expect(throws: (any Error).self) {
            try data.check(index: -1)
        }
    }

    @Test func effectAtEmptySlotReturnsNil() async throws {
        let data = AudioUnitChainData(insertCount: 3)
        let effect = try data.effect(at: 0)
        #expect(effect == nil)
    }

    @Test func effectAtInvalidIndexThrows() async {
        let data = AudioUnitChainData(insertCount: 3)
        #expect(throws: (any Error).self) {
            try data.effect(at: 5)
        }
    }

    @Test func latencyAtEmptySlotReturnsZero() async throws {
        let data = AudioUnitChainData(insertCount: 3)
        let latency = try data.latency(at: 0)
        #expect(latency == 0)
    }

    @Test func isBypassedAtEmptySlotReturnsFalse() async throws {
        let data = AudioUnitChainData(insertCount: 3)
        let bypassed = try data.isBypassed(at: 0)
        #expect(bypassed == false)
    }

    @Test func removeAllOnEmptyChainSucceeds() async throws {
        var data = AudioUnitChainData(insertCount: 3)
        data.removeAll()
        let count = data.effectsCount
        #expect(count == 0)
    }

    @Test func removeAtEmptySlotSucceeds() async throws {
        var data = AudioUnitChainData(insertCount: 3)
        try data.remove(index: 0)
        let effect = try data.effect(at: 0)
        #expect(effect == nil)
    }

    // MARK: - minimumInsertCount

    @Test func minimumInsertCountUnchangedAfterAppend() async {
        var data = AudioUnitChainData(insertCount: 3)
        data.appendSlot()
        let min = data.minimumInsertCount
        #expect(min == 3)
    }

    // MARK: - appendSlot

    @Test func appendSlotIncreasesCount() async {
        var data = AudioUnitChainData(insertCount: 3)
        data.appendSlot()
        let count = data.insertCount
        #expect(count == 4)
    }

    @Test func appendSlotAddsEmptySlot() async throws {
        var data = AudioUnitChainData(insertCount: 3)
        data.appendSlot()
        let effect = try data.effect(at: 3)
        #expect(effect == nil)
    }

    // MARK: - removeLastSlot

    @Test func removeLastSlotDecreasesCount() async throws {
        var data = AudioUnitChainData(insertCount: 3)
        data.appendSlot()
        try data.removeLastSlot()
        let count = data.insertCount
        #expect(count == 3)
    }

    @Test func removeLastSlotAtMinimumThrows() async {
        var data = AudioUnitChainData(insertCount: 3)
        #expect(throws: (any Error).self) {
            try data.removeLastSlot()
        }
    }

    @Test func removeLastSlotMultipleAppendAndRemove() async throws {
        var data = AudioUnitChainData(insertCount: 2)
        data.appendSlot()
        data.appendSlot()
        data.appendSlot()
        let count = data.insertCount
        #expect(count == 5)

        try data.removeLastSlot()
        try data.removeLastSlot()
        let countAfter = data.insertCount
        #expect(countAfter == 3)
    }

    @Test func removeLastSlotStopsAtMinimum() async throws {
        var data = AudioUnitChainData(insertCount: 2)
        data.appendSlot()
        try data.removeLastSlot()

        // Now at minimum
        #expect(throws: (any Error).self) {
            try data.removeLastSlot()
        }
    }
}
