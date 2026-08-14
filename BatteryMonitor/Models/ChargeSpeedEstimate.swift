import Foundation

/// How fast the pack is actually filling, expressed as percent-per-minute so the
/// UI can turn it into "how much will land in the next 5 / 10 minutes".
///
/// ## Why the measured window is the primary source, not the power calculation
///
/// The obvious formula is `charge power ÷ full-charge energy`. On a real machine
/// at 96% that produced 11.9 W ÷ ~70 Wh ≈ 1.4 %/min — a predicted +7% over five
/// minutes — while macOS itself reported 29 minutes to fill the remaining 4%, an
/// actual 0.14 %/min. A factor of ten. Above roughly 80% the charger leaves
/// constant-current and tapers under constant voltage, so instantaneous power
/// extrapolated forward overshoots badly and keeps overshooting for the entire
/// rest of the charge.
///
/// Measuring the pack's own charge counter over a two-minute window has no such
/// blind spot: the taper is already in the measurement. The power calculation is
/// kept only as the cold-start fallback for the first two minutes after plugging
/// in, before a window exists.
///
/// ## Why the counter and not the percentage
///
/// The displayed state of charge is an integer. Over two minutes a normal charge
/// moves it 2–3 points, so ±1 of quantisation is a ±35% error on the rate.
/// `AppleRawCurrentCapacity` is milliamp-hours out of a ~5000 mAh pack, two
/// orders of magnitude finer, and it is the field the gauge actually integrates.
struct ChargeSpeedEstimate: Equatable {
    /// Where `percentPerMinute` came from, so the help drawer can say so rather
    /// than presenting a cold-start extrapolation as if it were observed.
    enum Source: String, Codable, Equatable, Hashable, Sendable {
        /// Differenced from the pack's own charge counter over a real window.
        case measured
        /// Charge current ÷ full-charge capacity. Instantaneous, and optimistic
        /// once the charge starts to taper.
        case estimated
    }

    enum EstimationBasis: String, Codable, Equatable, Hashable, Sendable {
        case historicalProfile
        case adapterProfile
        case batteryCurrent
        case powerBalance
    }

    /// Always > 0 — a non-positive rate is reported as no estimate at all.
    let percentPerMinute: Double
    /// Percentage points still to fill. The hard ceiling on any prediction: the
    /// pack cannot take more than this no matter how fast it is going.
    let headroomPercent: Double
    /// The system's own `AvgTimeToFull`. Second ceiling: if macOS says the pack
    /// fills within the horizon being predicted, the answer is all the headroom.
    let timeToFullMinutes: Int?
    let source: Source
    /// Why an estimated value is available before the two-minute counter window.
    /// Measured values always leave this nil.
    let estimationBasis: EstimationBasis?
    /// Non-nil only for the counter-delta result. The UI uses this to say how
    /// much real Gauge time supports the calibrated figure.
    let measuredWindowSeconds: TimeInterval?
    /// Gauge publish time for a measured value, or the current epoch's first
    /// positive evidence time for an estimate.
    let evidenceAt: Date

    init(
        percentPerMinute: Double,
        headroomPercent: Double,
        timeToFullMinutes: Int?,
        source: Source,
        estimationBasis: EstimationBasis? = nil,
        measuredWindowSeconds: TimeInterval? = nil,
        evidenceAt: Date = Date()
    ) {
        self.percentPerMinute = percentPerMinute
        self.headroomPercent = headroomPercent
        self.timeToFullMinutes = timeToFullMinutes
        self.source = source
        self.estimationBasis = source == .estimated ? estimationBasis : nil
        self.measuredWindowSeconds = measuredWindowSeconds
        self.evidenceAt = evidenceAt
    }

    /// Below this a rate is gauge noise rather than charging.
    static let minimumMeaningfulRate = 0.001
    /// Target measurement window. Two minutes, per the product decision.
    static let measurementWindowSeconds: TimeInterval = 120
    /// The gauge republishes roughly every 56 s while the UI polls every 10 s, so
    /// the two endpoints of a two-minute window land wherever the publish clock
    /// happens to be. Accept one poll tick of slack rather than throwing away a
    /// window that is 118 seconds wide.
    static let minimumWindowSeconds: TimeInterval = 110
    /// Stop looking back past this. Older samples describe an earlier phase of
    /// the charge curve, which is exactly what this metric must not average over.
    static let maximumWindowSeconds: TimeInterval = 480

    var percentPerSecond: Double { percentPerMinute / 60 }

    /// A decimal trajectory for the speed visual. This is never written back to
    /// the real state of charge; it only fills the gaps between integer system
    /// readings so the charging pace is visible instead of jumping 87 → 88.
    func simulatedPercent(startingAt realPercent: Double, afterSeconds seconds: TimeInterval) -> Double {
        guard seconds > 0 else { return min(100, max(0, realPercent)) }
        let gain = min(percentPerSecond * seconds, headroomPercent)
        return min(100, max(0, realPercent + gain))
    }

    /// Percentage points expected to land over `minutes`, linearly extrapolated
    /// and then clamped by both physical ceilings.
    ///
    /// Deliberately linear: modelling the constant-voltage taper would need a
    /// decay coefficient, and any coefficient available here would be invented
    /// rather than measured. Because of this, ten minutes is exactly twice five
    /// minutes until one of the clamps bites — which is the honest shape of a
    /// linear model, not a bug.
    func gainPercent(overMinutes minutes: Double) -> Double {
        guard minutes > 0 else { return 0 }
        // macOS says the pack is full before this horizon ends, so the answer is
        // everything that is left rather than the linear projection.
        if let timeToFullMinutes, Double(timeToFullMinutes) <= minutes {
            return headroomPercent
        }
        return min(percentPerMinute * minutes, headroomPercent)
    }

    /// nil whenever there is nothing honest to show: not charging, already full,
    /// or no usable current/counter reading. Callers fall back to the plain
    /// percentage rather than printing a zero.
    static func resolve(
        data: BatteryData,
        samples: [RealtimeDataPoint],
        now: Date = Date()
    ) -> ChargeSpeedEstimate? {
        // Same charging verdict as the state line and the charging-power card.
        // Reading `data.isCharging` directly here would put the flow diagram's
        // `≈+x%/5m` badge (PowerFlowDiagram, shown only when an estimate exists)
        // on a different rule from the green adapter→battery edge beside it,
        // which is lit from `batteryPowerWatts` — a lit edge with no number next
        // to it. The snapshot has to be built before the guard that uses it.
        let snapshot = DashboardMetricSnapshot(data: data, realtimeData: samples)
        guard snapshot.isEffectivelyCharging else { return nil }

        // No separate `!isFullyCharged` guard: the flag can be set while current
        // is still going in, and rejecting that case would leave the state line
        // saying "charging" and the time-to-full row populated while the speed
        // silently vanished. A pack with no headroom is caught right below, which
        // is the condition that actually matters.
        let headroom = 100 - Double(max(0, min(100, data.percent)))
        guard headroom > 0 else { return nil }

        let capacity = fullChargeCapacity(data)
        guard capacity > 0 else { return nil }

        let rate = measuredRate(samples: samples, capacity: capacity, now: now)
            ?? derivedRate(snapshot: snapshot, capacity: capacity)
        guard let rate, rate.value > minimumMeaningfulRate, rate.value.isFinite else { return nil }

        return ChargeSpeedEstimate(
            percentPerMinute: rate.value,
            headroomPercent: headroom,
            timeToFullMinutes: snapshot.timeToFullMinutes,
            source: rate.source,
            estimationBasis: rate.estimationBasis,
            measuredWindowSeconds: rate.measuredWindowSeconds,
            evidenceAt: rate.evidenceAt
        )
    }

    // MARK: - Sources

    private struct Rate {
        let value: Double
        let source: Source
        let estimationBasis: EstimationBasis?
        let measuredWindowSeconds: TimeInterval?
        let evidenceAt: Date
    }

    /// The pack's full-charge capacity in mAh. `appleRawMaxCapacity` is the field
    /// the counter is measured against; `maxCapacity` is the compatible fallback.
    private static func fullChargeCapacity(_ data: BatteryData) -> Int {
        max(data.hardwareDetail.appleRawMaxCapacity, data.maxCapacity)
    }

    /// Difference the charge counter between two gauge publishes.
    ///
    /// The endpoints are chosen by *counter change*, not by window edge. Picking
    /// the oldest sample inside the window instead would divide by the full two
    /// minutes while the counter had only advanced during part of it — and when
    /// the gauge had not republished at all it would difference a value against
    /// itself and report a rate of zero on a machine that is visibly charging.
    private static func measuredRate(
        samples: [RealtimeDataPoint],
        capacity: Int,
        now: Date
    ) -> Rate? {
        guard let latest = samples.last,
              let latestCapacity = latest.rawCurrentCapacity,
              latest.isOnAC,
              now.timeIntervalSince(latest.timestamp) <= maximumWindowSeconds else { return nil }

        let latestCorrectedCapacity = latestCapacity - (latest.rawMaxCapacity ?? 0)
        var newer = latest

        for sample in samples.dropLast().reversed() {
            // The cable coming out ends the charge session; samples from before
            // it describe a different one.
            guard sample.isOnAC,
                  let capacityThen = sample.rawCurrentCapacity else { return nil }
            // Old persisted points predate rawMaxCapacity. Two old endpoints can
            // still use the legacy raw counter; never mix an old scale with a
            // new endpoint that does carry FCC.
            guard (sample.rawMaxCapacity == nil) == (latest.rawMaxCapacity == nil) else { return nil }
            if let latestEpoch = latest.powerEpochID,
               let sampleEpoch = sample.powerEpochID,
               latestEpoch != sampleEpoch { return nil }
            // Small FCC learning adjustments are removed by differencing
            // (Current − FCC). A near-equal Current/FCC jump is a scale reset,
            // not charge entering the pack, so it still terminates the window.
            if isCapacityRecalibration(from: sample, to: newer) { return nil }
            newer = sample

            let span = latest.timestamp.timeIntervalSince(sample.timestamp)
            guard span <= maximumWindowSeconds else { return nil }

            // Both conditions have to hold at the same endpoint, and either one
            // failing means keep walking back rather than give up:
            //   - too close in time: a 20-second span is gauge jitter, not a rate
            //   - same counter value: the gauge had not republished yet
            // Bailing out on the first *differing* sample was wrong — with a
            // 10-second poll the nearest change is usually only 60 s back, which
            // would reject every window that a longer look-back would satisfy.
            let correctedThen = capacityThen - (sample.rawMaxCapacity ?? 0)
            guard span >= minimumWindowSeconds,
                  correctedThen != latestCorrectedCapacity else { continue }

            // Counter went down while nominally charging: not a charge rate.
            guard latestCorrectedCapacity > correctedThen else { return nil }

            let gainedPercent = Double(latestCorrectedCapacity - correctedThen)
                / Double(capacity) * 100
            let rate = gainedPercent / (span / 60)
            guard rate.isFinite, rate > minimumMeaningfulRate else { return nil }
            return Rate(value: rate, source: .measured, estimationBasis: nil,
                        measuredWindowSeconds: span, evidenceAt: latest.timestamp)
        }
        return nil
    }

    private static func isCapacityRecalibration(
        from previous: RealtimeDataPoint,
        to current: RealtimeDataPoint
    ) -> Bool {
        guard let previousCurrent = previous.rawCurrentCapacity,
              let currentCurrent = current.rawCurrentCapacity,
              let previousMax = previous.rawMaxCapacity,
              let currentMax = current.rawMaxCapacity else { return false }
        let currentDelta = currentCurrent - previousCurrent
        let maxDelta = currentMax - previousMax
        let threshold = max(20, Int((Double(max(previousMax, 0)) * 0.005).rounded()))
        guard abs(maxDelta) >= threshold,
              currentDelta.signum() == maxDelta.signum() else { return false }
        return abs(currentDelta - maxDelta)
            <= max(5, Int((Double(abs(maxDelta)) * 0.15).rounded()))
    }

    /// Cold-start estimate: charge current ÷ capacity.
    ///
    /// Current over capacity rather than watts over watt-hours. The two are the
    /// same quantity at one pack voltage, but this form needs no entry in
    /// `BatteryModelSpecification`, so it still works on a Mac the model table
    /// has never heard of. The current itself comes from
    /// `batteryChargingCurrentMilliamps` so this cannot disagree with the
    /// charging-power card about which raw field to trust.
    private static func derivedRate(snapshot: DashboardMetricSnapshot, capacity: Int) -> Rate? {
        guard let milliamps = snapshot.batteryChargingCurrentMilliamps, milliamps > 0 else { return nil }
        let rate = Double(milliamps) / Double(capacity) * 100 / 60
        guard rate.isFinite, rate > minimumMeaningfulRate else { return nil }
        return Rate(value: rate, source: .estimated, estimationBasis: .batteryCurrent,
                    measuredWindowSeconds: nil, evidenceAt: snapshot.data.lastUpdated)
    }
}

/// A local cold-start prior built only from previously measured Gauge frames.
/// Adapter rating and SOC select comparable history; neither is treated as live
/// output power. The live resolver replaces this prior as soon as fresher
/// evidence is available.
struct HistoricalChargeSpeedProfile: Equatable {
    let percentPerMinute: Double
    let segmentCount: Int
    let evidenceAt: Date

    static func resolve(
        samples: [RealtimeDataPoint],
        adapterRatedWatts: Int,
        currentPercent: Int,
        now: Date = Date()
    ) -> Self? {
        guard adapterRatedWatts > 0 else { return nil }
        let ratingTolerance = max(5, Double(adapterRatedWatts) * 0.12)
        let socTolerance = 10
        let cutoff = now.addingTimeInterval(-30 * 24 * 60 * 60)
        let candidates = samples.filter { sample in
            guard sample.timestamp >= cutoff,
                  sample.timestamp < now,
                  sample.isOnAC,
                  let rating = sample.adapterRatedPower,
                  abs(rating - Double(adapterRatedWatts)) <= ratingTolerance,
                  abs(sample.percent - currentPercent) <= socTolerance,
                  sample.rawCurrentCapacity != nil,
                  sample.rawMaxCapacity != nil else { return false }
            return sample.batteryFlowState == .charging || sample.amperage > 0
        }.sorted { $0.timestamp < $1.timestamp }

        var frames: [RealtimeDataPoint] = []
        for sample in candidates {
            if let previous = frames.last {
                let sameGaugePublish = sample.gaugeFrameAt != nil
                    && sample.gaugeFrameAt == previous.gaugeFrameAt
                let sameCounter = sample.rawCurrentCapacity == previous.rawCurrentCapacity
                    && sample.rawMaxCapacity == previous.rawMaxCapacity
                if sameGaugePublish || sameCounter { continue }
            }
            frames.append(sample)
        }

        var rates: [Double] = []
        for (earlier, later) in zip(frames, frames.dropFirst()) {
            let span = later.timestamp.timeIntervalSince(earlier.timestamp)
            guard span >= 30, span <= 240,
                  compatibleEpoch(earlier, later),
                  !isCapacityRecalibration(from: earlier, to: later),
                  let earlierCurrent = earlier.rawCurrentCapacity,
                  let laterCurrent = later.rawCurrentCapacity,
                  let earlierMax = earlier.rawMaxCapacity,
                  let laterMax = later.rawMaxCapacity,
                  laterMax > 0 else { continue }
            let delta = (laterCurrent - laterMax) - (earlierCurrent - earlierMax)
            guard delta > 0 else { continue }
            let rate = Double(delta) / Double(laterMax) * 100 / (span / 60)
            if rate.isFinite, rate >= 0.01, rate <= 3 { rates.append(rate) }
        }
        guard !rates.isEmpty else { return nil }
        let sorted = rates.sorted()
        let median: Double
        if sorted.count.isMultiple(of: 2) {
            median = (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        } else {
            median = sorted[sorted.count / 2]
        }
        return .init(percentPerMinute: median,
                     segmentCount: rates.count,
                     evidenceAt: frames.last?.timestamp ?? now)
    }

    private static func compatibleEpoch(
        _ earlier: RealtimeDataPoint,
        _ later: RealtimeDataPoint
    ) -> Bool {
        guard let earlierEpoch = earlier.powerEpochID,
              let laterEpoch = later.powerEpochID else { return true }
        return earlierEpoch == laterEpoch
    }

    private static func isCapacityRecalibration(
        from previous: RealtimeDataPoint,
        to current: RealtimeDataPoint
    ) -> Bool {
        guard let previousCurrent = previous.rawCurrentCapacity,
              let currentCurrent = current.rawCurrentCapacity,
              let previousMax = previous.rawMaxCapacity,
              let currentMax = current.rawMaxCapacity else { return false }
        let currentDelta = currentCurrent - previousCurrent
        let maxDelta = currentMax - previousMax
        let threshold = max(20, Int((Double(max(previousMax, 0)) * 0.005).rounded()))
        guard abs(maxDelta) >= threshold,
              currentDelta.signum() == maxDelta.signum() else { return false }
        return abs(currentDelta - maxDelta)
            <= max(5, Int((Double(abs(maxDelta)) * 0.15).rounded()))
    }
}
