import Foundation

public enum BLETransportEvent: Sendable {
    case discovered(FridgeAdvertisement)
    case connectionState(ConnectionState)
    case notification([UInt8])
}

public protocol BLETransport: Sendable {
    var events: AsyncStream<BLETransportEvent> { get async }

    func startScanning() async
    func stopScanning() async
    func connect(to id: UUID) async throws
    func disconnect() async
    func write(_ data: [UInt8]) async throws
}