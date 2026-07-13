public enum FridgeCommand: UInt8, Sendable {
    case bind = 0
    case query = 1
    case set = 2
    case reset = 4
    case setZone1Target = 5
    case setZone2Target = 6
}

public enum RunMode: UInt8, Equatable, Sendable {
    case max = 0
    case eco = 1
}

public enum BatterySaver: UInt8, Equatable, Sendable {
    case low = 0
    case mid = 1
    case high = 2
}

public enum TemperatureUnit: UInt8, Equatable, Sendable {
    case celsius = 0
    case fahrenheit = 1
}