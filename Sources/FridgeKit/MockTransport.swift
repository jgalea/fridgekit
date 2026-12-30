import Foundation

public final class MockTransport: BLETransport, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var peripheralID: UUID
        public var name: String
        public var isDualZone: Bool
        public var initialStatus: FridgeStatus
        public var tempDriftPerQuery: Int8
        public var dropNextResponse: Bool
        public var dropNextQueryResponse: Bool
        public var fragmentResponses: Bool
        public var autoConnect: Bool
        public var minimumZone1Target: Int8?
        public var alternateTempDriftSign: Bool

        public init(
            peripheralID: UUID = UUID(),
            name: String = "Mock Fridge",
            isDualZone: Bool = false,
            initialStatus: FridgeStatus? = nil,
            tempDriftPerQuery: Int8 = 0,
            dropNextResponse: Bool = false,
            dropNextQueryResponse: Bool = false,
            fragmentResponses: Bool = false,
            autoConnect: Bool = true,
            minimumZone1Target: Int8? = nil,
            alternateTempDriftSign: Bool = false
        ) {
            self.peripheralID = peripheralID
            self.name = name
            self.isDualZone = isDualZone
            self.initialStatus = initialStatus ?? MockTransport.defaultStatus(isDualZone: isDualZone)
            self.tempDriftPerQuery = tempDriftPerQuery
            self.dropNextResponse = dropNextResponse
            self.dropNextQueryResponse = dropNextQueryResponse
            self.fragmentResponses = fragmentResponses
            self.autoConnect = autoConnect
            self.minimumZone1Target = minimumZone1Target
            self.alternateTempDriftSign = alternateTempDriftSign
        }
    }

    private let lock = NSLock()
    private var driftSign: Int8 = 1
    private var configuration: Configuration
    private var status: FridgeStatus
    private var isConnected = false
    private var isScanning = false
    private var eventContinuation: AsyncStream<BLETransportEvent>.Continuation?
    private var bufferedEvents: [BLETransportEvent] = []
    private var bound = false
    private var queryStatusOverride: FridgeStatus?

    public var peripheralID: UUID {
        lock.lock()
        defer { lock.unlock() }
        return configuration.peripheralID
    }

    public init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        self.status = configuration.initialStatus
    }

    public var events: AsyncStream<BLETransportEvent> {
        get async {
            AsyncStream { continuation in
                lock.lock()
                eventContinuation = continuation
                let buffered = bufferedEvents
                bufferedEvents = []
                lock.unlock()
                for event in buffered {
                    continuation.yield(event)
                }
            }
        }
    }

    public func startScanning() async {
        lock.lock()
        isScanning = true
        let advertisement = FridgeAdvertisement(
            id: configuration.peripheralID,
            name: configuration.name,
            rssi: -55
        )
        lock.unlock()

        yield(.discovered(advertisement))
    }

    public func stopScanning() async {
        lock.lock()
        isScanning = false
        lock.unlock()
    }

    public func connect(to id: UUID) async throws {
        lock.lock()
        guard id == configuration.peripheralID else {
            lock.unlock()
            throw FridgeError.transport("Unknown peripheral")
        }
        guard configuration.autoConnect else {
            lock.unlock()
            throw FridgeError.transport("Connection refused")
        }
        isConnected = true
        lock.unlock()

        yield(.connectionState(.connecting))
        yield(.connectionState(.connected))
    }

    public func disconnect() async {
        lock.lock()
        isConnected = false
        bound = false
        lock.unlock()

        yield(.connectionState(.disconnected))
    }

    public func write(_ data: [UInt8]) async throws {
        lock.lock()
        guard isConnected else {
            lock.unlock()
            throw FridgeError.notConnected
        }

        let shouldDrop = configuration.dropNextResponse
        if shouldDrop {
            configuration.dropNextResponse = false
        }
        var shouldDropQuery = configuration.dropNextQueryResponse
        if shouldDropQuery {
            configuration.dropNextQueryResponse = false
        }
        let queryOverride = queryStatusOverride
        let shouldFragment = configuration.fragmentResponses
        lock.unlock()

        guard let payload = FrameCodec.extractPayload(data),
              let command = payload.first.flatMap({ FridgeCommand(rawValue: $0) })
        else {
            return
        }

        if shouldDrop {
            return
        }

        if command == .query, shouldDropQuery {
            return
        }

        let response: [UInt8]?
        switch command {
        case .bind:
            bound = true
            response = [FridgeCommand.bind.rawValue, 0x01]
        case .query:
            applyTempDrift()
            let queryStatus = queryOverride ?? status
            response = [FridgeCommand.query.rawValue] + queryStatus.rawPayload
        case .set:
            let incoming = Array(payload.dropFirst())
            if incoming.count < status.rawPayload.count {
                var merged = status.rawPayload
                // The set frame has no temperature or battery bytes, so zone 2 sits
                // four bytes earlier than it does in a status frame.
                for index in incoming.indices.prefix(14) {
                    merged[index] = incoming[index]
                }
                if incoming.count >= 22, merged.count >= 28 {
                    merged.replaceSubrange(18 ..< 26, with: incoming[14 ..< 22])
                }
                if let decoded = FrameCodec.decodeStatusPayload(merged) {
                    status = decoded
                    status.rawPayload = merged
                }
                response = [FridgeCommand.set.rawValue] + status.rawPayload
            } else if let updated = FrameCodec.decodeStatusPayload(incoming) {
                status = updated
                response = [FridgeCommand.set.rawValue] + status.rawPayload
            } else {
                response = nil
            }
        case .reset:
            response = [FridgeCommand.reset.rawValue] + status.rawPayload
        case .setZone1Target:
            guard payload.count >= 2 else { return }
            let requested = Int8(bitPattern: payload[1])
            let temp: Int8
            if let minimum = configuration.minimumZone1Target {
                temp = max(requested, minimum)
            } else {
                temp = requested
            }
            status.zone1.targetTemperature = temp
            patchRawPayloadZoneTarget(zone: 1, temperature: temp)
            response = [FridgeCommand.setZone1Target.rawValue, UInt8(bitPattern: temp)]
        case .setZone2Target:
            guard payload.count >= 2, status.zone2 != nil else { return }
            let temp = Int8(bitPattern: payload[1])
            status.zone2?.targetTemperature = temp
            patchRawPayloadZoneTarget(zone: 2, temperature: temp)
            response = [FridgeCommand.setZone2Target.rawValue, payload[1]]
        }

        guard let response else { return }
        let packet = FrameCodec.makePacket(payload: response)
        emitNotification(packet, fragment: shouldFragment)
    }

    // MARK: - Test controls

    public func simulateDisconnect() {
        lock.lock()
        isConnected = false
        lock.unlock()
        yield(.connectionState(.disconnected))
    }

    public func simulateReconnect() {
        lock.lock()
        isConnected = true
        lock.unlock()
        yield(.connectionState(.reconnecting))
        yield(.connectionState(.connected))
    }

    public func setDropNextResponse(_ drop: Bool) {
        lock.lock()
        configuration.dropNextResponse = drop
        lock.unlock()
    }

    public func setDropNextQueryResponse(_ drop: Bool) {
        lock.lock()
        configuration.dropNextQueryResponse = drop
        lock.unlock()
    }

    public func setQueryStatusOverride(_ status: FridgeStatus?) {
        lock.lock()
        queryStatusOverride = status
        lock.unlock()
    }

    public func setFragmentResponses(_ fragment: Bool) {
        lock.lock()
        configuration.fragmentResponses = fragment
        lock.unlock()
    }

    public func currentStatus() -> FridgeStatus {
        lock.lock()
        defer { lock.unlock() }
        return status
    }

    // MARK: - Private

    private func applyTempDrift() {
        lock.lock()
        defer { lock.unlock() }
        guard configuration.tempDriftPerQuery != 0 else { return }

        var drift = configuration.tempDriftPerQuery
        if configuration.alternateTempDriftSign {
            driftSign = driftSign == 1 ? -1 : 1
            drift &*= driftSign
        }
        status.zone1.currentTemperature &+= drift
        if status.rawPayload.count > 14 {
            status.rawPayload[14] = UInt8(bitPattern: status.zone1.currentTemperature)
        }
        if var zone2 = status.zone2, status.rawPayload.count > 26 {
            zone2.currentTemperature &+= drift
            status.zone2 = zone2
            status.rawPayload[26] = UInt8(bitPattern: zone2.currentTemperature)
        }
    }

    private func patchRawPayloadZoneTarget(zone: Int, temperature: Int8) {
        lock.lock()
        defer { lock.unlock() }
        switch zone {
        case 1 where status.rawPayload.count > 4:
            status.rawPayload[4] = UInt8(bitPattern: temperature)
        case 2 where status.rawPayload.count > 18:
            status.rawPayload[18] = UInt8(bitPattern: temperature)
        default:
            break
        }
    }

    private func yield(_ event: BLETransportEvent) {
        lock.lock()
        if let continuation = eventContinuation {
            lock.unlock()
            continuation.yield(event)
        } else {
            bufferedEvents.append(event)
            lock.unlock()
        }
    }

    private func emitNotification(_ packet: [UInt8], fragment: Bool) {
        if fragment, packet.count > 4 {
            let split = packet.count / 2
            yield(.notification(Array(packet.prefix(split))))
            yield(.notification(Array(packet.dropFirst(split))))
        } else {
            yield(.notification(packet))
        }
    }

    static func defaultStatus(isDualZone: Bool) -> FridgeStatus {
        let zone1 = ZoneStatus(
            targetTemperature: 4,
            hysteresis: 2,
            tempCompHot: 0,
            tempCompMid: 0,
            tempCompCold: -5,
            tempCompHalt: 0,
            currentTemperature: 5
        )

        var rawPayload: [UInt8] = [
            0x00, 0x01, 0x00, 0x01,
            0x04, 0x0A, 0xF6, 0x02,
            0x00, 0x01,
            0x00, 0x00, 0xFB, 0x00, 0x05,
            0x55, 0x0C, 0x05,
        ]

        var zone2: ZoneStatus?
        if isDualZone {
            zone2 = ZoneStatus(
                targetTemperature: -4,
                hysteresis: 2,
                tempCompHot: 0,
                tempCompMid: 0,
                tempCompCold: 0,
                tempCompHalt: 0,
                currentTemperature: -2
            )
            rawPayload.append(contentsOf: [
                0xFC, 0x00, 0x00, 0x02,
                0x00, 0x00, 0x00, 0x00, 0xFE,
                0x00, 0x00, 0x00,
            ])
        }

        return FridgeStatus(
            controlsLocked: false,
            poweredOn: true,
            runMode: .max,
            batterySaver: .mid,
            maxSelectableTemp: 10,
            minSelectableTemp: -10,
            startDelayMinutes: 0,
            temperatureUnit: .fahrenheit,
            batteryChargePercent: 85,
            batteryVoltage: 12.5,
            zone1: zone1,
            zone2: zone2,
            rawPayload: rawPayload
        )
    }

    /// Single-zone status modeled on Jean's WT-0001 hardware probe (2026-07-13).
    public static func singleZoneHardwareStatus() -> FridgeStatus {
        let zone1 = ZoneStatus(
            targetTemperature: -3,
            hysteresis: 2,
            tempCompHot: 0,
            tempCompMid: 0,
            tempCompCold: 0,
            tempCompHalt: 0,
            currentTemperature: -4
        )
        let rawPayload: [UInt8] = [
            0x00, 0x01, 0x00, 0x00,
            0xFD, 0x14, 0xEC, 0x02,
            0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0xFC,
            0x64, 0x0E, 0x04,
        ]
        return FridgeStatus(
            controlsLocked: false,
            poweredOn: true,
            runMode: .max,
            batterySaver: .low,
            maxSelectableTemp: 20,
            minSelectableTemp: -20,
            startDelayMinutes: 0,
            temperatureUnit: .celsius,
            batteryChargePercent: 100,
            batteryVoltage: 14.4,
            zone1: zone1,
            zone2: nil,
            rawPayload: rawPayload
        )
    }
}