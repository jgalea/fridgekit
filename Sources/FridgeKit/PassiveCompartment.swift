import Foundation

/// Estimates the passive fridge compartment temperature for NLD-series units
/// (one settable freezer zone, one passive fridge compartment with no sensor).
///
/// Reference table from the VEVOR NLD manual at 25 °C ambient (all values °C).
public enum PassiveCompartment {
    private static let referencePoints: [(target: Double, passive: Double)] = [
        (-20, 4),
        (-18, 5),
        (-8, 10),
        (5, 15),
    ]

    /// Linear interpolation between manual reference points; clamped outside the table.
    /// Result is never below 0 °C — the manual guarantees the passive compartment stays above freezing.
    public static func estimatedTemperature(forTarget target: Int8, unit: TemperatureUnit = .celsius) -> Double {
        let targetCelsius: Double
        switch unit {
        case .celsius:
            targetCelsius = Double(target)
        case .fahrenheit:
            targetCelsius = (Double(target) - 32.0) * 5.0 / 9.0
        }
        return estimatedTemperatureCelsius(target: targetCelsius)
    }

    private static func estimatedTemperatureCelsius(target: Double) -> Double {
        let points = referencePoints
        guard let first = points.first, let last = points.last else { return 0 }

        if target <= first.target {
            return max(0, first.passive)
        }
        if target >= last.target {
            return max(0, last.passive)
        }

        for index in 0 ..< points.count - 1 {
            let lower = points[index]
            let upper = points[index + 1]
            if target >= lower.target, target <= upper.target {
                let span = upper.target - lower.target
                guard span > 0 else { return max(0, lower.passive) }
                let fraction = (target - lower.target) / span
                let estimate = lower.passive + fraction * (upper.passive - lower.passive)
                return max(0, estimate)
            }
        }

        return max(0, last.passive)
    }
}