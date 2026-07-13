public struct ZoneStatus: Equatable, Sendable {
    public var targetTemperature: Int8
    public var hysteresis: Int8
    public var tempCompHot: Int8
    public var tempCompMid: Int8
    public var tempCompCold: Int8
    public var tempCompHalt: Int8
    public var currentTemperature: Int8

    public init(
        targetTemperature: Int8,
        hysteresis: Int8,
        tempCompHot: Int8,
        tempCompMid: Int8,
        tempCompCold: Int8,
        tempCompHalt: Int8,
        currentTemperature: Int8
    ) {
        self.targetTemperature = targetTemperature
        self.hysteresis = hysteresis
        self.tempCompHot = tempCompHot
        self.tempCompMid = tempCompMid
        self.tempCompCold = tempCompCold
        self.tempCompHalt = tempCompHalt
        self.currentTemperature = currentTemperature
    }
}

public struct FridgeStatus: Equatable, Sendable {
    public var controlsLocked: Bool
    public var poweredOn: Bool
    public var runMode: RunMode
    public var batterySaver: BatterySaver
    public var maxSelectableTemp: Int8
    public var minSelectableTemp: Int8
    public var startDelayMinutes: UInt8
    public var temperatureUnit: TemperatureUnit
    public var batteryChargePercent: UInt8
    public var batteryVoltage: Double
    public var zone1: ZoneStatus
    public var zone2: ZoneStatus?
    public var rawPayload: [UInt8]

    public init(
        controlsLocked: Bool,
        poweredOn: Bool,
        runMode: RunMode,
        batterySaver: BatterySaver,
        maxSelectableTemp: Int8,
        minSelectableTemp: Int8,
        startDelayMinutes: UInt8,
        temperatureUnit: TemperatureUnit,
        batteryChargePercent: UInt8,
        batteryVoltage: Double,
        zone1: ZoneStatus,
        zone2: ZoneStatus?,
        rawPayload: [UInt8]
    ) {
        self.controlsLocked = controlsLocked
        self.poweredOn = poweredOn
        self.runMode = runMode
        self.batterySaver = batterySaver
        self.maxSelectableTemp = maxSelectableTemp
        self.minSelectableTemp = minSelectableTemp
        self.startDelayMinutes = startDelayMinutes
        self.temperatureUnit = temperatureUnit
        self.batteryChargePercent = batteryChargePercent
        self.batteryVoltage = batteryVoltage
        self.zone1 = zone1
        self.zone2 = zone2
        self.rawPayload = rawPayload
    }
}