import XCTest
@testable import FridgeKit

final class FrameCodecTests: XCTestCase {
    func testMakePacketAndExtractPayloadRoundTrip() {
        let payload: [UInt8] = [0x01]
        let packet = FrameCodec.makePacket(payload: payload)
        XCTAssertEqual(packet.prefix(2), [0xFE, 0xFE])
        XCTAssertEqual(packet[2], 3)
        XCTAssertEqual(FrameCodec.extractPayload(packet), payload)
    }

    func testExtractPayloadAcceptsDoubleChecksum() {
        var packet = FrameCodec.makePacket(payload: [0x01])
        let sum = packet.dropLast(2).reduce(0) { $0 + Int($1) } & 0xFFFF
        let doubled = sum * 2
        packet[packet.count - 2] = UInt8((doubled >> 8) & 0xFF)
        packet[packet.count - 1] = UInt8(doubled & 0xFF)
        XCTAssertEqual(FrameCodec.extractPayload(packet), [0x01])
    }

    func testExtractPayloadRejectsInvalidHeader() {
        XCTAssertNil(FrameCodec.extractPayload([0x00, 0x01, 0x02]))
    }

    func testExtractPayloadRejectsLengthMismatch() {
        let packet = FrameCodec.makePacket(payload: [0x01, 0x02])
        XCTAssertNil(FrameCodec.extractPayload(Array(packet.dropLast(1))))
    }

    func testEncodeBindQueryReset() {
        XCTAssertEqual(FrameCodec.extractPayload(FrameCodec.encodeBind()), [0x00])
        XCTAssertEqual(FrameCodec.extractPayload(FrameCodec.encodeQuery()), [0x01])
        XCTAssertEqual(FrameCodec.extractPayload(FrameCodec.encodeReset()), [0x04])
    }

    func testEncodeSetZoneTargetMatchesK25Corpus() {
        let packet = FrameCodec.encodeSetZoneTarget(zone: 1, temperature: 0x25)
        XCTAssertEqual(packet.map { String(format: "%02x", $0) }.joined(), "fefe040525022a")

        let packet2 = FrameCodec.encodeSetZoneTarget(zone: 1, temperature: 0x26)
        XCTAssertEqual(packet2.map { String(format: "%02x", $0) }.joined(), "fefe040526022b")
    }

    func testDecodeBindNotification() {
        let notification = FrameCodec.decodeNotification([0x00, 0x01])
        XCTAssertEqual(notification, .bind(0x01))
    }

    func testDecodeZoneTargetAck() {
        XCTAssertEqual(
            FrameCodec.decodeNotification([0x05, 0x25]),
            .zoneTargetAck(zone: 1, temp: 0x25)
        )
        XCTAssertEqual(
            FrameCodec.decodeNotification([0x06, 0xFC]),
            .zoneTargetAck(zone: 2, temp: -4)
        )
    }

    func testDecodeSingleZoneStatus() {
        let statusBytes: [UInt8] = [
            0x00, 0x01, 0x00, 0x01,
            0x04, 0x0A, 0xF6, 0x02,
            0x00, 0x01,
            0x00, 0x00, 0xFB, 0x00, 0x26,
            0x55, 0x0C, 0x05,
        ]

        let payload = [FridgeCommand.query.rawValue] + statusBytes
        guard case let .status(status, echoOf: .query)? = FrameCodec.decodeNotification(payload) else {
            return XCTFail("Expected query status")
        }

        XCTAssertFalse(status.controlsLocked)
        XCTAssertTrue(status.poweredOn)
        XCTAssertEqual(status.runMode, .max)
        XCTAssertEqual(status.batterySaver, .mid)
        XCTAssertEqual(status.zone1.targetTemperature, 4)
        XCTAssertEqual(status.zone1.currentTemperature, 38)
        XCTAssertEqual(status.maxSelectableTemp, 10)
        XCTAssertEqual(status.minSelectableTemp, -10)
        XCTAssertEqual(status.temperatureUnit, .fahrenheit)
        XCTAssertEqual(status.batteryChargePercent, 0x55)
        XCTAssertEqual(status.batteryVoltage, 12.5, accuracy: 0.01)
        XCTAssertNil(status.zone2)
        XCTAssertEqual(status.rawPayload, statusBytes)
    }

    func testEncodeSetSingleZoneRoundTrip() {
        let statusBytes: [UInt8] = [
            0x01, 0x01, 0x01, 0x01,
            0x43, 0x44, 0xFC, 0x04,
            0x00, 0x01,
            0x00, 0x00, 0xFB, 0x00, 0x04,
            0x64, 0x0D, 0x03,
        ]

        let payload = [FridgeCommand.query.rawValue] + statusBytes
        guard case let .status(status, _)? = FrameCodec.decodeNotification(payload) else {
            return XCTFail("Expected status")
        }

        let setPacket = FrameCodec.encodeSet(status)
        guard let setPayload = FrameCodec.extractPayload(setPacket) else {
            return XCTFail("Expected valid set packet")
        }

        XCTAssertEqual(setPayload.count, 15)
        XCTAssertEqual(setPayload[0], FridgeCommand.set.rawValue)
        XCTAssertEqual(setPayload[1], 1)
        XCTAssertEqual(setPayload[2], 1)
        XCTAssertEqual(setPayload[8], 0x04)
        XCTAssertEqual(Int8(bitPattern: setPayload[13]), -5)
    }

    func testFragmentationAcrossAllBoundaries() {
        let packet = FrameCodec.encodeQuery()
        XCTAssertFalse(packet.isEmpty)

        for split in 1 ..< packet.count {
            for secondSplit in split ..< packet.count {
                let reassembler = FrameReassembler()
                let first = Array(packet.prefix(split))
                let second = Array(packet[split ..< secondSplit])
                let third = Array(packet[secondSplit...])

                var emitted: [[UInt8]] = []
                emitted.append(contentsOf: reassembler.feed(first))
                emitted.append(contentsOf: reassembler.feed(second))
                emitted.append(contentsOf: reassembler.feed(third))

                XCTAssertEqual(emitted.count, 1, "split=\(split) second=\(secondSplit)")
                XCTAssertEqual(emitted[0], packet)
            }
        }
    }

    func testFragmentationWithGarbagePrefix() {
        let packet = FrameCodec.encodeBind()
        let reassembler = FrameReassembler()
        let garbage: [UInt8] = [0x00, 0x11, 0x22]
        let split = packet.count / 2

        let emitted = reassembler.feed(garbage + Array(packet.prefix(split)))
        XCTAssertTrue(emitted.isEmpty)

        let emitted2 = reassembler.feed(Array(packet[split...]))
        XCTAssertEqual(emitted2.count, 1)
        XCTAssertEqual(emitted2[0], packet)
    }

    func testFragmentationTwoChunkEveryBoundary() {
        let packet = FrameCodec.makePacket(payload: [0x01, 0x02, 0x03, 0x04])

        for split in 1 ..< packet.count {
            let reassembler = FrameReassembler()
            let emitted1 = reassembler.feed(Array(packet.prefix(split)))
            let emitted2 = reassembler.feed(Array(packet[split...]))

            XCTAssertTrue(emitted1.isEmpty)
            XCTAssertEqual(emitted2.count, 1)
            XCTAssertEqual(emitted2[0], packet)
        }
    }

    func testLockOnlyChangesTheLockByteInTheSetFrame() {
        var status = MockTransport.singleZoneHardwareStatus()
        status.controlsLocked = false
        let unlocked = FrameCodec.encodeSet(status)
        status.controlsLocked = true
        let locked = FrameCodec.encodeSet(status)

        // Preamble (2), length, command, then the settings block: lock is its first byte.
        XCTAssertEqual(unlocked[4], 0)
        XCTAssertEqual(locked[4], 1)
        let changed = zip(unlocked, locked).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        XCTAssertEqual(changed.filter { $0 < locked.count - 2 }, [4])
    }

    /// An Alpicool C15: one compartment on a dual-zone board. Values are from an
    /// owner's screenshot (39 °C, target -5 °C, 12.6 V, zone 2 at -128 °C).
    private static let c15Status: [UInt8] = [
        0x00, 0x01, 0x01, 0x00,
        0xFB, 0x14, 0xEC, 0x02,
        0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x27,
        0x64, 0x0C, 0x06,
        0x00, 0x00, 0x00, 0x02,
        0x00, 0x00, 0x00, 0x00, 0x80,
        0x00, 0x00, 0x00,
    ]

    func testZoneWithoutASensorIsNotAZone() throws {
        let status = try XCTUnwrap(FrameCodec.decodeStatusPayload(Self.c15Status))
        XCTAssertEqual(status.zone1.currentTemperature, 39)
        XCTAssertEqual(status.zone1.targetTemperature, -5)
        XCTAssertNil(status.zone2)

        var fitted = Self.c15Status
        fitted[26] = 0xEE
        XCTAssertEqual(FrameCodec.decodeStatusPayload(fitted)?.zone2?.currentTemperature, -18)
    }

    func testSetFrameKeepsTheZone2BlockTheBoardSent() throws {
        var status = try XCTUnwrap(FrameCodec.decodeStatusPayload(Self.c15Status))
        status.controlsLocked = true
        let payload = try XCTUnwrap(FrameCodec.extractPayload(FrameCodec.encodeSet(status)))
        XCTAssertEqual(payload, [
            0x02, 0x01, 0x01, 0x01, 0x00, 0xFB, 0x14, 0xEC, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])
    }
}
