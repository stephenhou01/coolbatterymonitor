import Foundation

// MARK: - Dashboard data adapter

/// Keeps calculations in one place so every card uses the same definitions.
/// All source values remain the real model values; this adapter only chooses
/// fallbacks and formats the prototype's documented derived values.
struct DashboardMetricSnapshot {
    let data: BatteryData
    let realtimeData: [RealtimeDataPoint]
    var archivedRealtimeData: [RealtimeDataPoint] = []

    var detail: BatteryHardwareDetail { data.hardwareDetail }
    /// Prefer raw ten-second points wherever they exist and use the permanent
    /// three-minute archive only for the older part of the visible window.
    /// This avoids double-weighting the same measurements after a relaunch.
    var trendRealtimeData: [RealtimeDataPoint] {
        TelemetryHistoryArchive.mergedHistory(
            archive: archivedRealtimeData,
            raw: realtimeData
        )
    }
    var modelIdentifier: String {
        data.modelIdentifier.isEmpty ? BatteryService.hardwareModel() : data.modelIdentifier
    }
    var specification: BatteryModelSpecification? {
        data.modelSpecification ?? BatteryModelSpecification.lookup(modelIdentifier: modelIdentifier)
    }

    var currentPowerWatts: Double {
        if detail.systemPowerWatts > 0.1 { return detail.systemPowerWatts }
        if detail.systemLoad > 0 { return Double(detail.systemLoad) / 1000.0 }
        return max(0, data.currentPowerWatts)
    }

    /// Exact whole-computer power is optional when the two live sources conflict.
    /// Legacy calculations keep `currentPowerWatts`; user-facing live power and
    /// flows use this qualified value and show unavailable instead of choosing a
    /// source silently.
    var qualifiedCurrentPowerWatts: Double? {
        if let assessment = data.powerAssessment {
            return assessment.systemLoad.acceptedValue ?? assessment.systemLoad.observedValue
        }
        let watts = currentPowerWatts
        return watts > 0.1 ? watts : nil
    }

    var currentPowerQuality: PowerValueQuality? {
        data.powerAssessment?.systemLoad.valueQuality
    }

    /// Real-time power crossing from the external adapter into the whole Mac.
    /// This is not battery charging power: part (or all) of it can be consumed
    /// directly by the running computer.
    ///
    /// Derived — deliberately — as `Mac load + charge into the battery`, the sum
    /// of the two adapter edges the overview's flow diagram already draws, so
    /// the diagram and this figure cannot disagree. It used to read
    /// `PowerTelemetryData.SystemPowerIn` directly; that field was measured
    /// reporting 0 mW on this Mac while plugged in and charging, which showed up
    /// as a missing card and a vanishing trend chart. SystemPowerIn is still
    /// listed as a raw field in the help panel, where a 0 reads as a 0 rather
    /// than as the machine's actual input.
    var adapterOutputPowerWatts: Double? {
        if let assessment = data.powerAssessment {
            return assessment.adapterInput.acceptedValue ?? assessment.adapterInput.observedValue
        }
        guard data.isOnAC else { return nil }
        let flow = PowerFlow.resolve(self)
        let watts = (flow.adapterToMac ?? 0) + (flow.adapterToBattery ?? 0)
        guard watts.isFinite, watts > 0 else { return nil }
        return watts
    }

    var adapterInputQuality: PowerValueQuality? {
        data.powerAssessment?.adapterInput.valueQuality
    }

    /// A resting pack drifts by a few tens of milliamps. Below half a watt the
    /// direction is noise, not a state worth naming.
    static let chargeDirectionDeadBandWatts = 0.5

    /// Whether charge is actually going into the pack — the one charging verdict
    /// for the whole app. `BatteryPowerState`, the charging-power card, the
    /// time-to-full row and the charge-speed forecast all resolve it here so that
    /// none of them can contradict another.
    ///
    /// Measured current leads, `IsCharging` only breaks ties inside the dead band.
    /// The flag is not a reliable answer on its own: AppleSmartBattery reports
    /// `IsCharging = false` while `InstantAmperage` is positive. That is not a
    /// sampling race — `BatteryService.fetchData` reads the flag and the current
    /// out of one IORegistry snapshot — the hardware simply says both things at
    /// once. Trusting the flag there is what made the charging-power card read
    /// 0 W with the sparkline underneath it sitting at 32 W.
    ///
    /// The converse is why the flag is kept at all: at the top of a charge the
    /// current has tapered into the noise floor, and then the flag is the only
    /// honest answer left.
    var isEffectivelyCharging: Bool {
        if let assessment = data.powerAssessment {
            return assessment.batteryFlow.phase == .stable
                && assessment.batteryFlow.state == .charging
        }
        guard data.isOnAC else { return false }
        let watts = batteryPowerWatts ?? 0
        if watts >= Self.chargeDirectionDeadBandWatts { return true }
        if watts <= -Self.chargeDirectionDeadBandWatts { return false }
        if data.isFullyCharged { return false }
        return data.isCharging
    }

    /// Positive battery-side current only. A Mac can be on AC while this remains
    /// exactly zero because the adapter is powering the system without adding
    /// charge to the battery.
    ///
    /// Reads through `batteryCurrentMilliamps` rather than repeating the
    /// `InstantAmperage → Amperage → data.amperage` ladder: two copies of that
    /// ladder is how this property came to bypass the stale-current guard in
    /// `batteryCurrentMilliamps`, and report ≈37 W into the pack for up to a
    /// minute after the cable came out. Clamping the sign here is equivalent —
    /// the guard above already establishes we are on AC, which is the only
    /// condition that guard tests.
    var batteryChargingCurrentMilliamps: Int? {
        if let assessment = data.powerAssessment {
            // The charging-power card intentionally publishes a qualified
            // observed V×I value before the second direction frame. The current
            // card must consume that same evidence instead of staying blank
            // beside a visible charging-power estimate.
            guard let chargingWatts = assessment.chargingPower.acceptedValue
                    ?? assessment.chargingPower.observedValue else { return nil }
            guard chargingWatts > Self.chargeDirectionDeadBandWatts else { return 0 }
            return assessment.batteryFlow.observedCurrentMilliamps.map { max(0, $0) }
        }
        guard isEffectivelyCharging else { return 0 }
        return batteryCurrentMilliamps.map { max(0, $0) }
    }

    /// True when the canonical assessment already exposes positive power going
    /// into the pack, whether it is the first qualified observation or the final
    /// stable result. This drives directional zeroes and card copy only; it does
    /// not upgrade the assessment's confidence or Gauge-frame count.
    var hasObservedChargingFlow: Bool {
        if let assessment = data.powerAssessment {
            return (assessment.chargingPower.acceptedValue
                    ?? assessment.chargingPower.observedValue
                    ?? 0) > Self.chargeDirectionDeadBandWatts
        }
        return isEffectivelyCharging
    }

    /// Positive magnitude of battery current only while the pack is supplying
    /// energy. Charging and holding deliberately read 0 so the charge and
    /// discharge cards are mutually exclusive views of the same signed sample.
    ///
    /// Gated on the flow *state*, not on `phase == .stable`. Requiring the stable
    /// phase kept both discharge cards blank for the whole `.estimated` window
    /// after the cable comes out — measured 16:18:05→16:20:05, two minutes at
    /// confidence 70 — even from 16:19:05 when the gauge had already republished
    /// −570 mA and the help sheet was showing it one row below the empty card.
    /// This mirrors the fix already applied to `batteryChargingCurrentMilliamps`:
    /// the card consumes the first qualified observation instead of standing
    /// blank beside visible evidence.
    var batteryDischargingCurrentMilliamps: Int? {
        if let assessment = data.powerAssessment {
            if hasObservedChargingFlow { return 0 }
            switch assessment.batteryFlow.state {
            // Direction is genuinely unknown: asserting an exact 0 mA here would
            // claim the pack is not discharging, which is a different statement
            // from "no reading yet".
            case .confirming, .conflict, .unavailable: return nil
            case .charging, .holding: return 0
            case .discharging:
                // A non-negative sample under a discharging state is either the
                // gauge's pre-unplug frame or its ~1 minute of silence before it
                // republishes, so it is missing data rather than zero outflow.
                // The resolver only supplies a fitted figure for exactly that
                // window, so it stands in rather than leaving the card blank.
                guard let signed = assessment.batteryFlow.observedCurrentMilliamps,
                      signed < 0 else { return assessment.batteryFlow.fittedCurrentMilliamps }
                return -signed
            }
        }
        return batteryCurrentMilliamps.map { max(0, -$0) }
    }

    /// Battery current with its sign intact: negative while discharging, positive
    /// while charging. Deliberately separate from
    /// `batteryChargingCurrentMilliamps`, which clamps the sign away and reports 0
    /// whenever the Mac is not charging — that hides the case this exists for: on
    /// AC, not charging, and the battery still draining (measured at -694 mA while
    /// optimised charging held at 80%). nil when no current field was returned;
    /// never 0 as a stand-in for a missing reading.
    var batteryCurrentMilliamps: Int? {
        if let assessment = data.powerAssessment {
            guard assessment.batteryFlow.phase == .stable else { return nil }
            return assessment.batteryFlow.observedCurrentMilliamps
        }
        guard let raw = rawBatteryCurrentMilliamps else { return nil }
        // Nothing can push charge into the pack with the cable out. A positive
        // reading here is the last pre-unplug sample: `ExternalConnected` is
        // event-driven and flips at once, while the gauge republishes current only
        // every ~60 s, so the two disagree for up to a minute (measured +2.88 A
        // with the charger out). Report nothing rather than a reading that the
        // state line directly contradicts; the next gauge tick fixes it.
        guard data.isOnAC || raw <= Self.staleChargeCurrentMilliamps else { return nil }
        return raw
    }

    /// Off AC, anything above this has to be stale — a resting pack drifts by a
    /// few tens of milliamps, it does not gain charge.
    static let staleChargeCurrentMilliamps = 50

    private var rawBatteryCurrentMilliamps: Int? {
        if detail.presentRawFields.contains("InstantAmperage") { return detail.instantAmperage }
        if detail.presentRawFields.contains("Amperage") { return detail.smoothedAmperage }
        guard data.amperage != 0 else { return nil }
        return data.amperage
    }

    // MARK: - Overview raw electrical cards

    /// Direct `Voltage` reading. Presence is checked separately because zero is
    /// a parser fallback, not a plausible pack voltage.
    var batteryVoltageMillivolts: Int? {
        guard detail.presentRawFields.contains("Voltage"),
              let value = detail.voltageRaw,
              value > 0 else { return nil }
        return value
    }

    var rawBatteryVoltageMillivolts: Int? {
        guard detail.presentRawFields.contains("AppleRawBatteryVoltage"),
              let value = detail.appleRawBatteryVoltage,
              value > 0 else { return nil }
        return value
    }

    /// The signed smoothed and instantaneous readings remain raw observations.
    /// Unlike the product charging verdict, zero is a real, displayable value.
    var smoothedBatteryCurrentMilliamps: Int? {
        guard detail.presentRawFields.contains("Amperage") else { return nil }
        return detail.smoothedAmperage
    }

    var instantBatteryCurrentMilliamps: Int? {
        guard detail.presentRawFields.contains("InstantAmperage") else { return nil }
        return detail.instantAmperage
    }

    var inputVoltageFieldName: String {
        if detail.presentRawFields.contains("PowerTelemetryData.VoltageIn") {
            return "PowerTelemetryData.VoltageIn"
        }
        if detail.presentRawFields.contains("PowerTelemetryData.SystemVoltageIn") {
            return "PowerTelemetryData.SystemVoltageIn"
        }
        return "PowerTelemetryData.VoltageIn"
    }

    var inputCurrentFieldName: String {
        if detail.presentRawFields.contains("PowerTelemetryData.CurrentIn") {
            return "PowerTelemetryData.CurrentIn"
        }
        if detail.presentRawFields.contains("PowerTelemetryData.SystemCurrentIn") {
            return "PowerTelemetryData.SystemCurrentIn"
        }
        return "PowerTelemetryData.CurrentIn"
    }

    var inputVoltageMillivolts: Int? {
        guard data.isOnAC,
              detail.presentRawFields.contains(inputVoltageFieldName) else { return nil }
        return detail.systemVoltageIn
    }

    var inputCurrentMilliamps: Int? {
        guard data.isOnAC,
              detail.presentRawFields.contains(inputCurrentFieldName) else { return nil }
        return detail.systemCurrentIn
    }

    /// Signed battery-side power, positive while charging. The one number the
    /// flow diagram and the power state both hang off, so that neither can
    /// contradict the current row — they are all the same measurement.
    ///
    /// Deliberately current × voltage rather than `PowerTelemetryData.BatteryPower`,
    /// which was measured reporting −3.38 W against a coulomb-counter reading of
    /// −10.16 W at the same gauge tick. See `PowerFlow` for the sample log.
    var batteryPowerWatts: Double? {
        if let assessment = data.powerAssessment {
            return assessment.batteryPower.acceptedValue ?? assessment.batteryPower.observedValue
        }
        guard let milliamps = batteryCurrentMilliamps else { return nil }
        let watts = Double(milliamps) / 1000 * voltageVolts
        return watts.isFinite ? watts : nil
    }

    var batteryPowerQuality: PowerValueQuality? {
        data.powerAssessment?.batteryPower.valueQuality
    }

    /// Positive discharge-power magnitude. It uses the same voltage and signed
    /// current as `batteryPowerWatts`; charging and holding therefore become
    /// exactly 0 W rather than a second competing power formula.
    var batteryDischargingPowerWatts: Double? {
        if let assessment = data.powerAssessment {
            if hasObservedChargingFlow { return 0 }
            switch assessment.batteryFlow.state {
            case .confirming, .conflict, .unavailable: return nil
            case .charging, .holding: return 0
            case .discharging: break
            }
            // Stable results stay on the canonical `batteryPower` verdict. Before
            // the second direction frame that verdict can be carried by
            // `previousSystemLoad` — measured −12.98 W in the same window the
            // gauge's own current was −570 mA, which is −7.4 W — so publishing it
            // under this card's "pack voltage × max(−current, 0)" formula would
            // print a figure the help sheet's own substitution contradicts.
            // `batteryFlow.observedPowerWatts` is that formula applied to this
            // sample, so the estimated window stays same-source as the current
            // card above it.
            guard assessment.batteryFlow.phase != .stable else {
                return batteryPowerWatts.map { max(0, -$0) }
            }
            guard let signed = assessment.batteryFlow.observedPowerWatts,
                  signed < 0 else { return assessment.batteryFlow.fittedPowerWatts }
            return -signed
        }
        return batteryPowerWatts.map { max(0, -$0) }
    }

    /// A directional zero during observed charging is exact, not an estimated
    /// discharge value, so it must not inherit the battery-power `E` marker.
    var batteryDischargingPowerQuality: PowerValueQuality? {
        if hasObservedChargingFlow { return nil }
        // An estimated-window figure is read off `batteryFlow.observedPowerWatts`
        // rather than the `batteryPower` verdict, so it still has to carry the
        // estimated label on the occasions that verdict holds no value of its own
        // to qualify — otherwise the card prints a bare wattage that reads as
        // measured.
        if let assessment = data.powerAssessment,
           assessment.batteryFlow.state == .discharging,
           assessment.batteryFlow.phase != .stable {
            // Which of the two the card is actually showing decides the label, so
            // a host-load inference is never dressed up as a gauge reading.
            let usingFitted = assessment.batteryFlow.observedPowerWatts.map { $0 < 0 } != true
                && assessment.batteryFlow.fittedPowerWatts != nil
            return usingFitted ? .fitted : .estimated
        }
        return batteryPowerQuality
    }

    /// Whether the discharge cards are currently showing a host-load inference
    /// rather than a gauge-reported current. Drives the current card's label,
    /// which has no quality mechanism of its own.
    var isBatteryDischargeFitted: Bool {
        guard !hasObservedChargingFlow, let assessment = data.powerAssessment else { return false }
        guard assessment.batteryFlow.state == .discharging else { return false }
        return assessment.batteryFlow.observedCurrentMilliamps.map { $0 < 0 } != true
            && assessment.batteryFlow.fittedCurrentMilliamps != nil
    }

    /// Minutes until full, but only when charging and only when the value is a
    /// credible duration. `AvgTimeToFull` is passed through unfiltered by the
    /// parser, so the 65535 sentinel and absurd five-figure values both arrive
    /// here and must be rejected rather than displayed.
    var timeToFullMinutes: Int? {
        if let assessment = data.powerAssessment {
            return assessment.timeToFull.acceptedValue
        }
        guard isEffectivelyCharging, let minutes = detail.avgTimeToFull,
              RuntimeSample.isValid(minutes: minutes) else { return nil }
        return minutes
    }

    /// Battery charging power = pack voltage × positive battery current.
    /// Nothing is flowing into the pack when it is not charging, regardless of
    /// the adapter's whole-Mac input power.
    var batteryChargingPowerWatts: Double? {
        if let assessment = data.powerAssessment {
            return assessment.chargingPower.acceptedValue
                ?? assessment.chargingPower.observedValue
        }
        // Looks redundant against the same guard inside
        // `batteryChargingCurrentMilliamps`, but it carries an invariant the
        // inner one cannot: before the first poll lands both `data.voltage` and
        // `packVoltage` are 0, and without this the next guard returns **nil**
        // instead of 0 — which makes the whole menu-bar item disappear rather
        // than read "0W". Do not delete it as duplication.
        guard isEffectivelyCharging else { return 0 }
        guard voltageVolts.isFinite, voltageVolts > 0,
              let milliamps = batteryChargingCurrentMilliamps else { return nil }
        return voltageVolts * Double(milliamps) / 1000.0
    }

    /// The one place charging power is turned into text. The overview card and the
    /// menu-bar status item both read it here rather than each formatting the same
    /// watts their own way — two formatters would eventually disagree about the
    /// zero case, which is precisely the case a user checks against the card.
    var chargingPowerText: String {
        guard let watts = batteryChargingPowerWatts else { return "—" }
        return Self.qualifiedPowerText(
            watts: watts,
            quality: data.powerAssessment?.chargingPower.valueQuality
        )
    }

    var isChargingPowerEstimated: Bool {
        guard let assessment = data.powerAssessment else { return false }
        return assessment.chargingPower.acceptedValue == nil
            && assessment.chargingPower.observedValue != nil
    }

    /// Same value with the space closed up, for the menu-bar title where every
    /// point of width pushes the other status items along.
    var chargingPowerCompactText: String? {
        guard let watts = batteryChargingPowerWatts else { return nil }
        let normalized = watts < PowerFlow.minimumMeaningfulWatts ? 0 : watts
        if normalized == 0 { return "0W" }
        return data.powerAssessment?.chargingPower.valueQuality?.isInferred == true
            ? LNum("≈%.1fW", normalized)
            : LNum("%.1fW", normalized)
    }

    static func qualifiedPowerText(
        watts: Double,
        quality: PowerValueQuality?
    ) -> String {
        let normalized = abs(watts) < PowerFlow.minimumMeaningfulWatts ? 0 : watts
        switch quality {
        case .fitted:
            return LNum(dashboardText("shell.fitted_watts"), normalized)
        case .estimated:
            return LNum(dashboardText("shell.observed_watts"), normalized)
        case .stable:
            return LNum(dashboardText("shell.stable_watts"), normalized)
        case nil:
            return LNum("%.1f W", normalized)
        }
    }

    /// Current cards print a bare figure at every other quality — the gauge's own
    /// milliamps need no qualifier — so this only labels the fitted case. Without
    /// it a host-load inference would be indistinguishable from a measurement,
    /// which is the one distinction the reading has to carry.
    static func qualifiedCurrentText(milliamps: Int, isFitted: Bool) -> String {
        isFitted
            ? LNum(dashboardText("shell.fitted_milliamps"), milliamps)
            : LNum("%d mA", milliamps)
    }

    /// The card value for one accumulator-derived window average. `.partial`
    /// prints the same figure as `.measured` because it is the same kind of
    /// measurement — only the hint says the span was shorter, so the number is
    /// never dressed up as a full window.
    static func averagePowerText(_ state: SystemLoadAverageState) -> String {
        guard let point = state.point else { return "—" }
        return LNum(dashboardText("shell.measured_watts"), point.watts)
    }

    /// The subtitle under a window-average card: the normal wording once the
    /// span earned the window's name, and the honest coverage while it has not.
    static func averagePowerHint(_ state: SystemLoadAverageState) -> String {
        switch state {
        case .measured:
            return dashboardText("shell.computer_average_power_hint")
        case let .partial(point):
            let minutes = Int((Double(point.gaugeSampleCount) / 60).rounded())
            return minutes >= 1
                ? LNum(dashboardText("shell.computer_average_power_partial_minutes"), minutes)
                : LNum(dashboardText("shell.computer_average_power_partial_seconds"),
                       Int(point.gaugeSampleCount))
        case .collecting:
            return dashboardText("shell.computer_average_power_collecting")
        case .unavailable:
            return dashboardText("shell.computer_average_power_unavailable")
        }
    }

    var observedAdapterInputPowerWatts: Double? {
        data.powerAssessment?.adapterInput.observedValue ?? adapterOutputPowerWatts
    }

    var observedBatteryPowerWatts: Double? {
        data.powerAssessment?.batteryPower.observedValue ?? batteryPowerWatts
    }

    var observedBatteryCurrentMilliamps: Int? {
        data.powerAssessment?.batteryFlow.observedCurrentMilliamps ?? batteryCurrentMilliamps
    }

    var usualPowerWatts: Double {
        detail.averageTelemetryPowerWatts ?? max(currentPowerWatts, 0.1)
    }

    var peakPowerWatts: Double {
        max(realtimeData.map(\.power).max() ?? 0, currentPowerWatts)
    }

    var healthPercent: Double {
        detail.systemHealthPercent ?? Double(data.maxCapacityPercent)
    }

    var rawHealthPercent: Double {
        detail.rawHealthPercent ?? Double(data.maxCapacityPercent)
    }

    var designCapacity: Int { max(detail.designCapacity, data.designCapacity) }
    var fullChargeCapacity: Int { max(detail.appleRawMaxCapacity, data.maxCapacity) }
    var currentCapacity: Int {
        guard detail.presentRawFields.contains("AppleRawCurrentCapacity") else { return 0 }
        let raw = detail.appleRawCurrentCapacity
        guard fullChargeCapacity > 0 else { return max(0, raw) }
        return min(max(0, raw), fullChargeCapacity)
    }
    var usedSinceFull: Int { max(0, fullChargeCapacity - currentCapacity) }
    /// The consumer-facing difference between the original design and today's FCC.
    /// When Qmax is trustworthy it is split below into charge that is still present
    /// but outside the usable voltage window, and true learned chemical loss.
    var longTermCapacityGap: Int { max(0, designCapacity - fullChargeCapacity) }

    /// Qmax is useful for the split only when it sits between FCC and design.
    /// Outside that interval it is stale/incompatible, so the UI keeps the total
    /// gap intact instead of presenting a confident but false decomposition.
    var qmaxCapacityForBreakdown: Int? {
        guard let qmax = detail.qmax.filter({ $0 > 0 }).min(),
              fullChargeCapacity > 0,
              designCapacity > 0,
              qmax >= fullChargeCapacity,
              qmax <= designCapacity else { return nil }
        return qmax
    }

    var inaccessibleCapacity: Int? {
        qmaxCapacityForBreakdown.map { max(0, $0 - fullChargeCapacity) }
    }

    var truePermanentLoss: Int? {
        qmaxCapacityForBreakdown.map { max(0, designCapacity - $0) }
    }

    var designEnergyWh: Double? { specification?.designEnergyWh }
    var currentFullEnergyWh: Double? {
        guard let designEnergyWh, designCapacity > 0, fullChargeCapacity > 0 else { return nil }
        return designEnergyWh * Double(fullChargeCapacity) / Double(designCapacity)
    }
    var remainingEnergyWh: Double? {
        guard detail.presentRawFields.contains("AppleRawCurrentCapacity"),
              let designEnergyWh, designCapacity > 0, currentCapacity > 0 else { return nil }
        return designEnergyWh * Double(currentCapacity) / Double(designCapacity)
    }
    var unplugEstimateMinutes: Int? {
        guard let remainingEnergyWh, currentPowerWatts > 0.1 else { return nil }
        let minutes = max(1, Int((remainingEnergyWh / currentPowerWatts * 60).rounded()))
        return RuntimeSample.isValid(minutes: minutes) ? minutes : nil
    }

    /// Valid power readings from the most recent ten minutes. Requiring at
    /// least five readings prevents a few instantaneous values from being
    /// presented as a stable estimate. Timestamps are kept here so the help
    /// sheet can state when the window was last refreshed instead of implying
    /// the median is a live reading.
    var recentStablePowerPoints: [RealtimeDataPoint] {
        guard let end = realtimeData.map(\.timestamp).max() else { return [] }
        let start = end.addingTimeInterval(-10 * 60)
        return realtimeData.filter {
            $0.timestamp >= start && $0.timestamp <= end && $0.power.isFinite && $0.power > 0.1
        }
    }

    var recentStablePowerSamples: [Double] {
        recentStablePowerPoints.map(\.power)
    }

    /// Read time of the newest sample that actually feeds the median.
    var latestStablePowerSampleTime: Date? {
        recentStablePowerPoints.map(\.timestamp).max()
    }

    var stablePowerWatts: Double? {
        let values = recentStablePowerSamples.sorted()
        guard values.count >= 5 else { return nil }
        let middle = values.count / 2
        if values.count.isMultiple(of: 2) {
            return (values[middle - 1] + values[middle]) / 2
        }
        return values[middle]
    }

    /// Wall-clock span the median actually covers. The window is capped at ten
    /// minutes but the floor is only five samples, so a fresh launch can produce
    /// a median from ~40 s of data. The basis line quotes this rather than always
    /// claiming ten minutes. Same `>= 5` floor as `stablePowerWatts` on purpose:
    /// a span shown next to a figure computed from a different threshold would
    /// describe samples that never fed it.
    var stablePowerSpanSeconds: Int? {
        let times = recentStablePowerPoints.map(\.timestamp)
        guard times.count >= 5, let first = times.min(), let last = times.max() else { return nil }
        return max(0, Int(last.timeIntervalSince(first).rounded()))
    }

    var stableRuntimeMinutes: Int? {
        guard let remainingEnergyWh,
              let stablePowerWatts,
              stablePowerWatts > 0.1 else { return nil }
        let minutes = max(1, Int((remainingEnergyWh / stablePowerWatts * 60).rounded()))
        return RuntimeSample.isValid(minutes: minutes) ? minutes : nil
    }

    /// Read time to quote for raw IOKit fields. The gauge's own publish time is
    /// preferred because that is when the numbers were actually produced —
    /// measured with `ioreg`, it advances once a minute, so our poll time can
    /// understate a reading's age by nearly a minute. Falls back to the poll time
    /// when the gauge does not publish `UpdateTime`.
    var rawFieldReadAt: MetricReadStamp {
        if let published = detail.gaugeUpdateTime {
            return .gauge(published, polledAt: data.lastUpdated,
                          interval: detail.gaugePublishInterval)
        }
        return .ourRead(data.lastUpdated)
    }

    /// Age of the power reading itself, not of our last poll. Bounded by the
    /// gauge's ~60 s beat plus our poll lag, which stays well inside the 120 s
    /// staleness gate below.
    var currentPowerAgeSeconds: Int {
        max(0, Int(Date().timeIntervalSince(rawFieldReadAt.at).rounded()))
    }

    var currentLoadRuntimeMinutes: Int? {
        guard currentPowerAgeSeconds <= 120 else { return nil }
        return unplugEstimateMinutes
    }

    var systemRuntimeMinutes: Int? {
        guard !data.isOnAC,
              let minutes = data.timeRemainingMinutes,
              RuntimeSample.isValid(minutes: minutes) else { return nil }
        return minutes
    }

    var displayedRuntimeMinutes: Int? {
        data.isOnAC ? unplugEstimateMinutes : data.timeRemainingMinutes
    }

    var temperatureHistoryText: String {
        guard detail.minimumTemperature != 0 || detail.maximumTemperature != 0 else {
            return dashboardText("p.history_learning")
        }
        return "\(detail.minimumTemperature)–\(detail.maximumTemperature)°C"
    }

    var voltageVolts: Double {
        if detail.packVoltage > 0 { return Double(detail.packVoltage) / 1000.0 }
        return data.voltage
    }

    var voltageHistoryText: String {
        guard detail.minimumPackVoltage > 0, detail.maximumPackVoltage > 0 else {
            return dashboardText("p.history_learning")
        }
        return LNum("%.2f–%.2f V", Double(detail.minimumPackVoltage) / 1000,
                    Double(detail.maximumPackVoltage) / 1000)
    }
}
