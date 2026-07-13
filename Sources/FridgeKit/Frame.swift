public enum FridgeNotification: Equatable, Sendable {
    case bind(UInt8)
    case status(FridgeStatus, echoOf: FridgeCommand)
    case zoneTargetAck(zone: Int, temp: Int8)
}

enum FrameHeader {
    static let preamble: [UInt8] = [0xFE, 0xFE]
}