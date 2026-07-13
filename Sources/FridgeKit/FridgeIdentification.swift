import Foundation

/// Decides whether an advertising BLE peripheral is worth showing as a fridge.
///
/// Alpicool-family fridges do not advertise the 1234 service they actually
/// implement (a real Vevor WT-0001 advertises 1812), so a service-filtered scan
/// finds nothing. Scanning is unfiltered and candidates are matched by the names
/// these controllers ship with; the 1234 service is verified on connect.
public enum FridgeIdentification {
    public static let namePrefixes = [
        "WT-",       // WT-0001, the common Alpicool/Vevor controller
        "ALPICOOL",
        "VEVOR",
        "AK-",
        "A1-",
        "K25",
        "BRASS",
        "FRIDGE",
        "CAR-FRIDGE",
    ]

    public static func isLikelyFridge(name: String?, advertisesFridgeService: Bool) -> Bool {
        if advertisesFridgeService { return true }
        guard let name else { return false }
        let upper = name.uppercased()
        return namePrefixes.contains { upper.hasPrefix($0) }
    }
}
