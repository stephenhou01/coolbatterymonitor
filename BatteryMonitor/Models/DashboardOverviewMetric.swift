enum DashboardOverviewMetric: String, CaseIterable, Identifiable, Hashable {
    case currentPower
    case adapterPower
    case adapterOutputPower
    case chargingPower
    case dischargePower
    case chargingCurrent
    case timeToFull
    case dischargeCurrent
    case batteryLevel
    case dischargeRate
    case temperature
    case cycles
    case health
    case batteryVoltage
    case inputVoltage
    case inputCurrent
    case averagePower1m
    case averagePower5m
    case averagePower10m
    case averagePower30m

    var id: Self { self }

    /// The averaging window a card describes, for the four accumulator-derived
    /// average-power cards. `nil` for every instantaneous metric.
    var averageWindow: SystemLoadAverageWindow? {
        switch self {
        case .averagePower1m: return .oneMinute
        case .averagePower5m: return .fiveMinutes
        case .averagePower10m: return .tenMinutes
        case .averagePower30m: return .thirtyMinutes
        default: return nil
        }
    }
}

/// Physical/semantic ownership is fixed. Users can reorder metrics only inside
/// one group, so a charger reading can never be dragged into the battery or
/// computer sections.
enum DashboardOverviewMetricGroup: String, CaseIterable, Identifiable, Hashable {
    case batteryBasic
    case batteryDischarge
    case batteryCharging
    case charger
    case computer

    var id: Self { self }

    var defaultMetrics: [DashboardOverviewMetric] {
        switch self {
        case .batteryBasic:
            return [.batteryLevel, .batteryVoltage, .health, .cycles, .temperature]
        case .batteryDischarge:
            return [.dischargePower, .dischargeCurrent, .dischargeRate]
        case .batteryCharging:
            return [.chargingPower, .chargingCurrent, .timeToFull]
        case .charger:
            return [.adapterPower, .adapterOutputPower, .inputVoltage, .inputCurrent]
        case .computer:
            return [.currentPower, .averagePower1m, .averagePower5m,
                    .averagePower10m, .averagePower30m]
        }
    }
}
