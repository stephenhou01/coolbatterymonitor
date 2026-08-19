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

        let displayedPower = s.qualifiedCurrentPowerWatts.map {
            helpQualifiedPowerText(
                watts: $0, quality: s.currentPowerQuality
            )
        } ?? "—"
        return content(
            id: "power.current",
            title: dashboardText("p.priority_power"),
            summary: dashboardText("p.help_summary_power"),
            result: displayedPower,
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
                latestText: displayedPower,
                note: dashboardText(
                    "p.trend_note_power"
                ),
                unit: "W",
                tint: AppTheme.chargingCyan,
                points: trendPoints(s, quality: { $0.systemPowerQuality }) {
                    $0.power > 0 ? $0.power : nil
                },
                currentValue: s.qualifiedCurrentPowerWatts,
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    /// One window's average power. The endpoints are printed in full so the
    /// arithmetic can be re-checked against `ioreg` by hand — that is the whole
    /// point of preferring the gauge's accumulator over our own samples.
    static func averagePower(
        _ s: DashboardMetricSnapshot,
        window: SystemLoadAverageWindow,
        state: SystemLoadAverageState,
        history: [SystemLoadAveragePoint]
    ) -> MetricHelpContent {
        let point = state.point
        let result = DashboardMetricSnapshot.averagePowerText(state)
        let substitution: String
        if let point {
            substitution = "(\(point.endAccumulated) − \(point.startAccumulated)) ÷ (\(point.endCount) − \(point.startCount)) ÷ 1000 = \(LNum("%.2f", point.watts)) W"
        } else {
            substitution = DashboardMetricSnapshot.averagePowerHint(state)
        }

        var fields = [
            field("AccumulatedSystemLoad", s.detail.accumulatedSystemLoad, "raw"),
            field("SystemLoadAccumulatorCount", s.detail.systemLoadAccumulatorCount, "samples"),
        ]
        if let point {
            fields.append(field(
                "Derived.LoadWindowStartAccumulated", point.startAccumulated, "raw",
                dashboardText("p.help_average_power_window_start")
            ))
            fields.append(field(
                "Derived.LoadWindowEndAccumulated", point.endAccumulated, "raw",
                dashboardText("p.help_average_power_window_end")
            ))
            fields.append(field(
                "Derived.LoadWindowGaugeSamples", point.gaugeSampleCount, "samples",
                dashboardText("p.help_average_power_samples")
            ))
            fields.append(field(
                "Derived.LoadWindowSpan", LNum("%.1f", point.windowSeconds / 60), "min",
                dashboardText("p.help_average_power_span")
            ))
        }

        return content(
            id: window.helpID,
            title: dashboardText(window.titleKey),
            summary: dashboardText("p.help_summary_average_power"),
            result: result,
            fields: fields,
            formula: dashboardText("p.help_formula_average_power"),
            substitution: substitution,
            source: dashboardText("p.help_source_average_power"),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: result,
                note: dashboardText("p.trend_note_average_power"),
                unit: "W",
                tint: AppTheme.chargingCyan,
                points: history.map {
                    MetricHelpTrendPoint(
                        timestamp: $0.timestamp,
                        value: $0.watts,
                        segmentID: $0.segmentID
                    )
                },
                preservesSourceSegments: true,
                baselineAtZero: true,
                waitingText: dashboardText("shell.computer_average_power_collecting")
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
        let displayedWatts = watts.map {
            helpQualifiedPowerText(
                watts: $0,
                quality: s.data.powerAssessment?.chargingPower.valueQuality
            )
        } ?? "—"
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
                points: trendPoints(s, quality: { $0.chargingPowerQuality }) {
                    chargeWatts($0)
                },
                currentValue: s.batteryChargingPowerWatts,
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    static func dischargingPower(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        let voltage = s.voltageVolts
        let currentMilliamps = s.batteryDischargingCurrentMilliamps
        let currentAmps = currentMilliamps.map { Double($0) / 1000.0 }
        let watts = s.batteryDischargingPowerWatts
        let displayedWatts = watts.map {
            helpQualifiedPowerText(watts: $0, quality: s.batteryDischargingPowerQuality)
        } ?? "—"
        let rawVoltage = s.detail.packVoltage > 0 ? s.detail.packVoltage : nil
        let rawSmoothedCurrent: Int? = if s.detail.presentRawFields.contains("Amperage") {
            s.detail.smoothedAmperage
        } else if s.data.amperage != 0 {
            s.data.amperage
        } else {
            nil
        }
        return content(
            id: "power.discharging",
            title: dashboardText("shell.discharge_power"),
            summary: dashboardText("p.help_summary_discharging_power"),
            result: displayedWatts,
            fields: [
                field("AppleRawBatteryVoltage", s.detail.appleRawBatteryVoltage, "mV"),
                field("Voltage", s.detail.voltageRaw, "mV"),
                field("Derived.BatteryPackVoltage", rawVoltage, "mV"),
                field("InstantAmperage", s.detail.presentRawFields.contains("InstantAmperage") ? s.detail.instantAmperage : nil, "mA"),
                field("Amperage", rawSmoothedCurrent, "mA"),
            ],
            formula: "batteryDischargeCurrentA = max(−signedBatteryCurrentMilliamps, 0) ÷ 1000\nbatteryDischargePowerW = batteryVoltageV × batteryDischargeCurrentA",
            substitution: "\(optional(rawVoltage)) ÷ 1000 = \(LNum("%.3f V", voltage))\nmax(−current, 0) = \(optional(currentMilliamps)) mA\n\(LNum("%.3f", voltage)) × \(f(currentAmps)) = \(displayedWatts)",
            source: dashboardText("p.help_source_directional_battery"),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: displayedWatts,
                note: dashboardText("p.trend_note_discharge_power"),
                unit: "W",
                tint: AppTheme.chargingCyan,
                points: trendPoints(s, quality: { $0.batteryPowerQuality }) {
                    dischargeWatts($0)
                },
                currentValue: watts,
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    static func adapterOutputPower(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        let detail = s.detail
        let watts = s.adapterOutputPowerWatts
        let displayedWatts = watts.map {
            helpQualifiedPowerText(
                watts: $0, quality: s.adapterInputQuality
            )
        } ?? "—"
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
            formula: "Pdirect = SystemPowerIn ÷ 1000\nPvi = VoltageIn ÷ 1000 × CurrentIn ÷ 1000\nPderived = max(0, macLoadW + signedBatteryPowerW)\nUse direct input when fresh sources agree; otherwise label the conservation result as estimated.",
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
                points: trendPoints(s, quality: { $0.adapterInputQuality }) {
                    adapterOutputWatts($0)
                },
                currentValue: watts,
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    // MARK: - Overview raw electrical metrics

    static func batteryVoltage(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        voltageHelp(
            id: "electrical.voltage",
            titleKey: "shell.battery_voltage",
            summaryKey: "p.help_summary_voltage",
            noteKey: "p.help_summary_voltage",
            fieldName: "Voltage",
            millivolts: s.batteryVoltageMillivolts,
            points: trendPoints(s) { $0.voltage > 0 ? $0.voltage : nil },
            snapshot: s
        )
    }

    static func rawBatteryVoltage(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        voltageHelp(
            id: "electrical.raw-battery-voltage",
            titleKey: "shell.raw_battery_voltage",
            summaryKey: "p.help_summary_raw_battery_voltage",
            noteKey: "p.help_summary_raw_battery_voltage",
            fieldName: "AppleRawBatteryVoltage",
            millivolts: s.rawBatteryVoltageMillivolts,
            points: trendPoints(s, \.appleRawBatteryVoltage),
            snapshot: s
        )
    }

    static func inputVoltage(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        voltageHelp(
            id: "electrical.input-voltage",
            titleKey: "shell.input_voltage",
            summaryKey: "p.raw_voltage_in_explain",
            noteKey: "p.raw_voltage_in_explain",
            fieldName: s.inputVoltageFieldName,
            millivolts: s.inputVoltageMillivolts,
            points: inputTrendPoints(s, value: \.systemVoltageIn),
            snapshot: s,
            sourceKey: "p.help_source_input_electrical",
            tint: AppTheme.chargingCyan,
            preservesSourceSegments: true
        )
    }

    static func smoothedBatteryCurrent(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        currentHelp(
            id: "electrical.smoothed-current",
            titleKey: "shell.smoothed_battery_current",
            summaryKey: "p.help_summary_smoothed_current",
            noteKey: "p.help_summary_smoothed_current",
            fieldName: "Amperage",
            milliamps: s.smoothedBatteryCurrentMilliamps,
            points: trendPoints(s) { $0.amperage },
            snapshot: s
        )
    }

    static func instantBatteryCurrent(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        currentHelp(
            id: "electrical.instant-current",
            titleKey: "shell.instant_battery_current",
            summaryKey: "p.help_summary_instant_current",
            noteKey: "p.help_summary_instant_current",
            fieldName: "InstantAmperage",
            milliamps: s.instantBatteryCurrentMilliamps,
            points: trendPoints(s, \.instantAmperage),
            snapshot: s
        )
    }

    static func chargingCurrent(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        directionalCurrentHelp(
            id: "electrical.charging-current",
            titleKey: "shell.charging_current",
            summaryKey: "p.help_summary_charging_current",
            milliamps: s.batteryChargingCurrentMilliamps,
            points: trendPoints(s) { max(0, $0.amperage) },
            snapshot: s,
            isCharging: true,
            tint: AppTheme.batteryGreen
        )
    }

    static func dischargingCurrent(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        directionalCurrentHelp(
            id: "electrical.discharging-current",
            titleKey: "shell.discharge_current",
            summaryKey: "p.help_summary_discharging_current",
            milliamps: s.batteryDischargingCurrentMilliamps,
            points: trendPoints(s) { max(0, -$0.amperage) },
            snapshot: s,
            isCharging: false,
            tint: AppTheme.chargingCyan
        )
    }

    static func inputCurrent(_ s: DashboardMetricSnapshot) -> MetricHelpContent {
        currentHelp(
            id: "electrical.input-current",
            titleKey: "shell.input_current",
            summaryKey: "p.raw_current_in_explain",
            noteKey: "p.raw_current_in_explain",
            fieldName: s.inputCurrentFieldName,
            milliamps: s.inputCurrentMilliamps,
            points: inputTrendPoints(s) { $0.systemCurrentIn.map { $0 * 1000 } },
            snapshot: s,
            sourceKey: "p.help_source_input_electrical",
            tint: AppTheme.chargingCyan,
            preservesSourceSegments: true,
            signed: false,
            baselineAtZero: true
        )
    }

    private static func voltageHelp(
        id: String,
        titleKey: String,
        summaryKey: String,
        noteKey: String,
        fieldName: String,
        millivolts: Int?,
        points: [MetricHelpTrendPoint],
        snapshot s: DashboardMetricSnapshot,
        sourceKey: String = "p.help_source_raw_battery_electrical",
        tint: Color = AppTheme.accentPurple,
        preservesSourceSegments: Bool = false
    ) -> MetricHelpContent {
        let result = millivolts.map { LNum("%.2f V", Double($0) / 1000) } ?? "—"
        return content(
            id: id,
            title: dashboardText(titleKey),
            summary: dashboardText(summaryKey),
            result: result,
            fields: [field(fieldName, millivolts, "mV", dashboardText(summaryKey))],
            formula: dashboardText("p.help_formula_millivolts_to_volts"),
            substitution: "\(fieldName) → \(optional(millivolts)) mV → \(result)",
            source: dashboardText(sourceKey),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: result,
                note: dashboardText(noteKey),
                unit: "V",
                tint: tint,
                points: points,
                valueFractionDigits: 2,
                preservesSourceSegments: preservesSourceSegments,
                baselineAtZero: false,
                // Points are volts while the raw field is millivolts.
                currentValue: millivolts.map { Double($0) / 1000 },
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    private static func currentHelp(
        id: String,
        titleKey: String,
        summaryKey: String,
        noteKey: String,
        fieldName: String,
        milliamps: Int?,
        points: [MetricHelpTrendPoint],
        snapshot s: DashboardMetricSnapshot,
        sourceKey: String = "p.help_source_raw_battery_electrical",
        tint: Color = AppTheme.batteryYellow,
        preservesSourceSegments: Bool = false,
        signed: Bool = true,
        baselineAtZero: Bool = false
    ) -> MetricHelpContent {
        let result = milliamps.map {
            signed ? LNum("%+d mA", $0) : LNum("%d mA", $0)
        } ?? "—"
        return content(
            id: id,
            title: dashboardText(titleKey),
            summary: dashboardText(summaryKey),
            result: result,
            fields: [field(fieldName, milliamps, "mA", dashboardText(summaryKey))],
            formula: dashboardText("p.help_direct"),
            substitution: "\(fieldName) → \(result)",
            source: dashboardText(sourceKey),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: result,
                note: dashboardText(noteKey),
                unit: "mA",
                tint: tint,
                points: points,
                valueFractionDigits: 0,
                preservesSourceSegments: preservesSourceSegments,
                baselineAtZero: baselineAtZero,
                currentValue: milliamps.map(Double.init),
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    private static func directionalCurrentHelp(
        id: String,
        titleKey: String,
        summaryKey: String,
        milliamps: Int?,
        points: [MetricHelpTrendPoint],
        snapshot s: DashboardMetricSnapshot,
        isCharging: Bool,
        tint: Color
    ) -> MetricHelpContent {
        let result = milliamps.map {
            DashboardMetricSnapshot.qualifiedCurrentText(
                milliamps: $0,
                isFitted: !isCharging && s.isBatteryDischargeFitted
            )
        } ?? "—"
        let operation = isCharging ? "max(signedCurrent, 0)" : "max(−signedCurrent, 0)"
        return content(
            id: id,
            title: dashboardText(titleKey),
            summary: dashboardText(summaryKey),
            result: result,
            fields: [
                field("InstantAmperage", s.detail.presentRawFields.contains("InstantAmperage") ? s.detail.instantAmperage : nil, "mA"),
                field("Amperage", s.detail.presentRawFields.contains("Amperage") ? s.detail.smoothedAmperage : nil, "mA"),
            ],
            formula: "directionalCurrentMilliamps = \(operation)",
            substitution: "\(operation) → \(result)",
            source: dashboardText("p.help_source_directional_battery"),
            readAt: s.rawFieldReadAt,
            trend: MetricHelpTrend(
                title: trendTitle(),
                latestText: result,
                note: dashboardText(summaryKey),
                unit: "mA",
                tint: tint,
                points: points,
                valueFractionDigits: 0,
                baselineAtZero: true,
                currentValue: milliamps.map(Double.init),
                currentTimestamp: s.data.lastUpdated,
                waitingText: trendWaiting()
            )
        )
    }

    /// Keeps disconnected periods and connection epochs as separate series so
    /// a 20 V reading from one adapter never joins a later adapter session.
    private static func inputTrendPoints(
        _ s: DashboardMetricSnapshot,
        value: (RealtimeDataPoint) -> Double?
    ) -> [MetricHelpTrendPoint] {
        let source = s.trendRealtimeData.sorted { $0.timestamp < $1.timestamp }
        guard let end = source.last?.timestamp else { return [] }
        let start = end.addingTimeInterval(-24 * 60 * 60)
        var segmentID = 0
        var previousWasConnected = false
        var previousEpoch: UInt64?
        var result: [MetricHelpTrendPoint] = []

        for point in source where point.timestamp >= start {
            guard point.isOnAC else {
                previousWasConnected = false
                previousEpoch = nil
                continue
            }
            if !previousWasConnected || point.powerEpochID != previousEpoch {
                segmentID += 1
            }
            previousWasConnected = true
            previousEpoch = point.powerEpochID
            guard let reading = value(point), reading.isFinite else { continue }
            result.append(MetricHelpTrendPoint(
                timestamp: point.timestamp,
                value: reading,
                segmentID: segmentID,
                sampleCount: point.sampleCount
            ))
        }
        return result
    }

}
