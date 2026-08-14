import Foundation

/// The averaging windows offered by the computer-host group. Each window is a
/// nominal length plus an accept band, because the gauge decides when it
/// publishes: measured `UpdateTime` gaps on this Mac are 41–60 s, so a "one
/// minute" average is whatever whole frames land closest to sixty seconds.
enum SystemLoadAverageWindow: String, CaseIterable, Identifiable, Hashable {
    case oneMinute
    case fiveMinutes
    case tenMinutes
    case thirtyMinutes

    var id: Self { self }

    /// Localization key for the card title. Only the key lives here; the ten
    /// translations live in `Localization/Sources/overview/battery-status.json`.
    var titleKey: String {
        switch self {
        case .oneMinute: return "shell.computer_average_power_1m"
        case .fiveMinutes: return "shell.computer_average_power_5m"
        case .tenMinutes: return "shell.computer_average_power_10m"
        case .thirtyMinutes: return "shell.computer_average_power_30m"
        }
    }

    /// Stable help-sheet identity, used by the drawer's per-poll rebuild dedupe.
    var helpID: String {
        switch self {
        case .oneMinute: return "power.average.1m"
        case .fiveMinutes: return "power.average.5m"
        case .tenMinutes: return "power.average.10m"
        case .thirtyMinutes: return "power.average.30m"
        }
    }

    var targetSeconds: TimeInterval {
        switch self {
        case .oneMinute: return 60
        case .fiveMinutes: return 5 * 60
        case .tenMinutes: return 10 * 60
        case .thirtyMinutes: return 30 * 60
        }
    }

    /// The shortest span that may still be called this window. The one-minute
    /// band reaches down to a single gauge frame on purpose: rejecting a 41 s
    /// frame would leave the card empty for a whole further minute, and one
    /// frame is already 41 real one-hertz samples.
    var minimumSeconds: TimeInterval {
        switch self {
        case .oneMinute: return 40
        case .fiveMinutes: return 4 * 60
        case .tenMinutes: return 8 * 60
        case .thirtyMinutes: return 25 * 60
        }
    }

    /// The longest span that may still be called this window. Beyond it the
    /// figure would describe a materially different period than its own title.
    var maximumSeconds: TimeInterval {
        switch self {
        case .oneMinute: return 150
        case .fiveMinutes: return 7 * 60
        case .tenMinutes: return 14 * 60
        case .thirtyMinutes: return 40 * 60
        }
    }
}

/// One window average derived from the gauge's own accumulated energy counter.
///
/// Every endpoint is kept so the help sheet can print the exact substitution
/// instead of re-deriving it: a reader must be able to check the arithmetic
/// against `ioreg` by hand.
struct SystemLoadAveragePoint: Identifiable, Equatable {
    let timestamp: Date
    let window: SystemLoadAverageWindow
    let watts: Double
    let startAccumulated: Int64
    let endAccumulated: Int64
    let startCount: Int64
    let endCount: Int64
    /// Wall-clock span between the two samples that produced the value.
    let windowSeconds: TimeInterval
    /// `endCount − startCount`: the number of one-hertz gauge samples the value
    /// actually averages. This — not `windowSeconds` — is the honest coverage,
    /// because it counts the gauge's readings rather than our polling clock.
    let gaugeSampleCount: Int64
    let segmentID: Int

    var id: Date { timestamp }

    /// True only when this span earned the window's own name — on both ends.
    ///
    /// The wall clock alone is not enough. If the gauge stalls, two polls can sit
    /// sixty seconds apart while the counter advanced only twenty, and calling
    /// that a one-minute average would overstate the coverage. So the gauge's own
    /// sample count has to clear the floor too.
    var coversNominalWindow: Bool {
        windowSeconds >= window.minimumSeconds
            && windowSeconds <= window.maximumSeconds
            && Double(gaugeSampleCount) >= window.minimumSeconds
    }
}

/// Product state for one window's card. The reason travels with the value so
/// the UI can tell "still filling the window" apart from a gauge that never
/// publishes the accumulators at all.
enum SystemLoadAverageState: Equatable {
    /// The span landed inside the window's accept band.
    case measured(SystemLoadAveragePoint)
    /// A real average over a genuinely shorter span. It is still measured data;
    /// it just must be labelled with the span it actually covers rather than
    /// being passed off as a full window.
    case partial(SystemLoadAveragePoint)
    /// The accumulators are published but no two frames have differed yet.
    case collecting
    /// This gauge does not expose the accumulators.
    case unavailable

    var point: SystemLoadAveragePoint? {
        switch self {
        case let .measured(point), let .partial(point): return point
        case .collecting, .unavailable: return nil
        }
    }
}

/// All four windows resolved from one pass over the sample buffer, so the four
/// cards can never disagree about the segment they are reading.
struct SystemLoadAverageSet: Equatable {
    var states: [SystemLoadAverageWindow: SystemLoadAverageState] = [:]
    var histories: [SystemLoadAverageWindow: [SystemLoadAveragePoint]] = [:]

    static let unavailable = SystemLoadAverageSet(
        states: Dictionary(
            uniqueKeysWithValues: SystemLoadAverageWindow.allCases.map { ($0, .unavailable) }
        ),
        histories: [:]
    )

    func state(_ window: SystemLoadAverageWindow) -> SystemLoadAverageState {
        states[window] ?? .unavailable
    }

    func history(_ window: SystemLoadAverageWindow) -> [SystemLoadAveragePoint] {
        histories[window] ?? []
    }
}

/// Windowed whole-computer average power, differenced off the gauge's
/// accumulated energy counter.
///
/// Why the accumulator instead of averaging our own samples: measured on this
/// Mac, `SystemLoadAccumulatorCount` rises by exactly the number of seconds in
/// `UpdateTime`'s advance (+59 over 60 s, +41 over 41 s), so the counter is a
/// one-hertz sample count and `Δaccumulated ÷ Δcount ÷ 1000` is an
/// energy-weighted mean over *every* second of the window. Averaging our own
/// ten-second polls would instead weight whichever instants we happened to
/// read — and the instantaneous `SystemLoad` in those same frames read 11.8 W
/// while the frame's true mean was 14.4 W.
///
/// The counters only move when the gauge publishes a frame, so a window is
/// always a whole number of frames.
enum SystemLoadAverage {
    static let accumulatedFieldPath = "PowerTelemetryData.AccumulatedSystemLoad"
    static let countFieldPath = "PowerTelemetryData.SystemLoadAccumulatorCount"

    /// Milliwatt-seconds per watt-second. The accumulator sums milliwatt
    /// readings, one per sample.
    private static let milliwattsPerWatt = 1000.0

    /// - Parameters:
    ///   - samples: the short recent slice the live verdict is read from.
    ///   - historySamples: the long buffer the trend charts are drawn from.
    ///     Defaults to `samples` so tests and callers that only need the verdict
    ///     do not pay for a 24-hour rebuild.
    static func resolve(
        data: BatteryData,
        samples: [RealtimeDataPoint],
        historySamples: [RealtimeDataPoint]? = nil,
        now: Date = Date()
    ) -> SystemLoadAverageSet {
        let detail = data.hardwareDetail
        guard detail.presentRawFields.contains(accumulatedFieldPath),
              detail.presentRawFields.contains(countFieldPath) else {
            return .unavailable
        }

        var set = SystemLoadAverageSet()
        for window in SystemLoadAverageWindow.allCases {
            let verdictPoints = history(samples: samples, window: window)
            set.histories[window] = historySamples.map { history(samples: $0, window: window) }
                ?? verdictPoints
            guard let latest = verdictPoints.last,
                  now.timeIntervalSince(latest.timestamp) <= BatteryDischargeRate.rawObservationGap
            else {
                set.states[window] = .collecting
                continue
            }
            set.states[window] = latest.coversNominalWindow
                ? .measured(latest)
                : .partial(latest)
        }
        return set
    }

    static func history(
        samples: [RealtimeDataPoint],
        window: SystemLoadAverageWindow
    ) -> [SystemLoadAveragePoint] {
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        var segment: [RealtimeDataPoint] = []
        var segmentID = 0
        var result: [SystemLoadAveragePoint] = []

        for point in sorted {
            guard point.accumulatedSystemLoad != nil,
                  point.systemLoadAccumulatorCount != nil else {
                if !segment.isEmpty { segmentID += 1 }
                segment.removeAll(keepingCapacity: true)
                continue
            }

            if closesSegment(before: point, previous: segment.last) {
                segmentID += 1
                segment.removeAll(keepingCapacity: true)
            }
            segment.append(point)

            guard let start = windowStart(for: point, in: segment, window: window),
                  let value = average(from: start, to: point, window: window, segmentID: segmentID)
            else { continue }
            result.append(value)
        }

        return result
    }

    /// Segments never bridge a counter reset or an observation gap. Both would
    /// turn a difference into fiction: a reset makes the delta negative, and a
    /// gap makes the wall-clock span disagree with the samples the gauge
    /// actually collected.
    private static func closesSegment(
        before point: RealtimeDataPoint,
        previous: RealtimeDataPoint?
    ) -> Bool {
        guard let previous else { return false }
        let gapLimit = (previous.sampleCount > 1 || point.sampleCount > 1)
            ? BatteryDischargeRate.archivedObservationGap
            : BatteryDischargeRate.rawObservationGap
        if point.timestamp.timeIntervalSince(previous.timestamp) > gapLimit { return true }
        guard let previousAccumulated = previous.accumulatedSystemLoad,
              let currentAccumulated = point.accumulatedSystemLoad,
              let previousCount = previous.systemLoadAccumulatorCount,
              let currentCount = point.systemLoadAccumulatorCount else { return true }
        // Either counter moving backwards means a reboot or a gauge
        // recalibration. Restart rather than reporting a negative average.
        return currentAccumulated < previousAccumulated || currentCount < previousCount
    }

    /// Picks the span closest to the nominal window, preferring a real window
    /// over a short one but never inventing coverage: when the segment is still
    /// younger than the window, the oldest sample that moved the counter is
    /// used and the caller reports the shorter span it truly covers.
    private static func windowStart(
        for end: RealtimeDataPoint,
        in segment: [RealtimeDataPoint],
        window: SystemLoadAverageWindow
    ) -> RealtimeDataPoint? {
        guard let endCount = end.systemLoadAccumulatorCount else { return nil }
        var best: RealtimeDataPoint?
        var bestDistance = TimeInterval.greatestFiniteMagnitude
        var shortest: RealtimeDataPoint?

        for candidate in segment.dropLast().reversed() {
            guard let candidateCount = candidate.systemLoadAccumulatorCount,
                  candidateCount < endCount else { continue }
            let span = end.timestamp.timeIntervalSince(candidate.timestamp)
            shortest = candidate
            if span > window.maximumSeconds { break }
            guard span >= window.minimumSeconds else { continue }
            let distance = abs(span - window.targetSeconds)
            if distance < bestDistance {
                best = candidate
                bestDistance = distance
            }
        }
        return best ?? shortest
    }

    private static func average(
        from start: RealtimeDataPoint,
        to end: RealtimeDataPoint,
        window: SystemLoadAverageWindow,
        segmentID: Int
    ) -> SystemLoadAveragePoint? {
        guard let startAccumulated = start.accumulatedSystemLoad,
              let endAccumulated = end.accumulatedSystemLoad,
              let startCount = start.systemLoadAccumulatorCount,
              let endCount = end.systemLoadAccumulatorCount else { return nil }
        let sampleDelta = endCount - startCount
        let energyDelta = endAccumulated - startAccumulated
        guard sampleDelta > 0, energyDelta >= 0 else { return nil }

        let watts = Double(energyDelta) / Double(sampleDelta) / milliwattsPerWatt
        guard watts.isFinite, watts >= 0 else { return nil }

        return SystemLoadAveragePoint(
            timestamp: end.timestamp,
            window: window,
            watts: watts,
            startAccumulated: startAccumulated,
            endAccumulated: endAccumulated,
            startCount: startCount,
            endCount: endCount,
            windowSeconds: end.timestamp.timeIntervalSince(start.timestamp),
            gaugeSampleCount: sampleDelta,
            segmentID: segmentID
        )
    }
}
