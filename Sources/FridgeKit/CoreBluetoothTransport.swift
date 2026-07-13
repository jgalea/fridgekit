#if canImport(CoreBluetooth)
import CoreBluetooth
import Foundation
import os

public final class CoreBluetoothTransport: NSObject, BLETransport, @unchecked Sendable {
    public static let serviceUUID = CBUUID(string: "00001234-0000-1000-8000-00805f9b34fb")
    public static let commandUUID = CBUUID(string: "00001235-0000-1000-8000-00805f9b34fb")
    public static let notifyUUID = CBUUID(string: "00001236-0000-1000-8000-00805f9b34fb")
    /// Consumers pass their own: CoreBluetooth scopes state restoration per app.
    public static let defaultRestorationIdentifier = "dev.fridgekit.central"

    static let log = Logger(subsystem: "dev.fridgekit", category: "ble")
    private let lock = NSLock()
    private var centralManager: CBCentralManager!
    private var eventContinuation: AsyncStream<BLETransportEvent>.Continuation?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var commandCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var targetPeripheralID: UUID?
    private var shouldReconnect = false
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var isScanning = false

    private let restorationIdentifier: String

    public init(restorationIdentifier: String = CoreBluetoothTransport.defaultRestorationIdentifier) {
        self.restorationIdentifier = restorationIdentifier
        super.init()
        // The delegate must be attached at construction: a central created with a
        // restore identifier is validated for willRestoreState: right here, and a
        // nil delegate makes CoreBluetooth throw before the next line can run.
        #if os(iOS)
        centralManager = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [CBCentralManagerOptionRestoreIdentifierKey: restorationIdentifier]
        )
        #else
        centralManager = CBCentralManager(delegate: self, queue: nil)
        #endif
    }

    public var events: AsyncStream<BLETransportEvent> {
        get async {
            AsyncStream { continuation in
                lock.lock()
                eventContinuation = continuation
                lock.unlock()
            }
        }
    }

    public func startScanning() async {
        lock.lock()
        isScanning = true
        lock.unlock()

        guard centralManager.state == .poweredOn else { return }
        beginScan()
    }

    /// Unfiltered scan — real WT-0001 units advertise 1812, not the 1234 they implement.
    private func beginScan() {
        // A fridge iOS is already connected to (the system keeps BLE links alive
        // across app launches) stops advertising, so scanning alone never finds it.
        // Surface those first, then scan for advertising ones.
        emitAlreadyConnectedPeripherals()

        centralManager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    private func emitAlreadyConnectedPeripherals() {
        let connected = centralManager.retrieveConnectedPeripherals(withServices: [Self.serviceUUID])
        guard !connected.isEmpty else { return }

        Self.log.notice("found \(connected.count, privacy: .public) already-connected fridge(s) held by the system")
        for peripheral in connected {
            lock.lock()
            discoveredPeripherals[peripheral.identifier] = peripheral
            peripheral.delegate = self
            lock.unlock()

            emit(.discovered(FridgeAdvertisement(
                id: peripheral.identifier,
                name: peripheral.name,
                rssi: nil
            )))
        }
    }

    public func stopScanning() async {
        lock.lock()
        isScanning = false
        lock.unlock()
        centralManager.stopScan()
    }

    public func connect(to id: UUID) async throws {
        lock.lock()
        targetPeripheralID = id
        shouldReconnect = true
        reconnectAttempt = 0
        reconnectTask?.cancel()
        reconnectTask = nil

        if discoveredPeripherals[id] == nil {
            let retrieved = centralManager.retrievePeripherals(withIdentifiers: [id])
            for peripheral in retrieved {
                discoveredPeripherals[peripheral.identifier] = peripheral
                peripheral.delegate = self
            }
        }

        guard let peripheral = discoveredPeripherals[id] else {
            lock.unlock()
            throw FridgeError.transport("Peripheral not discovered")
        }
        connectedPeripheral = peripheral
        let continuation = eventContinuation
        lock.unlock()

        continuation?.yield(.connectionState(.connecting))
        centralManager.connect(peripheral, options: nil)
    }

    public func disconnect() async {
        lock.lock()
        shouldReconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil
        let peripheral = connectedPeripheral
        connectedPeripheral = nil
        commandCharacteristic = nil
        notifyCharacteristic = nil
        targetPeripheralID = nil
        let continuation = eventContinuation
        lock.unlock()

        if let peripheral {
            centralManager.cancelPeripheralConnection(peripheral)
        }
        continuation?.yield(.connectionState(.disconnected))
    }

    public func write(_ data: [UInt8]) async throws {
        lock.lock()
        guard let peripheral = connectedPeripheral,
              let characteristic = commandCharacteristic
        else {
            lock.unlock()
            throw FridgeError.notConnected
        }
        lock.unlock()

        Self.log.notice("write \(data.map { String(format: "%02x", $0) }.joined(separator: " "), privacy: .public)")
        let payload = Data(data)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            pendingWriteContinuation = continuation
            lock.unlock()
            peripheral.writeValue(payload, for: characteristic, type: .withResponse)
        }
    }

    private var pendingWriteContinuation: CheckedContinuation<Void, Error>?

    private func emit(_ event: BLETransportEvent) {
        lock.lock()
        let continuation = eventContinuation
        lock.unlock()
        continuation?.yield(event)
    }

    private func scheduleReconnect() {
        lock.lock()
        guard shouldReconnect, let targetID = targetPeripheralID else {
            lock.unlock()
            return
        }
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        let peripheral = discoveredPeripherals[targetID]
        lock.unlock()

        emit(.connectionState(.reconnecting))

        let delaySeconds = min(pow(2.0, Double(attempt - 1)), 60.0)
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self else { return }
            self.lock.lock()
            let shouldStillReconnect = self.shouldReconnect
            let peripheralToConnect = peripheral ?? self.discoveredPeripherals[targetID]
            self.lock.unlock()
            guard shouldStillReconnect, let peripheralToConnect else { return }
            self.centralManager.connect(peripheralToConnect, options: nil)
        }
    }
}

extension CoreBluetoothTransport: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        lock.lock()
        let scanning = isScanning
        lock.unlock()

        if central.state == .poweredOn, scanning {
            beginScan()
        }
    }

    #if os(iOS)
    public func centralManager(
        _ central: CBCentralManager,
        willRestoreState dict: [String: Any]
    ) {
        if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            lock.lock()
            for peripheral in peripherals {
                discoveredPeripherals[peripheral.identifier] = peripheral
                peripheral.delegate = self
                if peripheral.state == .connected {
                    connectedPeripheral = peripheral
                    shouldReconnect = true
                    targetPeripheralID = peripheral.identifier
                }
            }
            lock.unlock()
        }
    }
    #endif

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let advertisedServices = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        guard FridgeIdentification.isLikelyFridge(
            name: name,
            advertisesFridgeService: advertisedServices.contains(Self.serviceUUID)
        ) else { return }

        lock.lock()
        discoveredPeripherals[peripheral.identifier] = peripheral
        peripheral.delegate = self
        lock.unlock()

        emit(.discovered(FridgeAdvertisement(
            id: peripheral.identifier,
            name: name,
            rssi: RSSI.intValue
        )))
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        lock.lock()
        connectedPeripheral = peripheral
        reconnectAttempt = 0
        lock.unlock()

        Self.log.notice("didConnect \(peripheral.identifier.uuidString, privacy: .public); discovering services")
        peripheral.discoverServices([Self.serviceUUID])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Self.log.error("didFailToConnect: \(error?.localizedDescription ?? "unknown", privacy: .public)")
        scheduleReconnect()
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        lock.lock()
        commandCharacteristic = nil
        notifyCharacteristic = nil
        if connectedPeripheral?.identifier == peripheral.identifier {
            connectedPeripheral = nil
        }
        let shouldAttemptReconnect = shouldReconnect
        lock.unlock()

        Self.log.error("didDisconnect: \(error?.localizedDescription ?? "clean", privacy: .public)")
        emit(.connectionState(.disconnected))

        if shouldAttemptReconnect {
            scheduleReconnect()
        }
    }
}

extension CoreBluetoothTransport: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else {
            emit(.connectionState(.disconnected))
            return
        }

        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            Self.log.error("service 1234 NOT found; services: \(peripheral.services?.map(\.uuid.uuidString).joined(separator: ",") ?? "none", privacy: .public)")
            emit(.connectionState(.disconnected))
            return
        }

        Self.log.notice("found service 1234; discovering characteristics")
        peripheral.discoverCharacteristics([Self.commandUUID, Self.notifyUUID], for: service)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard error == nil else {
            emit(.connectionState(.disconnected))
            return
        }

        lock.lock()
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case Self.commandUUID:
                commandCharacteristic = characteristic
            case Self.notifyUUID:
                notifyCharacteristic = characteristic
            default:
                break
            }
        }

        let command = commandCharacteristic
        let notify = notifyCharacteristic
        lock.unlock()

        guard command != nil, let notify else {
            Self.log.error("required characteristics missing; found: \(service.characteristics?.map(\.uuid.uuidString).joined(separator: ",") ?? "none", privacy: .public)")
            emit(.connectionState(.disconnected))
            return
        }

        // Do NOT report connected yet. Subscribing is asynchronous, and anything we
        // write before iOS confirms the subscription gets its reply dropped on the
        // floor — the fridge beeps, answers, and we never hear it. Wait for
        // didUpdateNotificationStateFor.
        Self.log.notice("characteristics ready (cmd+notify); subscribing")
        peripheral.setNotifyValue(true, for: notify)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic.uuid == Self.notifyUUID else { return }

        if let error {
            Self.log.error("notify subscription failed: \(error.localizedDescription, privacy: .public)")
            emit(.connectionState(.disconnected))
            return
        }

        guard characteristic.isNotifying else {
            Self.log.error("notify subscription ended unexpectedly")
            emit(.connectionState(.disconnected))
            return
        }

        Self.log.notice("subscribed to notifications; reporting CONNECTED")
        emit(.connectionState(.connected))
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil,
              characteristic.uuid == Self.notifyUUID,
              let data = characteristic.value
        else {
            return
        }

        emit(.notification(Array(data)))
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        lock.lock()
        let continuation = pendingWriteContinuation
        pendingWriteContinuation = nil
        lock.unlock()

        if let error {
            continuation?.resume(throwing: FridgeError.transport(error.localizedDescription))
        } else {
            continuation?.resume()
        }
    }
}
#endif