import Foundation

public enum LocaleDefaults {
    /// US customary measurement locales prefer Fahrenheit; metric locales prefer Celsius.
    public static func preferredUnit(for locale: Locale = .current) -> TemperatureUnit {
        locale.measurementSystem == .us ? .fahrenheit : .celsius
    }
}