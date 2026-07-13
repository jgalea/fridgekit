import CoreBluetooth
import Foundation
import FridgeKit

// frostprobe — proves FridgeKit talks to a real fridge.
//
//   swift run frostprobe scan            list every BLE peripheral, flag Alpicool-service ones
//   swift run frostprobe probe <uuid>    connect, bind, query; dump raw frames + decoded state

let serviceUUID = CBUUID(string: "00001234-0000-1000-8000-00805f9b34fb")
let commandUUID = CBUUID(string: "00001235-0000-1000-8000-00805f9b34fb")
let notifyUUID = CBUUID(string: "00001236-0000-1000-8000-00805f9b34fb")

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
}

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    enum Mode {
        case scan
        case probe(UUID)
    }

    let mode: Mode
    var central: CBCentralManager!
    var target: CBPeripheral?
    var command: CBCharacteristic?
    var seen: [UUID: String] = [:]
    let reassembler = FrameReassembler()
    var queriedAt: Date?

    init(mode: Mode) {
        self.mode = mode
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        switch manager.state {
        case .poweredOn:
            switch mode {
            case .scan:
                print("Scanning 10s for BLE peripherals (unfiltered)...\n")
                manager.scanForPeripherals(withServices: nil, options: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.finishScan() }
            case let .probe(id):
                print("Looking for \(id)...")
                if let known = manager.retrievePeripherals(withIdentifiers: [id]).first {
                    connect(known)
                } else {
                    manager.scanForPeripherals(withServices: nil, options: nil)
                }
            }
        case .unauthorized:
            print("Bluetooth permission denied for this terminal. Grant it in System Settings > Privacy & Security > Bluetooth.")
            exit(2)
        case .poweredOff:
            print("Bluetooth is off.")
            exit(2)
        default:
            break
        }
    }

    func connect(_ peripheral: CBPeripheral) {
        central.stopScan()
        target = peripheral
        peripheral.delegate = self
        print("Connecting to \(peripheral.name ?? "unnamed") (\(peripheral.identifier))...")
        central.connect(peripheral, options: nil)
    }

    func centralManager(
        _ manager: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let isFridge = services.contains(serviceUUID)

        switch mode {
        case .scan:
            guard seen[peripheral.identifier] == nil else { return }
            let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "(unnamed)"
            seen[peripheral.identifier] = name
            let marker = isFridge ? "  <-- ALPICOOL SERVICE 1234 ADVERTISED" : ""
            let svc = services.isEmpty ? "" : "  services: \(services.map(\.uuidString).joined(separator: ","))"
            print("\(peripheral.identifier)  rssi \(RSSI)  \(name)\(svc)\(marker)")
        case let .probe(id):
            if peripheral.identifier == id { connect(peripheral) }
        }
    }

    func finishScan() {
        central.stopScan()
        print("\nFound \(seen.count) peripherals.")
        print("Look for your fridge by name, then run: swift run frostprobe probe <uuid>")
        exit(0)
    }

    func centralManager(_ manager: CBCentralManager, didConnect peripheral: CBPeripheral) {
        print("Connected. Discovering services...")
        peripheral.discoverServices([serviceUUID])
    }

    func centralManager(
        _ manager: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        print("Connect failed: \(error?.localizedDescription ?? "unknown")")
        exit(3)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceUUID }) else {
            print("FAIL: Alpicool service 1234 not found on this peripheral. Services: \(peripheral.services?.map(\.uuid.uuidString) ?? [])")
            exit(4)
        }
        print("Found service 1234. Discovering characteristics...")
        peripheral.discoverCharacteristics([commandUUID, notifyUUID], for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let chars = service.characteristics ?? []
        guard let cmd = chars.first(where: { $0.uuid == commandUUID }),
              let notify = chars.first(where: { $0.uuid == notifyUUID })
        else {
            print("FAIL: expected characteristics 1235/1236 missing. Found: \(chars.map(\.uuid.uuidString))")
            exit(5)
        }
        command = cmd
        print("Found characteristics 1235 (write) + 1236 (notify). Subscribing...")
        peripheral.setNotifyValue(true, for: notify)

        let bind = FrameCodec.encodeBind()
        print("\n--> BIND   \(hex(bind))")
        peripheral.writeValue(Data(bind), for: cmd, type: .withResponse)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            let query = FrameCodec.encodeQuery()
            print("--> QUERY  \(hex(query))")
            self.queriedAt = Date()
            peripheral.writeValue(Data(query), for: cmd, type: .withResponse)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
            print("\nTimed out waiting for a decodable status frame.")
            exit(6)
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let value = characteristic.value else { return }
        let bytes = [UInt8](value)
        print("<-- RAW    \(hex(bytes))")

        for packet in reassembler.feed(bytes) {
            guard let payload = FrameCodec.extractPayload(packet) else {
                print("    (frame failed checksum/length validation)")
                continue
            }
            guard let notification = FrameCodec.decodeNotification(payload) else {
                print("    (payload not decodable: \(hex(payload)))")
                continue
            }
            report(notification)
        }
    }

    func report(_ notification: FridgeNotification) {
        switch notification {
        case let .bind(value):
            print("    BIND ACK (\(value))")
        case let .zoneTargetAck(zone, temp):
            print("    ZONE \(zone) TARGET ACK: \(temp)")
        case let .status(status, echoOf: command):
            let unit = status.temperatureUnit == .celsius ? "C" : "F"
            print("""

            ===== DECODED STATUS (echo of \(command)) =====
            Powered on........ \(status.poweredOn)
            Controls locked... \(status.controlsLocked)
            Run mode.......... \(status.runMode)
            Battery saver..... \(status.batterySaver)
            Temperature unit.. \(unit)
            Battery........... \(String(format: "%.1f", status.batteryVoltage)) V, \(status.batteryChargePercent)%
            Selectable range.. \(status.minSelectableTemp)...\(status.maxSelectableTemp) \(unit)
            Zone 1 (fridge)... now \(status.zone1.currentTemperature)\(unit), target \(status.zone1.targetTemperature)\(unit)
            Zone 2 (freezer).. \(status.zone2.map { "now \($0.currentTemperature)\(unit), target \($0.targetTemperature)\(unit)" } ?? "not present (single-zone unit)")
            Payload bytes..... \(status.rawPayload.count)
            Raw payload....... \(hex(status.rawPayload))
            ==============================================

            PROOF: FridgeKit connected to the real fridge, exchanged frames, and decoded them.
            """)
            exit(0)
        }
    }
}

let args = CommandLine.arguments.dropFirst()
let probe: Probe

switch args.first {
case "probe":
    guard let raw = args.dropFirst().first, let id = UUID(uuidString: raw) else {
        print("usage: frostprobe probe <peripheral-uuid>")
        exit(1)
    }
    probe = Probe(mode: .probe(id))
default:
    probe = Probe(mode: .scan)
}

RunLoop.main.run()
