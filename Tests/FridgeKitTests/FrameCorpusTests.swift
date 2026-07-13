import XCTest
@testable import FridgeKit

final class FrameCorpusTests: XCTestCase {
    func testK25PingCommandPacket() {
        let bytes: [UInt8] = [0xFE, 0xFE, 0x03, 0x01, 0x02, 0x00]
        XCTAssertEqual(FrameCodec.extractPayload(bytes), [0x01])
    }

    func testK25SetTempCommandUnmarshal() {
        let bytes: [UInt8] = [0xFE, 0xFE, 0x04, 0x05, 0x25, 0x02, 0x2A]
        XCTAssertEqual(FrameCodec.extractPayload(bytes), [0x05, 0x25])
        XCTAssertEqual(
            FrameCodec.decodeNotification([0x05, 0x25]),
            .zoneTargetAck(zone: 1, temp: 0x25)
        )
    }

    func testK25SetTempCommandMarshalRoundTrip() {
        let encoded = FrameCodec.encodeSetZoneTarget(zone: 1, temperature: 0x25)
        XCTAssertEqual(encoded, [0xFE, 0xFE, 0x04, 0x05, 0x25, 0x02, 0x2A])
    }

    func testDualZoneStatusDecodeEncodeRoundTrip() {
        let statusBytes: [UInt8] = [
            0x00, 0x01, 0x01, 0x02,
            0x04, 0x0A, 0xF6, 0x02,
            0x00, 0x00,
            0x00, 0x00, 0xFB, 0x00, 0x26,
            0x55, 0x0C, 0x05,
            0xF6, 0x00, 0x00, 0x03,
            0x00, 0x00, 0x00, 0x00, 0xFB,
            0x00,
        ]

        let payload = [FridgeCommand.query.rawValue] + statusBytes
        guard case let .status(status, _)? = FrameCodec.decodeNotification(payload) else {
            return XCTFail("Expected dual-zone status")
        }

        XCTAssertNotNil(status.zone2)
        XCTAssertEqual(status.zone1.targetTemperature, 4)
        XCTAssertEqual(status.zone2?.targetTemperature, -10)
        XCTAssertEqual(status.zone2?.currentTemperature, -5)
        XCTAssertEqual(status.runMode, .eco)
        XCTAssertEqual(status.batterySaver, .high)

        // Expected packet generated independently with the Python reference
        // (brassmonkey_fridge.py encode_set_command + create_packet), not by
        // reading back this codec's own output.
        let expectedSetPacket: [UInt8] = [
            0xFE, 0xFE, 0x1C, 0x02, 0x00, 0x01, 0x01, 0x02, 0x04, 0x0A,
            0xF6, 0x02, 0x00, 0x00, 0x00, 0x00, 0xFB, 0x00, 0xF6, 0x00,
            0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x05,
            0x18,
        ]
        XCTAssertEqual(FrameCodec.encodeSet(status), expectedSetPacket)
    }

    func testStatusPacketRoundTripThroughPacketLayer() {
        let statusBytes: [UInt8] = [
            0x01, 0x01, 0x00, 0x01,
            0x05, 0x08, 0xF0, 0x03,
            0x01, 0x01,
            0x01, 0x02, 0x03, 0x04, 0x20,
            0x70, 0x0B, 0x08,
        ]

        let notificationPayload = [FridgeCommand.query.rawValue] + statusBytes
        let packet = FrameCodec.makePacket(payload: notificationPayload)

        guard let extracted = FrameCodec.extractPayload(packet) else {
            return XCTFail("Expected extractable packet")
        }
        guard case let .status(decoded, echoOf: command)? = FrameCodec.decodeNotification(extracted) else {
            return XCTFail("Expected decoded status")
        }

        XCTAssertEqual(command, .query)
        XCTAssertEqual(decoded.rawPayload, statusBytes)

        let reencoded = FrameCodec.encodeSet(decoded)
        guard let setPayload = FrameCodec.extractPayload(reencoded) else {
            return XCTFail("Expected valid set packet")
        }

        XCTAssertEqual(setPayload[1], 1)
        XCTAssertEqual(setPayload[2], 1)
        XCTAssertEqual(Int8(bitPattern: setPayload[5]), 5)
        XCTAssertEqual(Int8(bitPattern: setPayload[13]), 3)
    }

    func testReassemblerEmitsDecodedCorpusPacket() {
        let packet: [UInt8] = [0xFE, 0xFE, 0x04, 0x05, 0x25, 0x02, 0x2A]
        let reassembler = FrameReassembler()
        let emitted = reassembler.feed(packet)
        XCTAssertEqual(emitted, [packet])
    }
}