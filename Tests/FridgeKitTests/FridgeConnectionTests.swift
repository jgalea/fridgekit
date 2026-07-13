import XCTest
@testable import FridgeKit

final class FridgeConnectionTests: XCTestCase {
    private var transport: MockTransport!
    private var connection: FridgeConnection!

    override func setUp() async throws {
        transport = MockTransport()
        connection = FridgeConnection(transport: transport, commandTimeout: .milliseconds(500))
    }

    override func tearDown() async throws {
        await connection.disconnect()
        connection = nil
        transport = nil
    }

    func testConnectQueryEmitsStatusEvent() async throws {
        let peripheralID = transport.peripheralID

        var discovered: FridgeAdvertisement?
        var connectionStates: [ConnectionState] = []
        var statuses: [FridgeStatus] = []

        let eventTask = Task {
            for await event in connection.events {
                switch event {
                case let .discovered(ad):
                    discovered = ad
                case let .connectionState(state):
                    connectionStates.append(state)
                case let .status(status):
                    statuses.append(status)
                default:
                    break
                }
            }
        }

        await connection.startScanning()
        await connection.connect(to: peripheralID)

        try await waitUntil(timeout: 2) {
            statuses.count >= 1 && connectionStates.contains(.connected)
        }

        eventTask.cancel()

        XCTAssertEqual(discovered?.id, peripheralID)
        XCTAssertTrue(connectionStates.contains(.connected))
        XCTAssertEqual(statuses.first?.zone1.targetTemperature, 4)
        XCTAssertEqual(statuses.first?.zone1.currentTemperature, 5)
    }

    func testSetZoneTargetConfirmByReadbackHappyPath() async throws {
        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        let confirmed = try await connection.setZoneTarget(zone: 1, temperature: 8)
        XCTAssertEqual(confirmed, 8)
        XCTAssertEqual(transport.currentStatus().zone1.targetTemperature, 8)
    }

    func testSetZoneTargetTimeoutWhenResponseDropped() async throws {
        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        transport.setDropNextResponse(true)

        do {
            _ = try await connection.setZoneTarget(zone: 1, temperature: 9)
            XCTFail("Expected timeout")
        } catch let error as FridgeError {
            XCTAssertEqual(error, .timeout)
        }
    }

    func testApplyPreservesUnmodeledRawPayloadBytes() async throws {
        let statusBytes: [UInt8] = [
            0x00, 0x01, 0x00, 0x01,
            0x04, 0x0A, 0xF6, 0x02,
            0x00, 0x01,
            0x00, 0x00, 0xFB, 0x00, 0x05,
            0x55, 0x0C, 0x05,
            0xFC, 0x00, 0x00, 0x02,
            0x00, 0x00, 0x00, 0x00, 0xFE,
            0xAB,
        ]

        let payload = [FridgeCommand.query.rawValue] + statusBytes
        guard case let .status(initial, _)? = FrameCodec.decodeNotification(payload) else {
            return XCTFail("Expected decodable status")
        }

        let peripheralID = UUID()
        transport = MockTransport(configuration: MockTransport.Configuration(
            peripheralID: peripheralID,
            isDualZone: true,
            initialStatus: initial
        ))
        connection = FridgeConnection(transport: transport, commandTimeout: .milliseconds(500))

        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        let updated = try await connection.apply { status in
            status.runMode = .eco
        }

        XCTAssertEqual(updated.runMode, .eco)
        XCTAssertEqual(updated.rawPayload[27], 0xAB)
        XCTAssertEqual(transport.currentStatus().rawPayload[27], 0xAB)
    }

    func testReconnectAfterSimulatedDrop() async throws {
        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)

        var statuses: [FridgeStatus] = []
        var states: [ConnectionState] = []

        let eventTask = Task {
            for await event in connection.events {
                switch event {
                case let .status(status):
                    statuses.append(status)
                case let .connectionState(state):
                    states.append(state)
                default:
                    break
                }
            }
        }

        try await waitUntil(timeout: 2) { statuses.count >= 1 }

        transport.simulateDisconnect()
        try await waitUntil(timeout: 2) { states.contains(.disconnected) }

        statuses.removeAll()
        transport.simulateReconnect()

        try await waitUntil(timeout: 2) {
            states.filter { $0 == .connected }.count >= 2 && statuses.count >= 1
        }

        eventTask.cancel()
        XCTAssertGreaterThanOrEqual(states.filter { $0 == .connected }.count, 2)
    }

    func testSetZoneTargetThrowsWhenDisconnectedInFlight() async throws {
        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        // Drop the post-ack confirmation query so the command stays in flight.
        transport.setDropNextResponse(true)

        let setTask = Task {
            try await connection.setZoneTarget(zone: 1, temperature: 8)
        }

        try await Task.sleep(for: .milliseconds(50))
        transport.simulateDisconnect()

        do {
            _ = try await setTask.value
            XCTFail("Expected disconnect error")
        } catch let error as FridgeError {
            XCTAssertEqual(error, .disconnected)
        }
    }

    func testConcurrentSetZoneTargetsReturnCorrectValues() async throws {
        transport = MockTransport(configuration: MockTransport.Configuration(isDualZone: true))
        connection = FridgeConnection(transport: transport, commandTimeout: .milliseconds(500))

        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        async let zone1Result = connection.setZoneTarget(zone: 1, temperature: 8)
        async let zone2Result = connection.setZoneTarget(zone: 2, temperature: -4)

        let (confirmed1, confirmed2) = try await (zone1Result, zone2Result)
        XCTAssertEqual(confirmed1, 8)
        XCTAssertEqual(confirmed2, -4)
        XCTAssertEqual(transport.currentStatus().zone1.targetTemperature, 8)
        XCTAssertEqual(transport.currentStatus().zone2?.targetTemperature, -4)
    }

    func testSetZoneTargetReturnsClampedAckedValue() async throws {
        let minimumTarget: Int8 = -20
        transport = MockTransport(configuration: MockTransport.Configuration(
            minimumZone1Target: minimumTarget
        ))
        connection = FridgeConnection(transport: transport, commandTimeout: .milliseconds(500))

        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        let confirmed = try await connection.setZoneTarget(zone: 1, temperature: -25)
        XCTAssertEqual(confirmed, minimumTarget)
        XCTAssertEqual(transport.currentStatus().zone1.targetTemperature, minimumTarget)
    }

    func testApplyDoesNotRevertPendingZoneTarget() async throws {
        let peripheralID = transport.peripheralID
        await connection.connect(to: peripheralID)
        try await waitForInitialConnection()
        try await drainInitialStatus()

        transport.setDropNextQueryResponse(true)
        let setTask = Task { try await connection.setZoneTarget(zone: 1, temperature: 10) }

        try await Task.sleep(for: .milliseconds(100))

        var staleStatus = transport.currentStatus()
        staleStatus.zone1.targetTemperature = 4
        transport.setQueryStatusOverride(staleStatus)

        let updated = try await connection.apply { status in
            status.runMode = .eco
        }

        XCTAssertEqual(updated.runMode, .eco)
        XCTAssertEqual(updated.zone1.targetTemperature, 10)
        XCTAssertEqual(transport.currentStatus().zone1.targetTemperature, 10)
        XCTAssertEqual(transport.currentStatus().runMode, .eco)

        transport.setQueryStatusOverride(nil)
        _ = try await setTask.value
    }

    func testFragmentedResponsesAreReassembled() async throws {
        transport.setFragmentResponses(true)
        let peripheralID = transport.peripheralID

        var statuses: [FridgeStatus] = []
        let eventTask = Task {
            for await event in connection.events {
                if case let .status(status) = event {
                    statuses.append(status)
                }
            }
        }

        await connection.connect(to: peripheralID)
        try await waitUntil(timeout: 2) { statuses.count >= 1 }

        eventTask.cancel()
        XCTAssertEqual(statuses.first?.zone1.targetTemperature, 4)
    }

    // MARK: - Helpers

    private func waitForInitialConnection() async throws {
        try await waitUntil(timeout: 2) { self.transport.currentStatus().zone1.targetTemperature == 4 }
    }

    private func drainInitialStatus() async throws {
        try await waitUntil(timeout: 2) { true }
        try await Task.sleep(for: .milliseconds(100))
    }

    private func waitUntil(
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.05,
        condition: @escaping () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(Int(pollInterval * 1000)))
        }
        XCTFail("Timed out waiting for condition")
    }
}