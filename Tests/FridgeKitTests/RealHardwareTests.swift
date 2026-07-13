import XCTest
@testable import FridgeKit

/// Frames captured from a real Vevor portable fridge (BLE name "WT-0001") on
/// 2026-07-13 via `swift run frostprobe`. This is ground truth: if the codec
/// stops decoding these bytes the way the hardware means them, it is broken.
final class RealHardwareTests: XCTestCase {
    /// Query response, fridge powered on, AC-powered, compressor holding -4 °C
    /// against a -3 °C target.
    static let queryResponse: [UInt8] = [
        0xFE, 0xFE, 0x15, 0x01, 0x00, 0x01, 0x00, 0x00, 0xFD, 0x14,
        0xEC, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFC, 0x64,
        0x0E, 0x04, 0x05, 0x84,
    ]

    func testRealFridgeQueryResponseValidatesAndDecodes() {
        guard let payload = FrameCodec.extractPayload(Self.queryResponse) else {
            return XCTFail("Real hardware frame failed checksum/length validation")
        }
        guard case let .status(status, echoOf: command)? = FrameCodec.decodeNotification(payload) else {
            return XCTFail("Real hardware frame did not decode to a status")
        }

        XCTAssertEqual(command, .query)
        XCTAssertTrue(status.poweredOn)
        XCTAssertFalse(status.controlsLocked)
        XCTAssertEqual(status.runMode, .max)
        XCTAssertEqual(status.batterySaver, .low)
        XCTAssertEqual(status.temperatureUnit, .celsius)
        XCTAssertEqual(status.batteryVoltage, 14.4, accuracy: 0.01)
        XCTAssertEqual(status.batteryChargePercent, 100)
        XCTAssertEqual(status.maxSelectableTemp, 20)
        XCTAssertEqual(status.minSelectableTemp, -20)
        XCTAssertEqual(status.zone1.currentTemperature, -4)
        XCTAssertEqual(status.zone1.targetTemperature, -3)
        XCTAssertNil(status.zone2, "This unit reports a single controllable zone (18-byte payload)")
    }

    /// The commands the app sends, byte-for-byte as the real fridge accepted them.
    func testCommandsMatchWhatTheRealFridgeAccepted() {
        XCTAssertEqual(FrameCodec.encodeBind(), [0xFE, 0xFE, 0x03, 0x00, 0x01, 0xFF])
        XCTAssertEqual(FrameCodec.encodeQuery(), [0xFE, 0xFE, 0x03, 0x01, 0x02, 0x00])
    }

    /// The real unit advertises service 1812, not the 1234 it implements, so a
    /// service-filtered scan misses it entirely. Discovery must match on name.
    func testRealFridgeIsDiscoverableByName() {
        XCTAssertTrue(
            FridgeIdentification.isLikelyFridge(name: "WT-0001", advertisesFridgeService: false),
            "The real fridge does not advertise service 1234 and must still be discoverable"
        )
        XCTAssertFalse(FridgeIdentification.isLikelyFridge(name: "Jean's iPhone", advertisesFridgeService: false))
        XCTAssertFalse(FridgeIdentification.isLikelyFridge(name: nil, advertisesFridgeService: false))
        XCTAssertTrue(FridgeIdentification.isLikelyFridge(name: "Anything", advertisesFridgeService: true))
    }
}
