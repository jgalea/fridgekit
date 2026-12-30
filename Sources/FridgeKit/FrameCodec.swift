public enum FrameCodec {
    public static func makePacket(payload: [UInt8]) -> [UInt8] {
        var packet = FrameHeader.preamble
        packet.append(UInt8(payload.count + 2))
        packet.append(contentsOf: payload)
        let checksum = checksum16(for: packet)
        packet.append(UInt8((checksum >> 8) & 0xFF))
        packet.append(UInt8(checksum & 0xFF))
        return packet
    }

    public static func extractPayload(_ packet: [UInt8]) -> [UInt8]? {
        guard packet.count > 2 else { return nil }
        guard packet[0] == FrameHeader.preamble[0], packet[1] == FrameHeader.preamble[1] else { return nil }

        let packetLength = Int(packet[2])
        guard packetLength == packet.count - 3 else { return nil }

        let expectedChecksum = checksum16(for: Array(packet.dropLast(2)))
        let receivedChecksum = (Int(packet[packet.count - 2]) << 8) | Int(packet[packet.count - 1])
        guard receivedChecksum == expectedChecksum || receivedChecksum == expectedChecksum * 2 else {
            return nil
        }

        return Array(packet[3 ..< packet.count - 2])
    }

    public static func encodeBind() -> [UInt8] {
        makePacket(payload: [FridgeCommand.bind.rawValue])
    }

    public static func encodeQuery() -> [UInt8] {
        makePacket(payload: [FridgeCommand.query.rawValue])
    }

    public static func encodeReset() -> [UInt8] {
        makePacket(payload: [FridgeCommand.reset.rawValue])
    }

    public static func encodeSetZoneTarget(zone: Int, temperature: Int8) -> [UInt8] {
        let command: FridgeCommand
        switch zone {
        case 1:
            command = .setZone1Target
        case 2:
            command = .setZone2Target
        default:
            return []
        }
        return makePacket(payload: [command.rawValue, UInt8(bitPattern: temperature)])
    }

    public static func encodeSet(_ status: FridgeStatus) -> [UInt8] {
        var payload: [UInt8] = [FridgeCommand.set.rawValue]
        payload.append(status.controlsLocked ? 1 : 0)
        payload.append(status.poweredOn ? 1 : 0)
        payload.append(status.runMode.rawValue)
        payload.append(status.batterySaver.rawValue)
        payload.append(UInt8(bitPattern: status.zone1.targetTemperature))
        payload.append(UInt8(bitPattern: status.maxSelectableTemp))
        payload.append(UInt8(bitPattern: status.minSelectableTemp))
        payload.append(UInt8(bitPattern: status.zone1.hysteresis))
        payload.append(status.startDelayMinutes)
        payload.append(status.temperatureUnit.rawValue)
        payload.append(UInt8(bitPattern: status.zone1.tempCompHot))
        payload.append(UInt8(bitPattern: status.zone1.tempCompMid))
        payload.append(UInt8(bitPattern: status.zone1.tempCompCold))
        payload.append(UInt8(bitPattern: status.zone1.tempCompHalt))

        // Boards that report a zone 2 block expect one back, fitted or not.
        if let zone2 = status.zone2 ?? zone2Block(in: status.rawPayload) {
            payload.append(UInt8(bitPattern: zone2.targetTemperature))
            payload.append(contentsOf: [0, 0])
            payload.append(UInt8(bitPattern: zone2.hysteresis))
            payload.append(UInt8(bitPattern: zone2.tempCompHot))
            payload.append(UInt8(bitPattern: zone2.tempCompMid))
            payload.append(UInt8(bitPattern: zone2.tempCompCold))
            payload.append(UInt8(bitPattern: zone2.tempCompHalt))
            payload.append(contentsOf: [0, 0, 0])
        }

        return makePacket(payload: payload)
    }

    public static func decodeNotification(_ payload: [UInt8]) -> FridgeNotification? {
        guard let command = payload.first.flatMap({ FridgeCommand(rawValue: $0) }) else {
            return nil
        }

        switch command {
        case .bind:
            guard payload.count >= 2 else { return nil }
            return .bind(payload[1])
        case .query, .set, .reset:
            guard let status = decodeStatusPayload(Array(payload.dropFirst())) else { return nil }
            return .status(status, echoOf: command)
        case .setZone1Target:
            guard payload.count >= 2 else { return nil }
            return .zoneTargetAck(zone: 1, temp: Int8(bitPattern: payload[1]))
        case .setZone2Target:
            guard payload.count >= 2 else { return nil }
            return .zoneTargetAck(zone: 2, temp: Int8(bitPattern: payload[1]))
        }
    }

    static func decodeStatusPayload(_ data: [UInt8]) -> FridgeStatus? {
        guard data.count >= 18 else { return nil }

        let controlsLocked = data[0] != 0
        let poweredOn = data[1] != 0
        let runMode = RunMode(rawValue: data[2]) ?? .max
        let batterySaver = BatterySaver(rawValue: data[3]) ?? .low
        let maxSelectableTemp = Int8(bitPattern: data[5])
        let minSelectableTemp = Int8(bitPattern: data[6])
        let startDelayMinutes = data[8]
        let temperatureUnit = TemperatureUnit(rawValue: data[9]) ?? .celsius
        let batteryChargePercent = data[15]
        let batteryVoltage = Double(data[16]) + Double(data[17]) / 10.0

        let zone1 = decodeZone1(from: data)
        let zone2 = zone2Block(in: data).flatMap { $0.currentTemperature == noSensorReading ? nil : $0 }

        return FridgeStatus(
            controlsLocked: controlsLocked,
            poweredOn: poweredOn,
            runMode: runMode,
            batterySaver: batterySaver,
            maxSelectableTemp: maxSelectableTemp,
            minSelectableTemp: minSelectableTemp,
            startDelayMinutes: startDelayMinutes,
            temperatureUnit: temperatureUnit,
            batteryChargePercent: batteryChargePercent,
            batteryVoltage: batteryVoltage,
            zone1: zone1,
            zone2: zone2,
            rawPayload: data
        )
    }

    private static func decodeZone1(from data: [UInt8]) -> ZoneStatus {
        ZoneStatus(
            targetTemperature: Int8(bitPattern: data[4]),
            hysteresis: Int8(bitPattern: data[7]),
            tempCompHot: Int8(bitPattern: data[10]),
            tempCompMid: Int8(bitPattern: data[11]),
            tempCompCold: Int8(bitPattern: data[12]),
            tempCompHalt: Int8(bitPattern: data[13]),
            currentTemperature: Int8(bitPattern: data[14])
        )
    }

    /// Some single-zone fridges (Alpicool C15) run the dual-zone board and send a
    /// zone 2 block anyway. With no sensor wired up, its temperature reads 0x80.
    private static let noSensorReading = Int8.min

    private static func zone2Block(in data: [UInt8]) -> ZoneStatus? {
        guard data.count >= 28 else { return nil }
        return ZoneStatus(
            targetTemperature: Int8(bitPattern: data[18]),
            hysteresis: Int8(bitPattern: data[21]),
            tempCompHot: Int8(bitPattern: data[22]),
            tempCompMid: Int8(bitPattern: data[23]),
            tempCompCold: Int8(bitPattern: data[24]),
            tempCompHalt: Int8(bitPattern: data[25]),
            currentTemperature: Int8(bitPattern: data[26])
        )
    }

    private static func checksum16(for bytes: [UInt8]) -> Int {
        bytes.reduce(0) { $0 + Int($1) } & 0xFFFF
    }
}

public final class FrameReassembler {
    private var buffer: [UInt8] = []

    public init() {}

    public func feed(_ chunk: [UInt8]) -> [[UInt8]] {
        buffer.append(contentsOf: chunk)
        if buffer.count > 512 {
            buffer.removeAll(keepingCapacity: true)
        }

        var packets: [[UInt8]] = []
        var iterations = 0

        while iterations < 256 {
            iterations += 1
            guard let headerIndex = buffer.firstIndex(of: FrameHeader.preamble[0]) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }

            if headerIndex > 0 {
                buffer.removeFirst(headerIndex)
            }

            guard buffer.count >= 2 else { break }

            if buffer[1] != FrameHeader.preamble[1] {
                buffer.removeFirst(1)
                continue
            }

            guard buffer.count >= 3 else { break }

            let packetLength = Int(buffer[2])
            let totalLength = packetLength + 3
            guard totalLength >= 5 else {
                buffer.removeFirst(1)
                continue
            }

            guard buffer.count >= totalLength else { break }

            let packet = Array(buffer.prefix(totalLength))
            buffer.removeFirst(totalLength)

            if FrameCodec.extractPayload(packet) != nil {
                packets.append(packet)
            }
        }

        return packets
    }
}