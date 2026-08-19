import Foundation

enum EvidencePhase: String, Codable, Equatable, Sendable {
    case unavailable
    case observing
    case estimated
    case corroborating
    case stable
    case conflict
    case unstable
    case stale
}

enum EvidenceConfidence: Int, Codable, Equatable, Comparable, Sendable {
    case none = 0
    case conflict = 30
    case observed = 60
    case estimated = 70
    case corroborated = 80
    case confirmed = 95

    static func < (lhs: EvidenceConfidence, rhs: EvidenceConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum EvidenceOrigin: String, Codable, Equatable, Sendable {
    case externalConnected
    case batteryGauge
    case systemPowerIn
    case voltageTimesCurrentIn
    case batteryDataSystemPower
    case telemetrySystemLoad
    case conservationDerived
    case topology
    case previousSystemLoad
    case batteryVoltageTimesCurrent
    /// Battery current inferred as host load ÷ pack voltage, for the window where
    /// the gauge has not republished `Amperage` yet. Marks its values `.fitted`.
    case systemLoadDerivedCurrent
}

/// The quality labels exposed to product surfaces and persisted history.
/// Internal evidence phases remain more detailed so the resolver can still
/// arbitrate conflicts without leaking every intermediate state into the UI.
///
/// `fitted` is the weakest of the three: the figure is inferred from the Mac's
/// own load divided by pack voltage, because the gauge does not republish
/// `Amperage` for up to a minute after the cable moves. It is not a battery-side
/// measurement at all, so it ranks below `estimated`, which is at least computed
/// from a current the gauge actually reported.
enum PowerValueQuality: String, Codable, Equatable, Sendable, Comparable {
    case fitted
    case estimated
    case stable

    /// Strength order, used by both the UI and archive merging so "which of these
    /// two is weaker" is answered in exactly one place.
    private var rank: Int {
        switch self {
        case .fitted: return 0
        case .estimated: return 1
        case .stable: return 2
        }
    }

    static func < (lhs: PowerValueQuality, rhs: PowerValueQuality) -> Bool {
        lhs.rank < rhs.rank
    }

    /// Anything short of a settled measurement. Callers that used to test
    /// `== .estimated` to mean "not settled" must use this instead: that test
    /// silently reclassified `.fitted` as measured, which is the opposite of what
    /// the label exists to say.
    var isInferred: Bool { self != .stable }
}

enum EvidenceBlocker: String, Codable, Equatable, Sendable {
    case waitingForConnection
    case waitingForGaugeFrame
    case waitingForSourceAgreement
    case waitingForPDQuiet
    case sourceConflict
    case staleGauge
    case pdReset
    case contractChanged
    case capacityRecalibration
    case refreshPaused
}

struct QualifiedMetric<Value: Equatable>: Equatable {
    let observedValue: Value?
    let acceptedValue: Value?
    let phase: EvidencePhase
    let confidence: EvidenceConfidence
    let origin: EvidenceOrigin?
    let observedAt: Date?
    let earliestReadyAt: Date?
    let receivedFrames: Int
    let requiredFrames: Int
    let blockers: [EvidenceBlocker]

    static func unavailable(_ blockers: [EvidenceBlocker] = []) -> Self {
        .init(observedValue: nil, acceptedValue: nil, phase: .unavailable,
              confidence: .none, origin: nil, observedAt: nil,
              earliestReadyAt: nil, receivedFrames: 0, requiredFrames: 0,
              blockers: blockers)
    }

    /// The single place a quality label is produced. A value derived from host
    /// load rather than from a gauge-reported current is labelled `.fitted` so the
    /// card cannot present an inference as a measurement.
    var valueQuality: PowerValueQuality? {
        if acceptedValue != nil, phase == .stable { return .stable }
        guard observedValue != nil else { return nil }
        return origin == .systemLoadDerivedCurrent ? .fitted : .estimated
    }
}

enum ConnectionTarget: String, Codable, Equatable, Sendable {
    case connected
    case disconnected
    case unknown
}

struct ConnectionAssessment: Equatable {
    let target: ConnectionTarget
    let phase: EvidencePhase
    let confidence: EvidenceConfidence
    let observedAt: Date
    let earliestReadyAt: Date?
    let blockers: [EvidenceBlocker]
}

enum BatteryFlowState: String, Codable, Equatable, Sendable {
    case charging
    case holding
    case discharging
    case confirming
    case conflict
    case unavailable
}

struct BatteryFlowAssessment: Equatable {
    let state: BatteryFlowState
    let phase: EvidencePhase
    let confidence: EvidenceConfidence
    let observedCurrentMilliamps: Int?
    let observedPowerWatts: Double?
    let observedAt: Date?
    let earliestReadyAt: Date?
    let receivedFrames: Int
    let requiredFrames: Int
    let blockers: [EvidenceBlocker]
    /// Host load ÷ pack voltage, populated only while the direction is known but
    /// the gauge has not republished `Amperage` for this power epoch yet.
    ///
    /// Deliberately not folded into `observedCurrentMilliamps`: that field is the
    /// gauge's own words, and consumers gate on it precisely because of that —
    /// `batteryCurrentMilliamps` publishes it once the phase reaches `.stable`,
    /// which would hand an inferred number to callers expecting a measurement.
    let fittedCurrentMilliamps: Int?
    /// Pack voltage × `fittedCurrentMilliamps`, kept beside it so the discharge
    /// power card and the discharge current card cannot disagree about the same
    /// sample.
    let fittedPowerWatts: Double?

    init(
        state: BatteryFlowState,
        phase: EvidencePhase,
        confidence: EvidenceConfidence,
        observedCurrentMilliamps: Int?,
        observedPowerWatts: Double?,
        observedAt: Date?,
        earliestReadyAt: Date?,
        receivedFrames: Int,
        requiredFrames: Int,
        blockers: [EvidenceBlocker],
        fittedCurrentMilliamps: Int? = nil,
        fittedPowerWatts: Double? = nil
    ) {
        self.state = state
        self.phase = phase
        self.confidence = confidence
        self.observedCurrentMilliamps = observedCurrentMilliamps
        self.observedPowerWatts = observedPowerWatts
        self.observedAt = observedAt
        self.earliestReadyAt = earliestReadyAt
        self.receivedFrames = receivedFrames
        self.requiredFrames = requiredFrames
        self.blockers = blockers
        self.fittedCurrentMilliamps = fittedCurrentMilliamps
        self.fittedPowerWatts = fittedPowerWatts
    }
}

enum SupplyState: String, Codable, Equatable, Sendable {
    case stable
    case limited
    case negotiating
    case unstable
    case unavailable
}

struct SupplyAssessment: Equatable {
    let state: SupplyState
    let phase: EvidencePhase
    let confidence: EvidenceConfidence
    let observedAt: Date
    let earliestReadyAt: Date?
    let blockers: [EvidenceBlocker]
}

enum PowerMeasurementStage: String, Codable, Equatable, Sendable {
    case syncing
    case currentChanging
    case stabilizing
    case directionConfirmed
    case stable
    case conflict
    case unavailable
}

/// User-facing progress for the current power-source epoch. Stable battery
/// power requires two real Gauge frames after the three-second topology gate;
/// the one-second UI clock never advances frame confirmation by itself. The
/// longer capacity span remains available only for measured charge-speed
/// calibration.
struct PowerMeasurementProgress: Equatable {
    static let targetCapacitySpan: TimeInterval = ChargeSpeedEstimate.measurementWindowSeconds
    static let minimumVerifiedCapacitySpan: TimeInterval = ChargeSpeedEstimate.minimumWindowSeconds

    let stage: PowerMeasurementStage
    let connectionStartedAt: Date?
    let capacityBaselineGaugeAt: Date?
    let validDirectionFrames: Int
    let verifiedCapacitySpan: TimeInterval
    let targetCapacitySpan: TimeInterval
    let expectedCompletionAt: Date?
    let isGaugeFresh: Bool

    func displayProgress(at now: Date) -> Double? {
        if stage == .stable { return 1 }
        return min(0.95, max(0, Double(validDirectionFrames) / 2))
    }

    func displayElapsed(at now: Date) -> TimeInterval {
        guard let baseline = capacityBaselineGaugeAt else { return 0 }
        if stage == .stable { return min(targetCapacitySpan, verifiedCapacitySpan) }
        return min(targetCapacitySpan - 1, max(verifiedCapacitySpan, now.timeIntervalSince(baseline)))
    }
}

struct PowerAssessment: Equatable {
    let epochID: UInt64
    let observedAt: Date
    let connection: ConnectionAssessment
    let batteryFlow: BatteryFlowAssessment
    let supply: SupplyAssessment
    let measurementProgress: PowerMeasurementProgress
    let adapterInput: QualifiedMetric<Double>
    let batteryPower: QualifiedMetric<Double>
    let chargingPower: QualifiedMetric<Double>
    let chargeSpeed: QualifiedMetric<ChargeSpeedEstimate>
    let timeToFull: QualifiedMetric<Int>
    let systemLoad: QualifiedMetric<Double>

    var legacyConnectionResolution: PowerConnectionResolution {
        let state: PowerConnectionResolution.State
        switch connection.target {
        case .connected: state = .connected
        case .disconnected: state = .disconnected
        case .unknown: state = .unknown
        }
        return PowerConnectionResolution(
            state: state,
            source: .externalConnected,
            decidedAt: connection.observedAt,
            hasConflict: connection.phase == .conflict
        )
    }

}

struct PowerAssessmentInput: Equatable {
    let externalConnected: Bool?
    let rawExternalConnected: Bool?
    let adapterDetailsPresent: Bool
    let adapterRatedWatts: Int?
    let isCharging: Bool
    let isFullyCharged: Bool
    let gaugeUpdateTime: Date?
    let learnedGaugeInterval: TimeInterval?
    let currentPercent: Int
    let fullChargeCapacity: Int?
    let avgTimeToFullMinutes: Int?
    let rawCurrentCapacity: Int?
    let rawMaxCapacity: Int?
    let batteryCurrentMilliamps: Int?
    let batteryVoltageVolts: Double?
    let systemPowerInWatts: Double?
    let systemVoltageInVolts: Double?
    let systemCurrentInAmps: Double?
    let systemPowerInAccumulatorCount: Int64?
    let systemPowerWatts: Double?
    let systemLoadWatts: Double?
    let portControllers: [BatteryPortControllerDetail]
    /// True only after ExternalConnected has remained unchanged for three
    /// seconds in the one-second probe. It unlocks short-lived transition
    /// estimates but never advances Gauge evidence.
    var transitionEstimateReady: Bool = false
    /// Selected transition fields were reread without accepting a complete new
    /// Gauge frame. Values from this pass may be estimated, never requalified as
    /// stable merely because two cached system fields still agree.
    var isTransitionProbe: Bool = false
    let polledAt: Date
}

/// Stateful, deterministic evidence resolver. Ten-second rereads never advance
/// a Gauge-based verdict unless `GaugeUpdateTime` itself advances.
struct PowerAssessmentResolver {
    static let flowDeadBandWatts = 0.5
    static let meaningfulInputWatts = 0.5
    static let pdQuietSeconds: TimeInterval = 30
    static let observationGapSeconds: TimeInterval = 25

    private struct GaugeFrame: Equatable {
        let at: Date
        let rawCurrentCapacity: Int
        let rawMaxCapacity: Int
        let voltage: Double

        var correctedCapacity: Int { rawCurrentCapacity - rawMaxCapacity }
    }

    private var epochID: UInt64 = 0
    private var lastExternalConnected: Bool?
    private var connectionStartedAt: Date?
    /// The probe timestamp at which a real attach/detach topology change was
    /// first observed. It stays nil for cold start and non-topology epoch resets,
    /// where no physical plug/unplug timestamp is known.
    private var topologyChangedAt: Date?
    private var lastGaugeUpdateTime: Date?
    private var epochExcludedGaugeTime: Date?
    private var lastFlowCandidate: BatteryFlowState?
    private var validDirectionFrames = 0
    private var lastDirectionFrameAt: Date?
    private var hasFreshPositiveEvidence = false
    private var capacityDirectionConflict = false
    private var gaugeFrames: [GaugeFrame] = []
    private var lastPollAt: Date?
    private var lastContractFingerprint: String?
    private var lastPDAnomalyAt: Date?
    private var portBaselines: [Int: BatteryPortControllerDetail] = [:]
    private var directDerivedAgreementFrames = 0
    private var limitedFrames = 0
    private var lastInputAccumulatorCount: Int64?
    private var hasSeenUnidentifiedInputFrame = false
    private var probeDetectedInterruption = false
    /// The last system-load result that had an accepted value, kept whole rather
    /// than as a bare number. A one-second probe between gauge frames is not a
    /// new estimate — it is a restatement of this frame — so it has to be able
    /// to replay the original phase, confidence and origin instead of
    /// downgrading everything it touches to "estimated".
    private var lastQualifiedSystemLoad: (
        watts: Double,
        observedAt: Date,
        epochID: UInt64,
        phase: EvidencePhase,
        confidence: EvidenceConfidence,
        origin: EvidenceOrigin?,
        receivedFrames: Int
    )?

    mutating func observeProbe(at observedAt: Date) {
        if let lastPollAt,
           observedAt.timeIntervalSince(lastPollAt) > Self.observationGapSeconds {
            probeDetectedInterruption = true
            lastQualifiedSystemLoad = nil
        }
        lastPollAt = observedAt
    }

    mutating func resolve(_ input: PowerAssessmentInput) -> PowerAssessment {
        let gap = lastPollAt.map { input.polledAt.timeIntervalSince($0) } ?? 0
        let interrupted = probeDetectedInterruption || gap > Self.observationGapSeconds
        probeDetectedInterruption = false
        lastPollAt = input.polledAt

        let portDelta = updatePortEvidence(input.portControllers)
        let rapidPortChange = portDelta.attach > 0 && portDelta.detach > 0
        let explicitChanged = lastExternalConnected != nil
            && lastExternalConnected != input.externalConnected
        let explicitTarget: ConnectionTarget = input.externalConnected.map {
            $0 ? .connected : .disconnected
        } ?? .unknown
        let unresolvedRapidPortChange = rapidPortChange && !explicitChanged
        let target: ConnectionTarget = unresolvedRapidPortChange ? .unknown : explicitTarget

        let contractFingerprint = input.adapterDetailsPresent
            ? "\(input.adapterRatedWatts ?? 0)"
            : nil
        let contractChanged = lastContractFingerprint != nil
            && lastContractFingerprint != contractFingerprint
        let hardResetBurst = portDelta.hardReset >= 3
        let pdFailure = portDelta.capabilityMismatch > 0
            || (portDelta.hardReset > 0 && portDelta.hasElectionFailure)
        let interruptedConnectedEpoch = interrupted && lastExternalConnected == true
        let newEpoch = lastExternalConnected == nil || explicitChanged || rapidPortChange
            || interruptedConnectedEpoch || hardResetBurst || pdFailure || contractChanged
        if newEpoch {
            if let cached = lastQualifiedSystemLoad,
               cached.epochID != epochID || rapidPortChange || interrupted
                || hardResetBurst || pdFailure || (contractChanged && !explicitChanged) {
                lastQualifiedSystemLoad = nil
            }
            let gaugeBeforeEpoch = lastGaugeUpdateTime
            epochID &+= 1
            resetEpochEvidence()
            epochExcludedGaugeTime = gaugeBeforeEpoch
            topologyChangedAt = explicitChanged || rapidPortChange ? input.polledAt : nil
            connectionStartedAt = target == .connected ? input.polledAt : nil
        } else if target == .connected, connectionStartedAt == nil {
            connectionStartedAt = input.polledAt
        }
        if let external = input.externalConnected { lastExternalConnected = external }
        if target == .connected { lastContractFingerprint = contractFingerprint }
        else {
            lastContractFingerprint = nil
            connectionStartedAt = nil
        }

        let rawConflict = input.externalConnected != nil
            && input.rawExternalConnected != nil
            && input.externalConnected != input.rawExternalConnected
        let adapterConflict = explicitTarget == .connected && !input.adapterDetailsPresent
            && input.rawExternalConnected == false
        let connectionConflict = rawConflict || adapterConflict || unresolvedRapidPortChange
        if connectionConflict { lastQualifiedSystemLoad = nil }
        if target == .connected && (lastPDAnomalyAt == nil || newEpoch) {
            lastPDAnomalyAt = input.polledAt
        }
        if interrupted || hardResetBurst || pdFailure || contractChanged || rapidPortChange {
            lastPDAnomalyAt = input.polledAt
            directDerivedAgreementFrames = 0
        }

        let connection = ConnectionAssessment(
            target: target,
            phase: connectionConflict ? .conflict : (target == .unknown ? .observing : .stable),
            confidence: connectionConflict ? .conflict : (target == .unknown ? .none : .confirmed),
            observedAt: input.polledAt,
            earliestReadyAt: connectionConflict ? input.polledAt.addingTimeInterval(10) : nil,
            blockers: connectionConflict ? [.sourceConflict] : (target == .unknown ? [.waitingForConnection] : [])
        )

        let direct = nonnegative(input.systemPowerInWatts)
        let vi = input.systemVoltageInVolts.flatMap { voltage in
            input.systemCurrentInAmps.flatMap { current in nonnegative(voltage * current) }
        }
        let meaningfulDirect = meaningful(direct)
        let meaningfulVI = meaningful(vi)
        // Zero is a known telemetry failure mode. Two zeros are not two
        // corroborating sources, and a zero does not conflict with a live source.
        let directVIAgree = meaningfulDirect != nil && meaningfulVI != nil
            && agrees(meaningfulDirect!, meaningfulVI!)
        let directVIConflict = meaningfulDirect != nil && meaningfulVI != nil
            && !directVIAgree
        let inputIsUsable = (meaningfulDirect != nil || meaningfulVI != nil)
            && !directVIConflict && !pdFailure && !hardResetBurst

        let flowResult = resolveFlow(
            input, target: target, connectionConflict: connectionConflict,
            interrupted: interrupted, inputIsUsable: inputIsUsable
        )
        let flow = flowResult.flow
        let signedObservedBatteryPower = flow.observedPowerWatts
        let derived = input.systemLoadWatts.flatMap { load in
            nonnegative(load + (signedObservedBatteryPower ?? 0))
        }
        let meaningfulDerived = meaningful(derived)
        let directDerivedAgree = meaningfulDirect != nil && meaningfulDerived != nil
            && agrees(meaningfulDirect!, meaningfulDerived!)

        let isNewInputFrame: Bool
        if let frameID = input.systemPowerInAccumulatorCount {
            isNewInputFrame = frameID != lastInputAccumulatorCount
        } else {
            isNewInputFrame = !hasSeenUnidentifiedInputFrame
            hasSeenUnidentifiedInputFrame = true
        }
        if isNewInputFrame {
            lastInputAccumulatorCount = input.systemPowerInAccumulatorCount
            directDerivedAgreementFrames = directDerivedAgree
                ? directDerivedAgreementFrames + 1 : 0
            if target == .connected,
               let inputPower = meaningfulDirect,
               let load = meaningful(input.systemLoadWatts),
               inputPower + 1 < load {
                limitedFrames += 1
            } else {
                limitedFrames = 0
            }
        }

        let quietUntil = (lastPDAnomalyAt ?? input.polledAt)
            .addingTimeInterval(Self.pdQuietSeconds)
        let isQuiet = input.polledAt >= quietUntil
        let supply: SupplyAssessment
        if target != .connected {
            supply = .init(state: .unavailable, phase: .unavailable,
                           confidence: target == .disconnected ? .confirmed : .none,
                           observedAt: input.polledAt, earliestReadyAt: nil, blockers: [])
        } else if connectionConflict {
            supply = .init(state: .negotiating, phase: .conflict,
                           confidence: .conflict, observedAt: input.polledAt,
                           earliestReadyAt: nil, blockers: [.sourceConflict])
        } else if hardResetBurst || pdFailure {
            supply = .init(state: .unstable, phase: .unstable,
                           confidence: .conflict, observedAt: input.polledAt,
                           earliestReadyAt: quietUntil, blockers: [.pdReset, .waitingForPDQuiet])
        } else if directVIConflict {
            supply = .init(state: .negotiating, phase: .conflict,
                           confidence: .conflict, observedAt: input.polledAt,
                           earliestReadyAt: input.polledAt.addingTimeInterval(10),
                           blockers: [.sourceConflict, .waitingForSourceAgreement])
        } else if contractChanged || !isQuiet || !input.adapterDetailsPresent {
            supply = .init(state: .negotiating, phase: .observing,
                           confidence: directVIAgree ? .corroborated : (inputIsUsable ? .observed : .none),
                           observedAt: input.polledAt, earliestReadyAt: quietUntil,
                           blockers: contractChanged ? [.contractChanged, .waitingForPDQuiet] : [.waitingForPDQuiet])
        } else if limitedFrames >= 3
                    || (flow.state == .discharging && nearContractLimit(meaningfulDirect, rated: input.adapterRatedWatts)) {
            supply = .init(state: .limited, phase: .stable, confidence: .confirmed,
                           observedAt: input.polledAt, earliestReadyAt: nil, blockers: [])
        } else if directVIAgree || directDerivedAgreementFrames >= 2 {
            supply = .init(state: .stable, phase: .stable, confidence: .confirmed,
                           observedAt: input.polledAt, earliestReadyAt: nil, blockers: [])
        } else {
            supply = .init(state: .negotiating,
                           phase: inputIsUsable ? .observing : .unavailable,
                           confidence: inputIsUsable ? .observed : .none,
                           observedAt: input.polledAt, earliestReadyAt: nil,
                           blockers: [.waitingForSourceAgreement])
        }

        let adapterInput = resolveAdapterInput(
            target: target, connectionConflict: connectionConflict,
            supply: supply, direct: meaningfulDirect, vi: meaningfulVI,
            derived: meaningfulDerived, input: input
        )
        let batteryMetric = qualifiedBatteryPower(
            flow, target: target, input: input,
            stablePower: flowResult.stablePower,
            progress: flowResult.progress
        )
        let chargingPower = qualifiedChargingPower(
            flow, target: target, input: input,
            stablePower: flowResult.stablePower,
            progress: flowResult.progress
        )
        let loadMetric = resolveSystemLoad(
            input: input, adapterInput: adapterInput,
            signedBatteryPower: flowResult.stablePower ?? signedObservedBatteryPower
        )
        // Only a full poll actually reads the load fields, so only a full poll
        // may refresh this cache. Letting a probe's replay write itself back
        // would keep moving the cached observation time forward, and the
        // staleness limit in `freshPreviousSystemLoad` would never expire — a
        // frame the gauge stopped publishing would be restated forever.
        if let watts = loadMetric.acceptedValue, !input.isTransitionProbe {
            lastQualifiedSystemLoad = (
                watts, input.polledAt, epochID,
                loadMetric.phase, loadMetric.confidence, loadMetric.origin,
                loadMetric.receivedFrames
            )
        }
        let speedMetric = resolveChargeSpeed(
            input: input, connection: connection, supply: supply,
            flow: flow, progress: flowResult.progress,
            adapterInput: adapterInput, systemLoad: loadMetric
        )
        let timeMetric = resolveTimeToFull(
            input.avgTimeToFullMinutes,
            flow: flow,
            speedAvailable: speedMetric.acceptedValue != nil
        )

        return PowerAssessment(
            epochID: epochID, observedAt: input.polledAt,
            connection: connection, batteryFlow: flow, supply: supply,
            measurementProgress: flowResult.progress,
            adapterInput: adapterInput, batteryPower: batteryMetric,
            chargingPower: chargingPower,
            chargeSpeed: speedMetric, timeToFull: timeMetric,
            systemLoad: loadMetric
        )
    }

    private mutating func resolveFlow(
        _ input: PowerAssessmentInput,
        target: ConnectionTarget,
        connectionConflict: Bool,
        interrupted: Bool,
        inputIsUsable: Bool
    ) -> (flow: BatteryFlowAssessment, progress: PowerMeasurementProgress, stablePower: Double?) {
        let power = input.batteryCurrentMilliamps.flatMap { current in
            input.batteryVoltageVolts.map { Double(current) / 1000 * $0 }
        }
        let newGaugeFrame = input.gaugeUpdateTime != nil
            && input.gaugeUpdateTime != lastGaugeUpdateTime
        if newGaugeFrame { lastGaugeUpdateTime = input.gaugeUpdateTime }

        if target == .disconnected {
            // With the cable out the pack is the only source left, so the Mac's
            // own load is what the pack must be supplying. That makes host load ÷
            // pack voltage a usable stand-in for the current the gauge has not
            // republished yet — the window where `Amperage` sits at its pre-unplug
            // 0 for up to a minute while the card has nothing to show.
            //
            // Reads the raw input fields rather than `resolveSystemLoad`'s verdict
            // for two reasons: that verdict is resolved after this function runs,
            // and its balance branch is `max(0, -battery)` when off AC, so feeding
            // it back in here would be the battery current proving itself.
            let hostLoadWatts = meaningful(input.systemPowerWatts)
                ?? meaningful(input.systemLoadWatts)
            let fitted: (milliamps: Int, watts: Double)? = {
                // A one-second probe reads only ExternalConnected and UpdateTime,
                // so its load fields are whatever the last full poll left behind.
                // Fitting off those would dress a stale number up as this
                // moment's host load — the same reason `resolveSystemLoad` gives
                // probes their own replay branch and `lastQualifiedSystemLoad` is
                // only ever written on a full poll.
                guard !input.isTransitionProbe else { return nil }
                // Only stands in for a *missing* reading. Once the gauge has
                // published inside this epoch its number wins, even if the two
                // disagree.
                guard input.gaugeUpdateTime.map(isGaugeFrameInCurrentEpoch) != true,
                      let load = hostLoadWatts, load > 0,
                      let voltage = input.batteryVoltageVolts, voltage > 0
                else { return nil }
                let milliamps = Int((load / voltage * 1000).rounded())
                guard milliamps > 0 else { return nil }
                return (milliamps, load)
            }()
            let learnedPeriod = min(120, max(30, input.learnedGaugeInterval ?? 60))
            let gaugeTTL = learnedPeriod + 20
            let freshFrame = newGaugeFrame
                && input.gaugeUpdateTime.map(isGaugeFrameInCurrentEpoch) == true
                && input.gaugeUpdateTime.map {
                    input.polledAt.timeIntervalSince($0) <= gaugeTTL * 2
                } == true
            var recalibrated = false
            if freshFrame, input.transitionEstimateReady,
               let gaugeAt = input.gaugeUpdateTime,
               let rawCurrent = input.rawCurrentCapacity,
               let rawMax = input.rawMaxCapacity,
               let voltage = input.batteryVoltageVolts,
               voltage > 0 {
                let frame = GaugeFrame(
                    at: gaugeAt,
                    rawCurrentCapacity: rawCurrent,
                    rawMaxCapacity: rawMax,
                    voltage: voltage
                )
                if let previous = gaugeFrames.last,
                   isCapacityRecalibration(from: previous, to: frame) {
                    recalibrated = true
                    gaugeFrames = [frame]
                    resetDirectionEvidence()
                } else {
                    gaugeFrames.append(frame)
                    gaugeFrames.removeAll { gaugeAt.timeIntervalSince($0.at) > 480 }
                }
                let frameCandidate: BatteryFlowState? = power.flatMap { watts in
                    if watts <= -Self.flowDeadBandWatts { return .discharging }
                    if abs(watts) < Self.flowDeadBandWatts { return .holding }
                    return nil
                }
                if let frameCandidate {
                    if frameCandidate == lastFlowCandidate {
                        validDirectionFrames += 1
                    } else {
                        lastFlowCandidate = frameCandidate
                        validDirectionFrames = 1
                        capacityDirectionConflict = false
                    }
                    lastDirectionFrameAt = gaugeAt
                }
            }
            let window = capacityWindow()
            if let average = window.power, average > Self.flowDeadBandWatts {
                capacityDirectionConflict = true
            }
            let directionConfirmed = !recalibrated
                && !capacityDirectionConflict
                && validDirectionFrames >= 2
            let stage: PowerMeasurementStage = capacityDirectionConflict ? .conflict
                : (directionConfirmed ? .stable : .stabilizing)
            let stalePositive = (power ?? 0) > Self.flowDeadBandWatts
            let resolvedState: BatteryFlowState = capacityDirectionConflict ? .conflict
                : (directionConfirmed ? (lastFlowCandidate ?? .discharging) : .discharging)
            let flow = BatteryFlowAssessment(
                state: resolvedState,
                phase: capacityDirectionConflict ? .conflict
                    : (directionConfirmed ? .stable : (stalePositive ? .stale : .estimated)),
                confidence: capacityDirectionConflict ? .conflict
                    : (directionConfirmed ? .confirmed : .estimated),
                observedCurrentMilliamps: input.batteryCurrentMilliamps,
                observedPowerWatts: power,
                observedAt: input.gaugeUpdateTime ?? input.polledAt,
                earliestReadyAt: directionConfirmed ? nil : nextGaugeDate(input),
                receivedFrames: min(2, validDirectionFrames), requiredFrames: 2,
                blockers: directionConfirmed ? [] : (capacityDirectionConflict
                    ? [.sourceConflict] : [.waitingForGaugeFrame]),
                // Withheld while the evidence contradicts itself: a capacity
                // window that says "charging" with the cable out is not a state
                // to publish a confident-looking discharge figure against.
                fittedCurrentMilliamps: capacityDirectionConflict ? nil : fitted?.milliamps,
                fittedPowerWatts: capacityDirectionConflict ? nil : fitted?.watts
            )
            return (
                flow,
                progress(stage: stage, fresh: freshFrame),
                directionConfirmed ? (lastFlowCandidate == .holding ? 0 : power) : nil
            )
        }
        guard target == .connected, !connectionConflict else {
            let flow = BatteryFlowAssessment(
                state: connectionConflict ? .conflict : .unavailable,
                phase: connectionConflict ? .conflict : .unavailable,
                confidence: connectionConflict ? .conflict : .none,
                observedCurrentMilliamps: input.batteryCurrentMilliamps,
                observedPowerWatts: power, observedAt: input.gaugeUpdateTime,
                earliestReadyAt: nil, receivedFrames: 0, requiredFrames: 2,
                blockers: connectionConflict ? [.sourceConflict] : [.waitingForConnection]
            )
            return (flow, progress(stage: connectionConflict ? .conflict : .unavailable, fresh: false), nil)
        }

        let learnedPeriod = min(120, max(30, input.learnedGaugeInterval ?? 60))
        let gaugeTTL = learnedPeriod + 20
        let isGaugeFresh = input.gaugeUpdateTime.map {
            input.polledAt.timeIntervalSince($0) <= gaugeTTL * 2
        } ?? false
        let belongsToEpoch = input.gaugeUpdateTime.map { gaugeAt in
            isGaugeFrameInCurrentEpoch(gaugeAt)
        } ?? false

        let candidate: BatteryFlowState
        if let power, power >= Self.flowDeadBandWatts { candidate = .charging }
        else if let power, power <= -Self.flowDeadBandWatts { candidate = .discharging }
        else if input.isFullyCharged || !input.isCharging { candidate = .holding }
        else { candidate = .charging }

        var recalibrated = false
        if interrupted {
            resetDirectionEvidence()
        }
        if newGaugeFrame, isGaugeFresh, belongsToEpoch,
           input.transitionEstimateReady, let gaugeAt = input.gaugeUpdateTime {
            let priorCapacityFrame = gaugeFrames.last
            if let rawCurrent = input.rawCurrentCapacity,
               let rawMax = input.rawMaxCapacity,
               let voltage = input.batteryVoltageVolts,
               voltage > 0 {
                let frame = GaugeFrame(at: gaugeAt, rawCurrentCapacity: rawCurrent,
                                       rawMaxCapacity: rawMax, voltage: voltage)
                if let priorCapacityFrame, isCapacityRecalibration(from: priorCapacityFrame, to: frame) {
                    recalibrated = true
                    gaugeFrames = [frame]
                    resetDirectionEvidence()
                } else {
                    gaugeFrames.append(frame)
                    gaugeFrames.removeAll { gaugeAt.timeIntervalSince($0.at) > 480 }
                }
                if let priorCapacityFrame {
                    let capacityDelta = frame.correctedCapacity - priorCapacityFrame.correctedCapacity
                    if (candidate == .charging && capacityDelta < 0)
                        || (candidate == .discharging && capacityDelta > 0) {
                        capacityDirectionConflict = true
                    }
                }
            }

            if power != nil {
                if candidate == lastFlowCandidate {
                    validDirectionFrames += 1
                    lastDirectionFrameAt = gaugeAt
                } else {
                    lastFlowCandidate = candidate
                    validDirectionFrames = 1
                    lastDirectionFrameAt = gaugeAt
                    capacityDirectionConflict = false
                }
                if candidate == .charging && inputIsUsable {
                    hasFreshPositiveEvidence = true
                }
            }
        }

        if let gaugeUpdateTime = input.gaugeUpdateTime,
           input.polledAt.timeIntervalSince(gaugeUpdateTime) > gaugeTTL * 2 {
            let flow = BatteryFlowAssessment(
                state: .confirming, phase: .stale, confidence: .conflict,
                observedCurrentMilliamps: input.batteryCurrentMilliamps,
                observedPowerWatts: power, observedAt: gaugeUpdateTime,
                earliestReadyAt: nextGaugeDate(input), receivedFrames: 0,
                requiredFrames: 2, blockers: [.staleGauge, .waitingForGaugeFrame]
            )
            return (flow, progress(stage: .unavailable, fresh: false), nil)
        }

        let window = capacityWindow()
        if let average = window.power,
           let direction = lastFlowCandidate,
           (direction == .charging && average < -Self.flowDeadBandWatts)
            || (direction == .discharging && average > Self.flowDeadBandWatts) {
            capacityDirectionConflict = true
        }
        let directionConfirmed = validDirectionFrames >= 2 && !capacityDirectionConflict
        let stage: PowerMeasurementStage
        if capacityDirectionConflict {
            stage = .conflict
        } else if recalibrated {
            stage = hasFreshPositiveEvidence ? .stabilizing : .currentChanging
        } else if directionConfirmed {
            stage = .stable
        } else if hasFreshPositiveEvidence {
            stage = .stabilizing
        } else if belongsToEpoch && isGaugeFresh {
            stage = .currentChanging
        } else {
            stage = .syncing
        }
        let measurementProgress = progress(stage: stage, fresh: isGaugeFresh && belongsToEpoch)

        if stage == .conflict {
            let flow = BatteryFlowAssessment(
                state: .conflict, phase: .conflict, confidence: .conflict,
                observedCurrentMilliamps: input.batteryCurrentMilliamps,
                observedPowerWatts: power, observedAt: input.gaugeUpdateTime,
                earliestReadyAt: nextGaugeDate(input),
                receivedFrames: min(2, validDirectionFrames), requiredFrames: 2,
                blockers: [.sourceConflict]
            )
            return (flow, measurementProgress, nil)
        }

        let confirmed = stage == .stable
        let flow = BatteryFlowAssessment(
            state: confirmed ? (lastFlowCandidate ?? candidate) : .confirming,
            phase: confirmed ? .stable : .observing,
            confidence: confirmed ? .confirmed : (hasFreshPositiveEvidence ? .corroborated : .observed),
            observedCurrentMilliamps: input.batteryCurrentMilliamps,
            observedPowerWatts: power, observedAt: input.gaugeUpdateTime,
            earliestReadyAt: confirmed ? nil : nextGaugeDate(input),
            receivedFrames: min(2, validDirectionFrames), requiredFrames: 2,
            blockers: confirmed ? [] : (recalibrated ? [.capacityRecalibration, .waitingForGaugeFrame] : [.waitingForGaugeFrame])
        )
        return (
            flow,
            measurementProgress,
            stage == .stable ? (lastFlowCandidate == .holding ? 0 : power) : nil
        )
    }

    private func resolveAdapterInput(
        target: ConnectionTarget,
        connectionConflict: Bool,
        supply: SupplyAssessment,
        direct: Double?, vi: Double?, derived: Double?, input: PowerAssessmentInput
    ) -> QualifiedMetric<Double> {
        if input.isTransitionProbe, !input.transitionEstimateReady {
            return .init(observedValue: nil, acceptedValue: nil,
                         phase: .observing, confidence: .none,
                         origin: nil, observedAt: nil,
                         earliestReadyAt: input.polledAt.addingTimeInterval(
                            BatteryService.connectionEstimateDelay
                         ), receivedFrames: 0, requiredFrames: 2,
                         blockers: [.waitingForGaugeFrame])
        }
        if target == .disconnected {
            return .init(observedValue: 0, acceptedValue: 0, phase: .stable,
                         confidence: .confirmed, origin: .topology,
                         observedAt: input.polledAt, earliestReadyAt: nil,
                         receivedFrames: 2, requiredFrames: 2, blockers: [])
        }
        guard target == .connected else { return .unavailable() }
        let observedAt = input.polledAt
        let observed = direct ?? vi ?? derived
        let origin: EvidenceOrigin? = direct != nil ? .systemPowerIn
            : (vi != nil ? .voltageTimesCurrentIn : (derived != nil ? .conservationDerived : nil))
        if connectionConflict || supply.phase == .unstable || supply.phase == .conflict {
            return .init(observedValue: observed, acceptedValue: nil,
                         phase: supply.phase, confidence: .conflict,
                         origin: origin, observedAt: observed == nil ? nil : observedAt,
                         earliestReadyAt: supply.earliestReadyAt, receivedFrames: 0,
                         requiredFrames: 2, blockers: supply.blockers)
        }
        if let direct, let vi, agrees(direct, vi), supply.phase == .stable {
            return .init(observedValue: direct, acceptedValue: direct, phase: .stable,
                         confidence: .confirmed, origin: .systemPowerIn,
                         observedAt: observedAt, earliestReadyAt: nil,
                         receivedFrames: 2, requiredFrames: 2, blockers: [])
        }
        if let direct, directDerivedAgreementFrames >= 2, supply.phase == .stable {
            return .init(observedValue: direct, acceptedValue: direct, phase: .stable,
                         confidence: .confirmed, origin: .systemPowerIn,
                         observedAt: observedAt, earliestReadyAt: nil,
                         receivedFrames: 2, requiredFrames: 2, blockers: [])
        }
        return .init(observedValue: observed, acceptedValue: nil,
                     phase: observed == nil ? .unavailable : .estimated,
                     confidence: observed == nil ? .none : .estimated,
                     origin: origin, observedAt: observed == nil ? nil : observedAt,
                     earliestReadyAt: supply.earliestReadyAt,
                     receivedFrames: observed == nil ? 0 : 1, requiredFrames: 2,
                     blockers: [.waitingForSourceAgreement])
    }

    private func qualifiedBatteryPower(
        _ flow: BatteryFlowAssessment,
        target: ConnectionTarget,
        input: PowerAssessmentInput,
        stablePower: Double?,
        progress: PowerMeasurementProgress
    ) -> QualifiedMetric<Double> {
        if input.isTransitionProbe,
           !input.transitionEstimateReady,
           progress.stage != .stable {
            return .init(observedValue: nil, acceptedValue: nil,
                         phase: .observing, confidence: .none,
                         origin: nil, observedAt: nil,
                         earliestReadyAt: input.polledAt.addingTimeInterval(
                            BatteryService.connectionEstimateDelay
                         ), receivedFrames: 0, requiredFrames: 2,
                         blockers: [.waitingForGaugeFrame])
        }
        if target == .disconnected, progress.stage != .stable {
            // Ahead of the cached branch below on purpose: this is derived from
            // *this* poll's host load, while the cache replays the load from the
            // previous epoch, measured while still on AC.
            if let fittedWatts = flow.fittedPowerWatts {
                return .init(
                    observedValue: -fittedWatts, acceptedValue: nil,
                    phase: .estimated, confidence: .estimated,
                    origin: .systemLoadDerivedCurrent, observedAt: input.polledAt,
                    earliestReadyAt: flow.earliestReadyAt,
                    receivedFrames: 0, requiredFrames: 2,
                    blockers: [.waitingForGaugeFrame]
                )
            }
            if input.transitionEstimateReady,
               let cached = freshPreviousSystemLoad(for: input) {
                return .init(
                    observedValue: -cached.watts, acceptedValue: nil,
                    phase: .estimated, confidence: .estimated,
                    origin: .previousSystemLoad, observedAt: cached.observedAt,
                    earliestReadyAt: flow.earliestReadyAt,
                    receivedFrames: 0, requiredFrames: 2,
                    blockers: [.waitingForGaugeFrame]
                )
            }
            return .unavailable([.waitingForGaugeFrame])
        }
        if target == .connected,
           input.isTransitionProbe,
           progress.stage != .stable,
           flow.observedPowerWatts.map({ abs($0) <= Self.flowDeadBandWatts }) != false {
            return .unavailable([.waitingForGaugeFrame])
        }
        let estimatedFromCurrent = progress.stage != .stable
            && input.transitionEstimateReady
            && flow.observedPowerWatts.map { abs($0) > Self.flowDeadBandWatts } == true
        return .init(observedValue: flow.observedPowerWatts,
              acceptedValue: progress.stage == .stable ? stablePower : nil,
              phase: progress.stage == .stable ? .stable
                : (estimatedFromCurrent ? .estimated : flow.phase),
              confidence: progress.stage == .stable ? .confirmed
                : (estimatedFromCurrent ? .estimated : flow.confidence),
              origin: .batteryVoltageTimesCurrent,
              observedAt: flow.observedAt,
              earliestReadyAt: flow.earliestReadyAt,
              receivedFrames: flow.receivedFrames, requiredFrames: flow.requiredFrames,
              blockers: progress.stage == .stable ? [] : flow.blockers)
    }

    private func qualifiedChargingPower(
        _ flow: BatteryFlowAssessment,
        target: ConnectionTarget,
        input: PowerAssessmentInput,
        stablePower: Double?,
        progress: PowerMeasurementProgress
    ) -> QualifiedMetric<Double> {
        if input.isTransitionProbe, !input.transitionEstimateReady {
            return .init(observedValue: nil, acceptedValue: nil,
                         phase: .observing, confidence: .none,
                         origin: nil, observedAt: nil,
                         earliestReadyAt: input.polledAt.addingTimeInterval(
                            BatteryService.connectionEstimateDelay
                         ), receivedFrames: 0, requiredFrames: 2,
                         blockers: [.waitingForGaugeFrame])
        }
        if target == .disconnected {
            return .init(observedValue: 0, acceptedValue: 0, phase: .stable,
                         confidence: .confirmed, origin: .topology,
                         observedAt: flow.observedAt, earliestReadyAt: nil,
                         receivedFrames: 2, requiredFrames: 2, blockers: [])
        }
        let hasFreshChargingObservation = progress.stage == .stabilizing
            || progress.stage == .directionConfirmed
            || progress.stage == .stable
        let hasTransitionEstimate = target == .connected
            && input.transitionEstimateReady
            && (flow.observedPowerWatts ?? 0) > Self.flowDeadBandWatts
        let observed = hasFreshChargingObservation || hasTransitionEstimate
            ? flow.observedPowerWatts.map { max(0, $0) } : nil
        guard progress.stage == .stable else {
            return .init(observedValue: observed, acceptedValue: nil,
                         phase: observed == nil ? flow.phase : .estimated,
                         confidence: observed == nil ? flow.confidence : .estimated,
                         origin: .batteryVoltageTimesCurrent,
                         observedAt: flow.observedAt,
                         earliestReadyAt: flow.earliestReadyAt,
                         receivedFrames: flow.receivedFrames, requiredFrames: flow.requiredFrames,
                         blockers: flow.blockers)
        }
        let accepted = flow.state == .charging ? max(0, stablePower ?? 0) : 0
        return .init(observedValue: observed, acceptedValue: accepted, phase: .stable,
                     confidence: .confirmed, origin: .batteryVoltageTimesCurrent,
                     observedAt: flow.observedAt, earliestReadyAt: nil,
                     receivedFrames: flow.receivedFrames, requiredFrames: flow.requiredFrames,
                     blockers: [])
    }

    private func resolveSystemLoad(
        input: PowerAssessmentInput,
        adapterInput: QualifiedMetric<Double>,
        signedBatteryPower: Double?
    ) -> QualifiedMetric<Double> {
        if input.isTransitionProbe {
            if input.transitionEstimateReady,
               let cached = freshPreviousSystemLoad(for: input) {
                // A probe reads only ExternalConnected and UpdateTime; the load
                // fields it would need are unchanged since the frame cached
                // here. Restating that frame verbatim — value, phase,
                // confidence, origin and its own observation time — is honest,
                // and it is what the gauge is still reporting. Downgrading to
                // "estimated" once per second instead made a confirmed reading
                // look like a guess for the ~59 seconds between frames, and
                // stamped every recorded sample as estimated too.
                //
                // The cache is dropped on a topology change, an epoch bump, a
                // connection conflict and an observation gap (see `resolve` and
                // `observeProbe`), so a real plug event still falls through to
                // the unavailable branch below rather than replaying a value
                // from the previous topology.
                return .init(
                    observedValue: cached.watts, acceptedValue: cached.watts,
                    phase: cached.phase, confidence: cached.confidence,
                    origin: cached.origin, observedAt: cached.observedAt,
                    earliestReadyAt: nil,
                    receivedFrames: cached.receivedFrames, requiredFrames: 2,
                    blockers: []
                )
            }
            return .unavailable([.waitingForGaugeFrame])
        }
        let systemPower = meaningful(input.systemPowerWatts)
        let telemetryLoad = meaningful(input.systemLoadWatts)
        let observed = systemPower ?? telemetryLoad
        if let systemPower, let telemetryLoad, agrees(systemPower, telemetryLoad) {
            return .init(observedValue: systemPower, acceptedValue: systemPower,
                         phase: .stable, confidence: .confirmed,
                         origin: .batteryDataSystemPower, observedAt: input.polledAt,
                         earliestReadyAt: nil, receivedFrames: 2, requiredFrames: 2,
                         blockers: [])
        }

        let balanceLoad: Double? = {
            guard let battery = signedBatteryPower else { return nil }
            if let adapter = adapterInput.acceptedValue ?? adapterInput.observedValue {
                return max(0, adapter - battery)
            }
            if input.externalConnected == false { return max(0, -battery) }
            return nil
        }()
        let systemCloses = systemPower != nil && balanceLoad != nil
            && agrees(systemPower!, balanceLoad!)
        let telemetryCloses = telemetryLoad != nil && balanceLoad != nil
            && agrees(telemetryLoad!, balanceLoad!)
        if systemCloses != telemetryCloses {
            let accepted = systemCloses ? systemPower : telemetryLoad
            return .init(observedValue: observed, acceptedValue: accepted,
                         phase: .corroborating, confidence: .corroborated,
                         origin: systemCloses ? .batteryDataSystemPower : .telemetrySystemLoad,
                         observedAt: input.polledAt, earliestReadyAt: nil,
                         receivedFrames: 2, requiredFrames: 2, blockers: [])
        }
        if systemPower != nil && telemetryLoad != nil {
            return .init(observedValue: observed, acceptedValue: nil,
                         phase: .conflict, confidence: .conflict,
                         origin: nil, observedAt: input.polledAt,
                         earliestReadyAt: nil, receivedFrames: 2, requiredFrames: 2,
                         blockers: [.sourceConflict])
        }
        return .init(observedValue: observed, acceptedValue: nil,
                     phase: observed == nil ? .unavailable : .observing,
                     confidence: observed == nil ? .none : .observed,
                     origin: systemPower != nil ? .batteryDataSystemPower
                        : (telemetryLoad != nil ? .telemetrySystemLoad : nil),
                     observedAt: observed == nil ? nil : input.polledAt,
                     earliestReadyAt: nil, receivedFrames: observed == nil ? 0 : 1,
                     requiredFrames: 2, blockers: [.waitingForSourceAgreement])
    }

    /// The cached frame, but only while it is still plausibly the gauge's current
    /// answer: one learned publish period plus a margin. Past that the gauge has
    /// missed a frame and the value stops being a restatement.
    private func freshPreviousSystemLoad(
        for input: PowerAssessmentInput
    ) -> (
        watts: Double, observedAt: Date, phase: EvidencePhase,
        confidence: EvidenceConfidence, origin: EvidenceOrigin?, receivedFrames: Int
    )? {
        guard let cached = lastQualifiedSystemLoad else { return nil }
        let period = min(120, max(30, input.learnedGaugeInterval ?? 60))
        guard input.polledAt.timeIntervalSince(cached.observedAt) <= period + 20 else {
            return nil
        }
        return (cached.watts, cached.observedAt, cached.phase,
                cached.confidence, cached.origin, cached.receivedFrames)
    }

    /// The only charging-speed resolver used by the live app. The first fresh
    /// positive Gauge frame can publish a provisional current-based speed; only
    /// a two-minute Current-FCC counter window can publish the measured result.
    private mutating func resolveChargeSpeed(
        input: PowerAssessmentInput,
        connection: ConnectionAssessment,
        supply: SupplyAssessment,
        flow: BatteryFlowAssessment,
        progress: PowerMeasurementProgress,
        adapterInput: QualifiedMetric<Double>,
        systemLoad: QualifiedMetric<Double>
    ) -> QualifiedMetric<ChargeSpeedEstimate> {
        guard connection.target == .connected,
              connection.phase == .stable,
              progress.stage != .conflict,
              supply.phase != .conflict,
              supply.phase != .unstable,
              let capacity = input.fullChargeCapacity,
              capacity > 0 else {
            return .init(
                observedValue: nil, acceptedValue: nil,
                phase: progress.stage == .conflict ? .conflict : .unavailable,
                confidence: progress.stage == .conflict ? .conflict : .none,
                origin: nil, observedAt: flow.observedAt,
                earliestReadyAt: progress.expectedCompletionAt,
                receivedFrames: progress.validDirectionFrames, requiredFrames: 1,
                blockers: flow.blockers
            )
        }

        let headroom = 100 - Double(max(0, min(100, input.currentPercent)))
        guard headroom > 0 else { return .unavailable() }

        let window = capacityWindow()
        if progress.stage == .stable,
           flow.state == .charging,
           let rate = window.percentPerMinute,
           rate > ChargeSpeedEstimate.minimumMeaningfulRate,
           let evidenceAt = window.evidenceAt {
            let estimate = ChargeSpeedEstimate(
                percentPerMinute: rate,
                headroomPercent: headroom,
                timeToFullMinutes: input.avgTimeToFullMinutes,
                source: .measured,
                measuredWindowSeconds: window.span,
                evidenceAt: evidenceAt
            )
            return .init(
                observedValue: estimate, acceptedValue: estimate,
                phase: .stable, confidence: .confirmed, origin: .batteryGauge,
                observedAt: evidenceAt, earliestReadyAt: nil,
                receivedFrames: progress.validDirectionFrames, requiredFrames: 2,
                blockers: []
            )
        }

        let estimatedRate: (rate: Double, basis: ChargeSpeedEstimate.EstimationBasis,
                            evidenceAt: Date)? = {
            if hasFreshPositiveEvidence,
               progress.isGaugeFresh,
               progress.validDirectionFrames >= 1,
               let current = input.batteryCurrentMilliamps,
               current > 0 {
                return (Double(current) / Double(capacity) * 100 / 60,
                        .batteryCurrent, flow.observedAt ?? input.polledAt)
            }
            if hasFreshPositiveEvidence,
               progress.isGaugeFresh,
               progress.validDirectionFrames >= 1,
               let inputWatts = adapterInput.acceptedValue,
               let loadWatts = systemLoad.acceptedValue,
               let voltage = input.batteryVoltageVolts,
               voltage > 0 {
                let batteryWatts = inputWatts - loadWatts
                guard batteryWatts >= Self.flowDeadBandWatts else { return nil }
                return (batteryWatts / voltage * 1000 / Double(capacity) * 100 / 60,
                        .powerBalance, flow.observedAt ?? input.polledAt)
            }
            return nil
        }()
        guard let estimatedRate else {
            return .init(
                observedValue: nil, acceptedValue: nil,
                phase: .unavailable, confidence: .none, origin: nil,
                observedAt: flow.observedAt,
                earliestReadyAt: progress.expectedCompletionAt,
                receivedFrames: progress.validDirectionFrames, requiredFrames: 1,
                blockers: [.waitingForGaugeFrame]
            )
        }
        let rate = estimatedRate.rate
        guard rate.isFinite, rate > ChargeSpeedEstimate.minimumMeaningfulRate else {
            return .unavailable()
        }
        let estimate = ChargeSpeedEstimate(
            percentPerMinute: rate,
            headroomPercent: headroom,
            timeToFullMinutes: input.avgTimeToFullMinutes,
            source: .estimated,
            estimationBasis: estimatedRate.basis,
            measuredWindowSeconds: nil,
            evidenceAt: estimatedRate.evidenceAt
        )
        return .init(
            observedValue: estimate, acceptedValue: estimate,
            phase: .estimated, confidence: .estimated,
            origin: estimatedRate.basis == .batteryCurrent ? .batteryGauge : .conservationDerived,
            observedAt: estimate.evidenceAt,
            earliestReadyAt: progress.expectedCompletionAt,
            receivedFrames: progress.validDirectionFrames, requiredFrames: 1,
            blockers: [.waitingForGaugeFrame]
        )
    }

    private func resolveTimeToFull(
        _ minutes: Int?,
        flow: BatteryFlowAssessment,
        speedAvailable: Bool
    ) -> QualifiedMetric<Int> {
        guard let minutes, minutes > 0 else { return .unavailable() }
        let accepted = speedAvailable || (flow.phase == .stable && flow.state == .charging)
        return .init(
            observedValue: minutes, acceptedValue: accepted ? minutes : nil,
            phase: accepted ? .stable : flow.phase,
            confidence: accepted ? .confirmed : flow.confidence,
            origin: .batteryGauge, observedAt: flow.observedAt,
            earliestReadyAt: flow.earliestReadyAt,
            receivedFrames: flow.receivedFrames, requiredFrames: flow.requiredFrames,
            blockers: accepted ? [] : flow.blockers
        )
    }

    private func capacityWindow() -> (
        power: Double?,
        span: TimeInterval,
        percentPerMinute: Double?,
        evidenceAt: Date?
    ) {
        guard let latest = gaugeFrames.last, let baseline = gaugeFrames.first else {
            return (nil, 0, nil, nil)
        }
        let verifiedSpan = max(0, latest.at.timeIntervalSince(baseline.at))
        guard let earlier = gaugeFrames.reversed().first(where: {
            latest.at.timeIntervalSince($0.at) >= PowerMeasurementProgress.minimumVerifiedCapacitySpan
        }) else { return (nil, verifiedSpan, nil, latest.at) }
        let span = latest.at.timeIntervalSince(earlier.at)
        let deltaCapacity = latest.correctedCapacity - earlier.correctedCapacity
        let averageVoltage = (latest.voltage + earlier.voltage) / 2
        let watts = Double(deltaCapacity) * 3.6 / span * averageVoltage
        let rate = Double(deltaCapacity) / Double(latest.rawMaxCapacity) * 100 / (span / 60)
        return (
            watts.isFinite ? watts : nil,
            span,
            rate.isFinite && rate > 0 ? rate : nil,
            latest.at
        )
    }

    private func progress(stage: PowerMeasurementStage, fresh: Bool) -> PowerMeasurementProgress {
        let baseline = gaugeFrames.first?.at
        let verifiedSpan: TimeInterval
        if let first = gaugeFrames.first, let last = gaugeFrames.last {
            verifiedSpan = max(0, last.at.timeIntervalSince(first.at))
        } else {
            verifiedSpan = 0
        }
        return .init(
            stage: stage, connectionStartedAt: connectionStartedAt,
            capacityBaselineGaugeAt: baseline,
            validDirectionFrames: min(2, validDirectionFrames),
            verifiedCapacitySpan: verifiedSpan,
            targetCapacitySpan: PowerMeasurementProgress.targetCapacitySpan,
            expectedCompletionAt: baseline?.addingTimeInterval(PowerMeasurementProgress.targetCapacitySpan),
            isGaugeFresh: fresh
        )
    }

    private func isCapacityRecalibration(from previous: GaugeFrame, to current: GaugeFrame) -> Bool {
        let currentDelta = current.rawCurrentCapacity - previous.rawCurrentCapacity
        let maxDelta = current.rawMaxCapacity - previous.rawMaxCapacity
        let threshold = max(20, Int((Double(max(previous.rawMaxCapacity, 0)) * 0.005).rounded()))
        guard abs(maxDelta) >= threshold, currentDelta.signum() == maxDelta.signum() else {
            return false
        }
        return abs(currentDelta - maxDelta) <= max(5, Int((Double(abs(maxDelta)) * 0.15).rounded()))
    }

    private mutating func resetEpochEvidence() {
        connectionStartedAt = nil
        topologyChangedAt = nil
        lastGaugeUpdateTime = nil
        epochExcludedGaugeTime = nil
        gaugeFrames.removeAll(keepingCapacity: true)
        resetDirectionEvidence()
        lastPDAnomalyAt = nil
        directDerivedAgreementFrames = 0
        limitedFrames = 0
        lastInputAccumulatorCount = nil
        hasSeenUnidentifiedInputFrame = false
    }

    /// Gauge UpdateTime and the topology probe share the same absolute clock.
    /// For a real attach/detach, ordering is therefore authoritative: a frame
    /// published before (or exactly at) the observed boundary is old evidence;
    /// only a strictly later publication can advance the new epoch.
    private func isGaugeFrameInCurrentEpoch(_ gaugeAt: Date) -> Bool {
        guard gaugeAt != epochExcludedGaugeTime else { return false }
        if let topologyChangedAt {
            return gaugeAt > topologyChangedAt
        }
        // Cold start does not reveal when the already-observed topology was
        // physically established. Retain the narrow probe tolerance instead of
        // inventing a plug/unplug timestamp or accepting arbitrarily old data.
        if let connectionStartedAt {
            return gaugeAt >= connectionStartedAt.addingTimeInterval(
                -(BatteryService.powerSourceProbeInterval + 2)
            )
        }
        return true
    }

    private mutating func resetDirectionEvidence() {
        lastFlowCandidate = nil
        validDirectionFrames = 0
        lastDirectionFrameAt = nil
        hasFreshPositiveEvidence = false
        capacityDirectionConflict = false
    }

    private mutating func updatePortEvidence(
        _ ports: [BatteryPortControllerDetail]
    ) -> (attach: Int, detach: Int, hardReset: Int, capabilityMismatch: Int, hasElectionFailure: Bool) {
        var result = (0, 0, 0, 0, false)
        for port in ports {
            defer { portBaselines[port.index] = port }
            guard let before = portBaselines[port.index] else { continue }
            result.0 += nonnegativeDelta(port.attachCount, before.attachCount)
            result.1 += nonnegativeDelta(port.detachCount, before.detachCount)
            result.2 += nonnegativeDelta(port.hardResetCount, before.hardResetCount)
            result.3 += nonnegativeDelta(port.capabilityMismatch, before.capabilityMismatch)
            result.4 = result.4 || (port.electionFailReason ?? 0) != 0
        }
        return result
    }

    private func nonnegativeDelta(_ current: Int?, _ previous: Int?) -> Int {
        guard let current, let previous, current >= previous else { return 0 }
        return current - previous
    }

    private func nextGaugeDate(_ input: PowerAssessmentInput) -> Date {
        let interval = min(120, max(30, input.learnedGaugeInterval ?? 60))
        let sourceReady = (input.gaugeUpdateTime ?? input.polledAt).addingTimeInterval(interval)
        let delta = max(0, sourceReady.timeIntervalSince(input.polledAt))
        let polls = ceil(delta / BatteryService.powerSourceProbeInterval)
        return input.polledAt.addingTimeInterval(polls * BatteryService.powerSourceProbeInterval)
    }

    private func nonnegative(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }

    private func meaningful(_ value: Double?) -> Double? {
        guard let value = nonnegative(value), value > Self.meaningfulInputWatts else { return nil }
        return value
    }

    private func agrees(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(lhs - rhs) <= max(1, 0.1 * max(lhs, rhs))
    }

    private func nearContractLimit(_ input: Double?, rated: Int?) -> Bool {
        guard let input, let rated, rated > 0 else { return false }
        return input >= Double(rated) * 0.85
    }
}
