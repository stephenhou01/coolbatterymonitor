import Foundation
import SwiftUI

extension DashboardHelp {

    static func power(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        let directPower = s.detail.systemPowerWatts
        let telemetryPower = s.detail.systemLoad == 0
            ? nil
            : Double(abs(s.detail.systemLoad)) / 1000.0
        let currentVoltagePower = abs(Double(s.data.amperage)) / 1000.0 * s.data.voltage
        let selectedSource: String
        if directPower.isFinite, directPower > 0 {
            selectedSource = "BatteryData.SystemPower"
        } else if telemetryPower != nil {
            selectedSource = "PowerTelemetryData.SystemLoad ÷ 1000"
        } else {
            selectedSource = "|Amperage| ÷ 1000 × Voltage"
        }

        return content(
            id: "power.current",
            title: dashboardText("p.priority_power"),
            summary: dashboardText("p.help_summary_power"),
            result: LNum("%.2f W", s.currentPowerWatts),
            fields: [
                field("BatteryData.SystemPower", f(s.detail.systemPowerWatts), "W"),
                field("PowerTelemetryData.SystemLoad", s.detail.systemLoad, "mW"),
                field("Voltage", f(s.data.voltage), "V"),
                field("Amperage", s.data.amperage, "mA"),
                field("AccumulatedSystemLoad", s.detail.accumulatedSystemLoad, "raw"),
                field("SystemLoadAccumulatorCount", s.detail.systemLoadAccumulatorCount, "samples"),
            ],
            formula: "1. SystemPower, when valid\n2. |SystemLoad| ÷ 1000\n3. |Amperage| ÷ 1000 × Voltage\naveragePower = AccumulatedSystemLoad ÷ sampleCount ÷ 1000",
            substitution: "SystemPower = \(f(directPower)) W\n|SystemLoad| ÷ 1000 = \(f(telemetryPower)) W\n|\(s.data.amperage)| ÷ 1000 × \(f(s.data.voltage)) = \(f(currentVoltagePower)) W\nSelected: \(selectedSource) → \(f(s.currentPowerWatts)) W\n\(optional(s.detail.accumulatedSystemLoad)) ÷ \(optional(s.detail.systemLoadAccumulatorCount)) ÷ 1000 = \(f(s.detail.averageTelemetryPowerWatts)) W",
            source: "IOKit BatteryData.SystemPower and PowerTelemetryData. The UI labels fallbacks instead of pretending every source is identical.",
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: LNum("%.2f W", s.currentPowerWatts),
                note: dashboardText(
                    "p.trend_note_power"
                ),
                unit: "W",
                tint: AppTheme.chargingCyan,
                points: trendPoints(s) { $0.power > 0 ? $0.power : nil },
                waitingText: trendWaiting()
            )
        )
    }

    static func adapterPower(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        let detail = s.detail
        let watts = detail.adapterWatts > 0 ? detail.adapterWatts : s.data.chargerWattage
        let rawWatts: Int? = watts > 0 ? watts : nil
        let rawVoltage: Int? = detail.adapterVoltage > 0 ? detail.adapterVoltage : nil
        let rawCurrent: Int? = detail.adapterCurrent > 0 ? detail.adapterCurrent : nil
        let rawSystemPowerIn: Int? = detail.systemPowerIn > 0 ? detail.systemPowerIn : nil
        let rawProfileCount: Int? = detail.usbHvcMenu.isEmpty ? nil : detail.usbHvcMenu.count
        let voltage = rawVoltage.map { Double($0) / 1000.0 }
        let current = rawCurrent.map { Double($0) / 1000.0 }
        let calculatedWatts = voltage.flatMap { voltage in current.map { voltage * $0 } }
        let displayedWatts = watts > 0 ? "\(watts) W" : calculatedWatts.map { LNum("%.1f W", $0) } ?? "—"
        let connected = s.data.isOnAC || detail.hasAdapterData
        let negotiated = voltage != nil && current != nil
        let adapterType = InsightEngine.localizedAdapterType(
            detail.adapterDescription,
            hasPD: !detail.usbHvcMenu.isEmpty || negotiated
        )

        let usageHistory = AdapterUsageHistory.summarize(
            points: s.trendRealtimeData,
            currentIsConnected: connected,
            currentRatedPower: rawWatts.map(Double.init) ?? calculatedWatts,
            currentDescription: detail.adapterDescription,
            now: s.data.lastUpdated
        )
        let currentModel = usageHistory.currentDescription.map {
            InsightEngine.localizedAdapterType($0, hasPD: $0.lowercased().contains("pd"))
        } ?? (connected ? adapterType : "—")
        let currentPower = usageHistory.currentRatedPower ?? rawWatts.map(Double.init) ?? calculatedWatts
        let currentPowerText = currentPower.map { adapterPowerText($0) } ?? "—"
        let duration = adapterDuration(
            since: usageHistory.connectedSince,
            now: s.data.lastUpdated,
            isMinimum: !usageHistory.connectedSinceIsKnown
        )
        let historyEvents = usageHistory.events.suffix(6).reversed().map(adapterHistoryEvent)
        let ratedTrendPoints = usageHistory.statePoints.map {
            MetricHelpTrendPoint(
                timestamp: $0.timestamp,
                value: $0.ratedPower,
                segmentID: $0.segmentID
            )
        }
        return content(
            id: "power.adapter",
            title: dashboardText("p.adapter_status_title"),
            summary: dashboardText(
                "p.help_summary_adapter_power"
            ),
            result: displayedWatts,
            // The adapter identity block appears and disappears with the cable,
            // not on the gauge's beat (measured: these fields cleared within 2 s
            // of an unplug), so they are stamped with our own read time.
            fields: [
                field("AdapterDetails.Watts", rawWatts, "W",
                      updateClass: .eventDriven, readAt: .ourRead(s.data.lastUpdated)),
                field("AdapterDetails.AdapterVoltage", rawVoltage, "mV",
                      updateClass: .eventDriven, readAt: .ourRead(s.data.lastUpdated)),
                field("AdapterDetails.Current", rawCurrent, "mA",
                      updateClass: .eventDriven, readAt: .ourRead(s.data.lastUpdated)),
                field("Derived.NegotiatedPower", f(calculatedWatts), "W",
                      updateClass: .eventDriven, readAt: .ourRead(s.data.lastUpdated)),
                field("PowerTelemetryData.SystemPowerIn", rawSystemPowerIn, "mW"),
                field("AdapterDetails.UsbHvcMenu", rawProfileCount, "profiles",
                      updateClass: .eventDriven, readAt: .ourRead(s.data.lastUpdated)),
                field("AdapterDetails.Description", detail.adapterDescription, "", "",
                      updateClass: .eventDriven, readAt: .ourRead(s.data.lastUpdated)),
            ],
            formula: "ratedPowerW = AdapterDetails.Watts\nvoltageV = AdapterVoltage ÷ 1000\ncurrentA = Current ÷ 1000\nnegotiatedPowerW = voltageV × currentA",
            substitution: "AdapterDetails.Watts = \(optional(rawWatts)) W\n\(optional(rawVoltage)) ÷ 1000 = \(f(voltage)) V\n\(optional(rawCurrent)) ÷ 1000 = \(f(current)) A\n\(f(voltage)) × \(f(current)) = \(f(calculatedWatts)) W",
            source: dashboardText(
                "p.help_source_adapter_power"
            ),
            readAt: s.rawFieldReadAt,
            adapterUsage: MetricAdapterUsage(
                stateTitle: dashboardText(
                    usageHistory.isConnected
                        ? "p.adapter_status_connected"
                        : "p.adapter_status_disconnected"
                ),
                stateDetail: usageHistory.isConnected
                    ? dashboardText("p.adapter_status_connected_note")
                    : dashboardText("p.adapter_status_disconnected_note"),
                isConnected: usageHistory.isConnected,
                modelLabel: dashboardText("p.adapter_model"),
                modelText: usageHistory.isConnected ? currentModel : "—",
                powerLabel: dashboardText("p.adapter_rated_power"),
                powerText: usageHistory.isConnected ? currentPowerText : "—",
                durationLabel: dashboardText("p.adapter_current_duration"),
                durationText: usageHistory.isConnected ? duration.text : "—",
                durationNote: usageHistory.isConnected
                    ? duration.note
                    : dashboardText("p.adapter_no_active_session"),
                trend: MetricHelpTrend(
                    title: dashboardText("p.adapter_history_trend"),
                    latestText: usageHistory.isConnected ? currentPowerText : "0 W",
                    note: dashboardText("p.adapter_history_trend_note"),
                    unit: "W",
                    tint: AppTheme.batteryYellow,
                    points: ratedTrendPoints,
                    presentation: .stateChanges,
                    waitingText: dashboardText("p.adapter_history_waiting")
                ),
                eventsTitle: dashboardText("p.adapter_recent_events"),
                events: historyEvents,
                emptyEventsText: dashboardText("p.adapter_events_empty")
            )
        )
    }

    private static func adapterPowerText(_ watts: Double) -> String {
        abs(watts.rounded() - watts) < 0.05
            ? "\(Int(watts.rounded())) W"
            : LNum("%.1f W", watts)
    }

    private static func adapterDuration(
        since: Date?,
        now: Date,
        isMinimum: Bool
    ) -> (text: String, note: String) {
        guard let since else {
            return ("—", "")
        }
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        let value = MetricFieldFreshness.ageText(seconds: seconds)
        if isMinimum {
            return (
                "≥ \(value)",
                dashboardText("p.adapter_duration_minimum_note")
            )
        }
        return (
            value,
            dashboardText(
                "p.adapter_connected_since",
                replacements: ["time": MetricFieldFreshness.minuteText(since)]
            )
        )
    }

    private static func adapterHistoryEvent(_ event: AdapterUsageEvent) -> MetricAdapterHistoryEvent {
        let model = event.adapterDescription.map {
            InsightEngine.localizedAdapterType($0, hasPD: $0.lowercased().contains("pd"))
        }
        let currentIdentity = [event.ratedPower.map(adapterPowerText), model]
            .compactMap { $0 }
            .joined(separator: " · ")
        let previousIdentity = event.previousRatedPower.map(adapterPowerText)
            ?? "—"
        let duration = event.previousDuration.map {
            adapterDuration(since: event.timestamp.addingTimeInterval(-$0),
                            now: event.timestamp,
                            isMinimum: event.previousDurationIsMinimum).text
        }
        let usedFor = duration.map {
            dashboardText("p.adapter_event_used_for", replacements: ["duration": $0])
        }

        let titleKey: String
        let detail: String
        switch event.kind {
        case .observedConnected:
            titleKey = "p.adapter_event_observed_connected"
            detail = currentIdentity.isEmpty ? "—" : currentIdentity
        case .connected:
            titleKey = "p.adapter_event_connected"
            detail = currentIdentity.isEmpty ? "—" : currentIdentity
        case .disconnected:
            titleKey = "p.adapter_event_disconnected"
            detail = [previousIdentity, model, usedFor].compactMap { $0 }.joined(separator: " · ")
        case .changed:
            titleKey = "p.adapter_event_changed"
            let change = "\(previousIdentity) → \(event.ratedPower.map(adapterPowerText) ?? "—")"
            detail = [change, model, usedFor].compactMap { $0 }.joined(separator: " · ")
        }
        return MetricAdapterHistoryEvent(
            id: event.id,
            kind: event.kind,
            timestamp: event.timestamp,
            title: dashboardText(titleKey),
            detail: detail
        )
    }

    static func chargingPower(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        let voltage = s.voltageVolts
        let currentMilliamps = s.batteryChargingCurrentMilliamps
        let currentAmps = currentMilliamps.map { Double($0) / 1000.0 }
        let watts = s.batteryChargingPowerWatts
        let displayedWatts = watts.map { $0 < 0.05 ? "0 W" : LNum("%.1f W", $0) } ?? "—"
        let rawVoltage = s.detail.packVoltage > 0 ? s.detail.packVoltage : nil
        let rawSmoothedCurrent: Int? = if s.detail.presentRawFields.contains("Amperage") {
            s.detail.smoothedAmperage
        } else if s.data.amperage != 0 {
            s.data.amperage
        } else {
            nil
        }
        return content(
            id: "power.charging",
            title: dashboardText("shell.charge_power"),
            summary: dashboardText(
                "p.help_summary_charging_power"
            ),
            result: displayedWatts,
            fields: [
                field("AppleRawBatteryVoltage", s.detail.appleRawBatteryVoltage, "mV"),
                field("Voltage", s.detail.voltageRaw, "mV"),
                field("Derived.BatteryPackVoltage", rawVoltage, "mV"),
                field("InstantAmperage", s.detail.presentRawFields.contains("InstantAmperage") ? s.detail.instantAmperage : nil, "mA"),
                field("Amperage", rawSmoothedCurrent, "mA"),
                field("IsCharging", s.data.isCharging ? "true" : "false"),
            ],
            formula: "batteryVoltageV = batteryVoltageMillivolts ÷ 1000\nbatteryChargingCurrentA = IsCharging ? max(batteryCurrentMilliamps, 0) ÷ 1000 : 0\nbatteryChargingPowerW = batteryVoltageV × batteryChargingCurrentA",
            substitution: "\(optional(rawVoltage)) ÷ 1000 = \(LNum("%.3f V", voltage))\nIsCharging = \(s.data.isCharging) → \(optional(currentMilliamps)) ÷ 1000 = \(f(currentAmps)) A\n\(LNum("%.3f", voltage)) × \(f(currentAmps)) = \(displayedWatts)",
            source: dashboardText(
                "p.help_source_charging_power"
            ),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: displayedWatts,
                note: dashboardText(
                    "p.trend_note_charge"
                ),
                unit: "W",
                tint: AppTheme.batteryGreen,
                points: trendPoints(s) { chargeWatts($0) },
                waitingText: trendWaiting()
            )
        )
    }

    static func adapterOutputPower(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        let detail = s.detail
        let watts = s.adapterOutputPowerWatts
        let displayedWatts = watts.map { LNum("%.1f W", $0) } ?? "—"
        return content(
            id: "power.adapter-output",
            title: dashboardText("shell.adapter_output_power"),
            summary: dashboardText(
                "p.help_summary_adapter_output_power"
            ),
            result: displayedWatts,
            fields: [
                field(
                    "PowerTelemetryData.SystemPowerIn",
                    detail.presentRawFields.contains("PowerTelemetryData.SystemPowerIn") ? detail.systemPowerIn : nil,
                    "mW",
                    dashboardText("p.raw_power_in_explain")
                ),
                field(
                    "PowerTelemetryData.VoltageIn",
                    detail.presentRawFields.contains("PowerTelemetryData.VoltageIn") ? detail.systemVoltageIn : nil,
                    "mV",
                    dashboardText("p.raw_voltage_in_explain")
                ),
                field(
                    "PowerTelemetryData.CurrentIn",
                    detail.presentRawFields.contains("PowerTelemetryData.CurrentIn") ? detail.systemCurrentIn : nil,
                    "mA",
                    dashboardText("p.raw_current_in_explain")
                ),
                field(
                    "PowerTelemetryData.AdapterEfficiencyLoss",
                    detail.presentRawFields.contains("PowerTelemetryData.AdapterEfficiencyLoss") ? detail.adapterEfficiencyLoss : nil,
                    "mW",
                    dashboardText("p.raw_adapter_loss_explain")
                ),
            ],
            formula: "adapterOutputPowerW = macLoadW + max(batteryPowerW, 0)",
            substitution: "\(f(s.currentPowerWatts)) + \(f(max(0, s.batteryPowerWatts ?? 0))) = \(displayedWatts)\nSystemPowerIn (reference only): \(optional(detail.presentRawFields.contains("PowerTelemetryData.SystemPowerIn") ? detail.systemPowerIn : nil)) mW",
            source: dashboardText(
                "p.help_source_adapter_output_power"
            ),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: displayedWatts,
                note: dashboardText(
                    "p.trend_note_adapter_output"
                ),
                unit: "W",
                tint: AppTheme.chargingCyan,
                points: trendPoints(s) { adapterOutputWatts($0) },
                waitingText: trendWaiting()
            )
        )
    }

}
