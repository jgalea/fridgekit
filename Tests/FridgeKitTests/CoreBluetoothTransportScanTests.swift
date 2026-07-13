import XCTest

final class CoreBluetoothTransportScanTests: XCTestCase {
    func testScanAlwaysUsesUnfilteredDiscovery() throws {
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/FridgeKit/CoreBluetoothTransport.swift")

        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        // Every scanForPeripherals call must be unfiltered: the real WT-0001 unit
        // advertises service 1812, not the 1234 it implements, so a service-filtered
        // scan never sees it. (retrieveConnectedPeripherals is a different API and
        // MUST take the service filter — it matches implemented services, not
        // advertised ones — so it is deliberately not covered by this rule.)
        let scanCalls = source.components(separatedBy: "scanForPeripherals")
        XCTAssertEqual(scanCalls.count, 2, "Expected exactly one beginScan() helper calling scanForPeripherals")

        for call in scanCalls.dropFirst() {
            let arguments = String(call.prefix(120))
            XCTAssertTrue(
                arguments.contains("withServices: nil"),
                "Every scanForPeripherals call must pass withServices: nil, got: \(arguments)"
            )
        }

        let deferredScanRange = source.range(of: "centralManagerDidUpdateState")!
        let deferredHandler = String(source[deferredScanRange.lowerBound...])
        XCTAssertTrue(
            deferredHandler.contains("beginScan()"),
            "Deferred scan on Bluetooth power-on must call beginScan()"
        )
        XCTAssertFalse(
            deferredHandler.contains("scanForPeripherals"),
            "Deferred scan must go through beginScan(), not its own scanForPeripherals call"
        )
    }
}