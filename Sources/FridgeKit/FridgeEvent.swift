import Foundation

public struct FridgeAdvertisement: Equatable, Sendable {
    public var id: UUID
    public var name: String?
    public var rssi: Int?

    public init(id: UUID, name: String? = nil, rssi: Int? = nil) {
        self.id = id
        self.name = name
        self.rssi = rssi
    }
}

public enum ConnectionState: Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting
}

public enum FridgeEvent: Equatable, Sendable {
    case discovered(FridgeAdvertisement)
    case connectionState(ConnectionState)
    case status(FridgeStatus)
    case bindConfirmed
}

public enum FridgeError: Error, Equatable, Sendable {
    case timeout
    case notConnected
    case disconnected
    case invalidZone
    case transport(String)
}

extension FridgeError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .timeout:
            return String(
                localized: "The fridge didn't respond. Keep it powered on and nearby, then try again.",
                bundle: .module
            )
        case .notConnected:
            return String(
                localized: "Not connected to the fridge yet. Wait for it to connect, then try again.",
                bundle: .module
            )
        case .disconnected:
            return String(
                localized: "The fridge disconnected before it could finish.",
                bundle: .module
            )
        case .invalidZone:
            return String(
                localized: "That compartment doesn't exist on this fridge.",
                bundle: .module
            )
        case let .transport(message):
            return message
        }
    }
}