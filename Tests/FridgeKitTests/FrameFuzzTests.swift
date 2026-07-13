import XCTest
@testable import FridgeKit

final class FrameFuzzTests: XCTestCase {
    func testTenThousandRandomInputsNeverCrash() {
        var rng = FuzzRNG(seed: 0xF0057)

        for _ in 0 ..< 10_000 {
            let length = Int(rng.next() % 64)
            var bytes = [UInt8]()
            bytes.reserveCapacity(length)
            for _ in 0 ..< length {
                bytes.append(UInt8(truncatingIfNeeded: rng.next()))
            }

            _ = FrameCodec.extractPayload(bytes)
            _ = FrameCodec.decodeNotification(bytes)

            let reassembler = FrameReassembler()
            _ = reassembler.feed(bytes)
            _ = reassembler.feed(bytes)
        }
    }
}

private struct FuzzRNG {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0xDEADBEEF : seed
    }

    mutating func next() -> UInt64 {
        state = 1_103_515_245 &* state &+ 12_345
        return state
    }
}