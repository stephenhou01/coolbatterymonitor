import Foundation

/// Product-level verdict for whether external power is connected.
///
/// The raw signals update on different clocks, so keeping only a Bool loses the
/// information needed to resolve contradictions. The winning source and its
/// source-aligned timestamp stay attached for tests and technical diagnostics.
struct PowerConnectionResolution: Equatable {
    enum State: Equatable {
        case connected
        case disconnected
        case unknown
    }

    enum Source: Equatable {
        case externalConnected
        case inputPower
        case chargingCurrent
    }

    let state: State
    let source: Source?
    let decidedAt: Date?
    let hasConflict: Bool
}

/// One atomic set of raw connection signals read by `BatteryService`.
struct PowerConnectionInput: Equatable {
    let externalConnected: Bool?
    let systemPowerInMilliwatts: Int?
    let systemPowerInAccumulatorCount: Int64?
    /// Positive means energy is entering the pack. Negative does not imply that
    /// the adapter is absent: Macs can discharge the pack while still plugged in.
    let batteryPowerWatts: Double?
    let gaugeUpdateTime: Date?
    let polledAt: Date
}

/// Reconciles connection signals by their last *real* update rather than by the
/// ten-second time at which the app happened to read them.
struct PowerConnectionResolver {
    private struct Evidence: Equatable {
        let state: PowerConnectionResolution.State
        let source: PowerConnectionResolution.Source
        let updatedAt: Date

        var tiePriority: Int {
            switch source {
            case .externalConnected: return 3
            case .inputPower: return 2
            case .chargingCurrent: return 1
            }
        }
    }

    /// The same half-watt dead band used for battery direction. It rejects the
    /// measured 15 mW false-positive SystemPowerIn frame while accepting any
    /// physically meaningful whole-computer adapter input.
    static let minimumConnectedPowerWatts = DashboardMetricSnapshot.chargeDirectionDeadBandWatts

    private var lastExternalConnected: Bool?
    private var externalEvidence: Evidence?

    private var lastSystemPowerInMilliwatts: Int?
    private var lastSystemPowerInAccumulatorCount: Int64?
    private var inputPowerEvidence: Evidence?

    private var lastBatteryPowerWatts: Double?
    private var lastGaugeUpdateTime: Date?
    private var chargingCurrentEvidence: Evidence?

    mutating func resolve(_ input: PowerConnectionInput) -> PowerConnectionResolution {
        updateExternalEvidence(input)
        updateInputPowerEvidence(input)
        updateChargingCurrentEvidence(input)

        let candidates = [externalEvidence, inputPowerEvidence, chargingCurrentEvidence].compactMap { $0 }
        let winner = candidates.max { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
            return lhs.tiePriority < rhs.tiePriority
        }

        let currentSignals = [
            input.externalConnected,
            connectedIfMeaningfulPower(input.systemPowerInMilliwatts),
            connectedIfMeaningfulCharge(input.batteryPowerWatts),
        ].compactMap { $0 }

        return PowerConnectionResolution(
            state: winner?.state ?? .unknown,
            source: winner?.source,
            decidedAt: winner?.updatedAt,
            hasConflict: currentSignals.contains(true) && currentSignals.contains(false)
        )
    }

    private mutating func updateExternalEvidence(_ input: PowerConnectionInput) {
        guard let value = input.externalConnected else { return }
        guard lastExternalConnected == nil || lastExternalConnected != value else { return }
        lastExternalConnected = value
        externalEvidence = Evidence(
            state: value ? .connected : .disconnected,
            source: .externalConnected,
            updatedAt: input.polledAt
        )
    }

    private mutating func updateInputPowerEvidence(_ input: PowerConnectionInput) {
        let didUpdate: Bool
        if let count = input.systemPowerInAccumulatorCount {
            didUpdate = lastSystemPowerInAccumulatorCount == nil
                || lastSystemPowerInAccumulatorCount != count
            lastSystemPowerInAccumulatorCount = count
        } else {
            didUpdate = lastSystemPowerInMilliwatts == nil
                || lastSystemPowerInMilliwatts != input.systemPowerInMilliwatts
        }
        lastSystemPowerInMilliwatts = input.systemPowerInMilliwatts

        guard didUpdate,
              connectedIfMeaningfulPower(input.systemPowerInMilliwatts) == true else { return }
        inputPowerEvidence = Evidence(
            state: .connected,
            source: .inputPower,
            updatedAt: input.polledAt
        )
    }

    private mutating func updateChargingCurrentEvidence(_ input: PowerConnectionInput) {
        let didUpdate: Bool
        let updatedAt: Date
        if let gaugeTime = input.gaugeUpdateTime {
            didUpdate = lastGaugeUpdateTime == nil || lastGaugeUpdateTime != gaugeTime
            lastGaugeUpdateTime = gaugeTime
            updatedAt = gaugeTime
        } else {
            didUpdate = lastBatteryPowerWatts == nil
                || lastBatteryPowerWatts != input.batteryPowerWatts
            updatedAt = input.polledAt
        }
        lastBatteryPowerWatts = input.batteryPowerWatts

        guard didUpdate,
              connectedIfMeaningfulCharge(input.batteryPowerWatts) == true else { return }
        chargingCurrentEvidence = Evidence(
            state: .connected,
            source: .chargingCurrent,
            updatedAt: updatedAt
        )
    }

    private func connectedIfMeaningfulPower(_ milliwatts: Int?) -> Bool? {
        guard let milliwatts,
              Double(milliwatts) / 1000.0 > Self.minimumConnectedPowerWatts else { return nil }
        return true
    }

    private func connectedIfMeaningfulCharge(_ watts: Double?) -> Bool? {
        guard let watts, watts > Self.minimumConnectedPowerWatts else { return nil }
        return true
    }
}

/// Who is powering whom, right now.
///
/// ## Why this is not built on `PowerTelemetryData`
///
/// The first version of this type read `SystemPowerIn` / `BatteryPower` /
/// `SystemLoad`, because those three satisfy
/// `systemPowerIn − batteryPower = systemLoad` exactly and so the arrows were
/// guaranteed to add up. That guarantee turned out to be worthless: the relation
/// is an identity Apple computes, so it holds just as exactly when the numbers
/// are wrong. A 40-sample run on AC (`QATests/Personal/Evidence/Telemetry/telemetry-plugged-*.log`)
/// caught all three fields misreporting:
///
///     t=81  SystemLoad = 1499 mW          BatteryData.SystemPower = 9.20 W
///     t=42  SystemPowerIn = 15 mW         ExternalConnected = true, machine running
///     t=0   BatteryPower = −3380 mW       Amperage × Voltage = −10160 mW
///
/// A Mac with its display on does not run at 1.5 W. The group is internally
/// consistent and externally false, which is the worst combination available:
/// it drew a battery-powered Mac while the adapter was charging, and an adapter
/// charging the battery while the pack was draining.
///
/// ## What it is built on instead
///
/// The signed battery current from the gauge's coulomb counter, times pack
/// voltage. That is the same field the dashboard's "current" row displays, so
/// the diagram and that row cannot contradict each other — the failure the
/// telemetry version shipped. The adapter's two edges are then reconstructed
/// from conservation against total system power rather than read from
/// `SystemPowerIn`, which is unreliable on AC.
struct PowerFlow: Equatable {
    /// Where the numbers came from, so the UI can say so rather than implying
    /// every Mac reports the same fields.
    enum Origin: Equatable {
        /// A signed battery current was available: every edge is grounded.
        case measured
        /// Direction is known from topology and the wattage is explicitly a
        /// short-lived estimate awaiting the stable Gauge window.
        case estimated
        /// No current field at all. Total draw is still known, but which side is
        /// supplying it is not, so the battery edge is omitted rather than guessed.
        case partial
    }

    /// Adapter power feeding the machine — total draw minus whatever the battery
    /// is contributing. nil when nothing is plugged in.
    let adapterToMac: Double?
    /// Charge flowing into the battery. nil unless the battery is actually taking
    /// charge.
    let adapterToBattery: Double?
    /// Battery discharge feeding the machine. nil unless the battery is actually
    /// giving power back — which happens while plugged in more often than the
    /// `IsCharging` flag suggests.
    let batteryToMac: Double?
    /// What the whole machine is drawing.
    let macConsumption: Double?
    /// The adapter's rated wattage, for the node label. nil when unplugged.
    let adapterRatedWatts: Int?
    /// Connection and rating are deliberately independent. AdapterDetails can
    /// temporarily omit Watts while newer power/current evidence proves that the
    /// cable is attached.
    let adapterConnectionState: PowerConnectionResolution.State
    let origin: Origin

    /// Below this, a reading is noise rather than a flow: the gauge reports tiny
    /// non-zero values while idle, and drawing a 0.0 W arrow is worse than
    /// drawing none.
    static let minimumMeaningfulWatts = 0.05

    static func resolve(_ s: DashboardMetricSnapshot) -> PowerFlow {
        if s.data.powerAssessment?.connection.phase == .conflict {
            return PowerFlow(
                adapterToMac: nil, adapterToBattery: nil, batteryToMac: nil,
                macConsumption: s.qualifiedCurrentPowerWatts.flatMap(positive),
                adapterRatedWatts: nil, adapterConnectionState: .unknown,
                origin: .partial
            )
        }
        let connectionState = s.data.powerConnectionResolution?.state
            ?? (s.data.isOnAC ? .connected : .disconnected)
        let ratedWatts = s.data.chargerWattage > 0 ? s.data.chargerWattage : nil
        let load = s.qualifiedCurrentPowerWatts.map { max(0, $0) }

        // Off the adapter there is exactly one thing that can be powering the
        // machine, and it is not a measurement question. Deriving this edge from
        // the pack current instead was wrong twice over: the reading lags a plug
        // event by up to a gauge tick and can still be *positive* seconds after
        // the cable is out (measured +2.88 A while unplugged), which blanked the
        // whole diagram; and even when the sign is right the pack rail and the
        // system rail disagree by a couple of watts, so the one inbound arrow did
        // not match the number on the Mac node (8.6 W in, 11.1 W consumed).
        if connectionState == .unknown {
            return PowerFlow(
                adapterToMac: nil,
                adapterToBattery: nil,
                batteryToMac: nil,
                macConsumption: load.flatMap(positive),
                adapterRatedWatts: nil,
                adapterConnectionState: .unknown,
                origin: .partial
            )
        }

        guard connectionState == .connected else {
            let quality = s.data.powerAssessment?.batteryPower.valueQuality
                ?? s.currentPowerQuality
            return PowerFlow(
                adapterToMac: nil,
                adapterToBattery: nil,
                batteryToMac: load.flatMap(positive),
                macConsumption: load.flatMap(positive),
                adapterRatedWatts: nil,
                adapterConnectionState: .disconnected,
                origin: quality?.isInferred == true ? .estimated
                    : (s.batteryPowerWatts == nil ? .partial : .measured)
            )
        }

        // Connection can be known before the next distinct gauge frame, and a
        // PD contract can be visibly unstable even while some fields retain
        // plausible numbers. Keep the topology visible but do not animate an
        // unconfirmed direction or label it with a settled wattage.
        if let assessment = s.data.powerAssessment,
           ((assessment.batteryFlow.phase != .stable
                && assessment.batteryPower.valueQuality?.isInferred != true)
            || assessment.supply.phase == .unstable
            || assessment.supply.phase == .conflict) {
            return PowerFlow(
                adapterToMac: nil,
                adapterToBattery: nil,
                batteryToMac: nil,
                macConsumption: load.flatMap(positive),
                adapterRatedWatts: ratedWatts,
                adapterConnectionState: .connected,
                origin: .partial
            )
        }

        guard let batteryWatts = s.batteryPowerWatts else {
            // Total draw is still real; the adapter must be covering it if one is
            // attached. The battery edge stays absent rather than assumed zero.
            return PowerFlow(
                adapterToMac: load.flatMap(positive),
                adapterToBattery: nil,
                batteryToMac: nil,
                macConsumption: load.flatMap(positive),
                adapterRatedWatts: ratedWatts,
                adapterConnectionState: .connected,
                origin: .partial
            )
        }

        // Discharge is clamped to total draw. The pack reading and the system
        // power reading come off different rails and disagree by a watt or two
        // (measured 11.70 vs 9.20 at t=81); without the clamp the battery would
        // be drawn supplying more than the machine consumes, and the two inbound
        // arrows would visibly fail to sum to the Mac's number.
        let charge = max(0, batteryWatts)
        guard let load else {
            return PowerFlow(
                adapterToMac: nil, adapterToBattery: nil, batteryToMac: nil,
                macConsumption: nil, adapterRatedWatts: ratedWatts,
                adapterConnectionState: .connected, origin: .partial
            )
        }
        let discharge = min(max(0, -batteryWatts), load)

        return PowerFlow(
            adapterToMac: positive(load - discharge),
            adapterToBattery: positive(charge),
            batteryToMac: positive(discharge),
            macConsumption: positive(load),
            adapterRatedWatts: ratedWatts,
            adapterConnectionState: .connected,
            origin: s.data.powerAssessment?.batteryPower.valueQuality?.isInferred == true
                ? .estimated : .measured
        )
    }

    private static func positive(_ watts: Double) -> Double? {
        guard watts.isFinite, watts >= minimumMeaningfulWatts else { return nil }
        return watts
    }

    /// True when nothing is moving in either direction — a freshly woken Mac
    /// before the gauge has published, for instance.
    var isIdle: Bool {
        adapterToMac == nil && adapterToBattery == nil && batteryToMac == nil
    }
}
