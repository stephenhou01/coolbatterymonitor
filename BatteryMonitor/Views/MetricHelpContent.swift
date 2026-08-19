import SwiftUI

enum MetricHelpResultStyle: Equatable {
    case primary
    case stable
    case current

    var tint: Color {
        switch self {
        case .primary: return AppTheme.chargingCyan
        case .stable: return AppTheme.accentPurple
        case .current: return AppTheme.batteryYellow
        }
    }
}

/// A comparison value shown alongside the primary result. Runtime uses this to
/// keep the macOS value visually dominant while exposing two clearly-derived
/// estimates in the same question-mark drawer.
struct MetricHelpResult: Identifiable, Equatable {
    let id: String
    let title: String
    let value: String
    let note: String
    let style: MetricHelpResultStyle
}

struct MetricHelpTrendPoint: Identifiable, Equatable {
    enum Quality: Equatable {
        case measured, estimated, fitted

        /// The one place a persisted power quality becomes a chart marker. Both
        /// the help sheet and the Trends page used to inline `== .estimated`,
        /// which quietly drew a fitted sample as a measured one.
        init(_ quality: PowerValueQuality?) {
            switch quality {
            case .fitted: self = .fitted
            case .estimated: self = .estimated
            case .stable, nil: self = .measured
            }
        }
    }

    let timestamp: Date
    let value: Double
    var quality: Quality = .measured
    var segmentID: Int = 0
    var sampleCount: Int = 1

    var id: String { "\(timestamp.timeIntervalSince1970)-\(segmentID)" }
}

enum MetricHelpTrendPresentation: Equatable {
    /// Numeric telemetry is averaged into closed, fixed buckets.
    case averaged
    /// Event-driven state keeps exact transition times and draws flat steps.
    case stateChanges
}

enum MetricHelpTrendRange: String, CaseIterable, Identifiable {
    case tenMinutes
    case oneHour
    case twentyFourHours

    var id: String { rawValue }

    var duration: TimeInterval {
        switch self {
        case .tenMinutes: return 10 * 60
        case .oneHour: return 60 * 60
        case .twentyFourHours: return 24 * 60 * 60
        }
    }

    var title: String {
        switch self {
        case .tenMinutes:
            return dashboardText("p.trend_last_10min")
        case .oneHour:
            return dashboardText("p.trend_last_1h")
        case .twentyFourHours:
            return dashboardText("p.trend_last_24h")
        }
    }

    var targetPointCount: Int {
        switch self {
        case .tenMinutes: return 10
        case .oneHour: return 20
        case .twentyFourHours: return 40
        }
    }

    var bucketDuration: TimeInterval {
        duration / Double(targetPointCount)
    }

    var samplingSummary: String {
        switch self {
        case .tenMinutes: return "10 × 1 min"
        case .oneHour: return "20 × 3 min"
        case .twentyFourHours: return "40 × 36 min"
        }
    }

    /// All ranges use fixed, closed mean buckets: 10 min = 10 one-minute
    /// buckets, 1 h = 20 three-minute buckets, and 24 h = 40 thirty-six-minute
    /// buckets. The still-open bucket is deliberately omitted, so ten-second
    /// polling cannot make a chart promise a faster visible cadence.
    /// Only short bounded holes are fitted; longer offline periods remain
    /// separate line segments.
    func chartPoints(
        from points: [MetricHelpTrendPoint],
        maximumCount: Int = 240,
        presentation: MetricHelpTrendPresentation = .averaged,
        preservesSourceSegments: Bool = false
    ) -> [MetricHelpTrendPoint] {
        let sorted = points.filter { $0.value.isFinite }.sorted { $0.timestamp < $1.timestamp }
        guard let latest = sorted.last?.timestamp else { return [] }
        if presentation == .stateChanges {
            return stateChangePoints(sorted, latest: latest)
        }
        let interval = bucketDuration
        let end = Date(
            timeIntervalSince1970: floor(latest.timeIntervalSince1970 / interval) * interval
        )
        let start = end.addingTimeInterval(-duration)
        let visible = sorted.filter { $0.timestamp >= start && $0.timestamp < end }
        if preservesSourceSegments {
            return segmentedBuckets(visible, start: start, count: targetPointCount)
        }
        return bucketed(visible, start: start, count: targetPointCount)
    }

    private func segmentedBuckets(
        _ points: [MetricHelpTrendPoint],
        start: Date,
        count: Int
    ) -> [MetricHelpTrendPoint] {
        guard count > 0 else { return [] }
        let interval = duration / Double(count)
        let grouped = Dictionary(grouping: points) { point in
            SegmentBucket(
                index: Int(floor(point.timestamp.timeIntervalSince(start) / interval)),
                segmentID: point.segmentID
            )
        }

        return grouped.compactMap { key, bucket -> MetricHelpTrendPoint? in
            guard (0..<count).contains(key.index), !bucket.isEmpty else { return nil }
            let weight = bucket.reduce(0) { $0 + max(1, $1.sampleCount) }
            let value = bucket.reduce(0.0) {
                $0 + $1.value * Double(max(1, $1.sampleCount))
            } / Double(weight)
            return MetricHelpTrendPoint(
                timestamp: start.addingTimeInterval((Double(key.index) + 0.5) * interval),
                value: value,
                quality: bucket.contains(where: { $0.quality == .estimated })
                    ? .estimated : .measured,
                segmentID: key.segmentID,
                sampleCount: weight
            )
        }
        .sorted {
            if $0.timestamp == $1.timestamp { return $0.segmentID < $1.segmentID }
            return $0.timestamp < $1.timestamp
        }
    }

    private struct SegmentBucket: Hashable {
        let index: Int
        let segmentID: Int
    }

    /// Charger attachment and negotiated rating are discrete states. Averaging
    /// them would invent impossible adapters (65 W + 30 W becoming 47.5 W), so
    /// preserve the exact changes and add a range-boundary anchor when the state
    /// began before the selected window.
    private func stateChangePoints(
        _ points: [MetricHelpTrendPoint],
        latest: Date
    ) -> [MetricHelpTrendPoint] {
        let start = latest.addingTimeInterval(-duration)
        let grouped = Dictionary(grouping: points, by: \.segmentID)
        var visible: [MetricHelpTrendPoint] = []

        for segmentID in grouped.keys.sorted() {
            guard let segment = grouped[segmentID]?.sorted(by: { $0.timestamp < $1.timestamp }),
                  let first = segment.first,
                  let last = segment.last,
                  last.timestamp >= start,
                  first.timestamp <= latest else { continue }

            if first.timestamp < start,
               let anchor = segment.last(where: { $0.timestamp <= start }) {
                visible.append(MetricHelpTrendPoint(
                    timestamp: start,
                    value: anchor.value,
                    quality: .measured,
                    segmentID: segmentID,
                    sampleCount: anchor.sampleCount
                ))
            }
            visible.append(contentsOf: segment.filter {
                $0.timestamp >= start && $0.timestamp <= latest
            })
        }

        // Consecutive duplicate states carry no new information, except that the
        // final duplicate extends a horizontal line to the latest observation.
        var compact: [MetricHelpTrendPoint] = []
        for point in visible.sorted(by: { $0.timestamp < $1.timestamp }) {
            if compact.count >= 2,
               let last = compact.last,
               let beforeLast = compact.dropLast().last,
               last.segmentID == point.segmentID,
               beforeLast.segmentID == point.segmentID,
               abs(last.value - point.value) < 0.001,
               abs(beforeLast.value - point.value) < 0.001 {
                compact[compact.count - 1] = point
            } else {
                compact.append(point)
            }
        }
        return compact
    }

    private func bucketed(_ points: [MetricHelpTrendPoint], start: Date, count: Int) -> [MetricHelpTrendPoint] {
        guard count > 0 else { return [] }
        let interval = duration / Double(count)
        var buckets = Array(repeating: [MetricHelpTrendPoint](), count: count)
        for point in points {
            let index = Int(floor(point.timestamp.timeIntervalSince(start) / interval))
            guard buckets.indices.contains(index) else { continue }
            buckets[index].append(point)
        }

        var slots: [MetricHelpTrendPoint?] = buckets.enumerated().map { index, bucket in
            guard !bucket.isEmpty else { return nil }
            let weight = bucket.reduce(0) { $0 + max(1, $1.sampleCount) }
            let value = bucket.reduce(0.0) { $0 + $1.value * Double(max(1, $1.sampleCount)) } / Double(weight)
            return MetricHelpTrendPoint(
                timestamp: start.addingTimeInterval((Double(index) + 0.5) * interval),
                value: value,
                quality: bucket.contains(where: { $0.quality == .estimated })
                    ? .estimated : .measured,
                sampleCount: weight
            )
        }

        let maximumFittedRun = self == .oneHour ? 2 : 1
        var index = 0
        while index < slots.count {
            guard slots[index] == nil else { index += 1; continue }
            let gapStart = index
            while index < slots.count, slots[index] == nil { index += 1 }
            let gapEnd = index
            let gapLength = gapEnd - gapStart
            guard gapLength <= maximumFittedRun,
                  gapStart > 0, gapEnd < slots.count,
                  let left = slots[gapStart - 1], let right = slots[gapEnd] else { continue }
            for offset in 0..<gapLength {
                let fraction = Double(offset + 1) / Double(gapLength + 1)
                slots[gapStart + offset] = MetricHelpTrendPoint(
                    timestamp: start.addingTimeInterval((Double(gapStart + offset) + 0.5) * interval),
                    value: left.value + (right.value - left.value) * fraction,
                    quality: .fitted,
                    sampleCount: 0
                )
            }
        }

        var segment = 0
        var foundGap = false
        return slots.compactMap { slot in
            guard var point = slot else { foundGap = true; return nil }
            if foundGap { segment += 1; foundGap = false }
            point.segmentID = segment
            return point
        }
    }
}

/// A trend chart carried by a help panel. Kept as data rather than a view so
/// every metric can offer one without the drawer knowing which metric it is.
struct MetricHelpTrend: Equatable {
    let title: String
    /// The headline figure shown beside the title — normally the latest sample.
    let latestText: String
    let note: String
    /// Suffix for the hover readout and the y-axis labels, e.g. `W` or `℃`.
    let unit: String
    let tint: Color
    let points: [MetricHelpTrendPoint]
    /// Dashed reference line, e.g. an adapter's negotiated ceiling.
    var ceiling: Double? = nil
    /// Number of decimals used by hover and y-axis labels. Most physical metrics
    /// use one; capacity discharge rates need two or every normal reading rounds
    /// to 0.0.
    var valueFractionDigits: Int = 1
    /// Keep explicit observation boundaries through fixed-bucket reduction.
    /// Used by rates where sleep, charging and gauge recalibration must remain
    /// visible as breaks instead of being averaged or interpolated away.
    var preservesSourceSegments: Bool = false
    /// Power starts the y axis at zero, because "half the wattage" should look
    /// like half. Temperature does not: a 0℃ floor would flatten every real
    /// swing a battery actually makes.
    var baselineAtZero: Bool = true
    /// Adapter identity is a state timeline; all other metrics use averaged
    /// numeric telemetry unless they explicitly opt in.
    var presentation: MetricHelpTrendPresentation = .averaged
    /// The same number `latestText` was formatted from, carried numerically so
    /// the chart can mark it.
    ///
    /// The line itself cannot show it: `chartPoints` drops the still-open bucket
    /// on purpose, and the last closed bucket is a mean, so a reading that
    /// arrives mid-bucket is diluted — a card reading 1,835 mA sat above a line
    /// ending at 918 mA, which is (1835 + 0) / 2. Both figures were right and
    /// they still contradicted each other, because they are not the same
    /// measurement. Kept as a separate unconnected mark rather than appended to
    /// `points` so the mean-bucket line keeps its own meaning.
    var currentValue: Double? = nil
    /// When `currentValue` was read. Deliberately its own real timestamp rather
    /// than the last bucket's: the reading belongs to a later moment, and
    /// stacking it on the last bucket's x would read as "that bucket was 1,835".
    /// The cost is that Charts widens the x domain slightly, shifting the bucket
    /// points left by about one bucket's width.
    var currentTimestamp: Date? = nil
    /// Shown instead of the chart when there are not yet two samples.
    var waitingText: String = dashboardText("p.adapter_trend_waiting")

    var isPlottable: Bool { points.count >= 2 }

    func formattedValue(_ value: Double) -> String {
        let digits = min(max(valueFractionDigits, 0), 3)
        return LNum("%.\(digits)f", value)
    }
}

struct MetricAdapterHistoryEvent: Identifiable, Equatable {
    let id: String
    let kind: AdapterUsageEventKind
    let timestamp: Date
    let title: String
    let detail: String
}

/// Consumer-facing adapter identity and usage history. The technical PD fields
/// remain available in the raw-field section, while this block answers the
/// product questions: which charger, when it changed, and how long it has been
/// connected this time.
struct MetricAdapterUsage: Equatable {
    let stateTitle: String
    let stateDetail: String
    let isConnected: Bool
    let modelLabel: String
    let modelText: String
    let powerLabel: String
    let powerText: String
    let durationLabel: String
    let durationText: String
    let durationNote: String
    let trend: MetricHelpTrend
    let eventsTitle: String
    let events: [MetricAdapterHistoryEvent]
    let emptyEventsText: String
}

/// Content shared by every question-mark affordance on the final dashboard.
/// Keeping the explanation as data lets the same drawer serve top-level answers,
/// formulas, reference rows, and the hardware table.
struct MetricHelpContent: Identifiable, Equatable {
    let id: String
    let title: String
    let summary: String
    let result: String
    let rawFields: [MetricRawField]
    let formula: String
    let substitution: String
    let source: String
    /// The read time shared by every `.live` field in this card. One IOKit
    /// property snapshot backs the whole card, so one read time is honest.
    var readAt: MetricReadStamp? = nil
    var comparisonResults: [MetricHelpResult] = []
    var adapterUsage: MetricAdapterUsage? = nil
    /// Optional history for metrics that move within the rolling 24-hour
    /// buffer. Cycle count and health are deliberately left without one because
    /// the ten-second sampler does not add meaningful resolution for them.
    var trend: MetricHelpTrend? = nil
    /// Extra histories that deserve their own scale and labels inside the same
    /// help drawer. Battery level uses this for the two raw mAh counters instead
    /// of squeezing percentage and capacity onto one misleading axis.
    var additionalTrends: [MetricHelpTrend] = []
}

/// Carries the poll timestamp down to every help button so an open drawer can
/// refresh without any card having to build its help content speculatively.
/// Defaults to `.distantPast`, so a button outside the dashboard simply never
/// auto-refreshes instead of crashing.
private struct DashboardDataVersionKey: EnvironmentKey {
    static let defaultValue = Date.distantPast
}

extension EnvironmentValues {
    var dashboardDataVersion: Date {
        get { self[DashboardDataVersionKey.self] }
        set { self[DashboardDataVersionKey.self] = newValue }
    }
}
