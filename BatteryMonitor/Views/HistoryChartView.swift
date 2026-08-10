import SwiftUI
import Charts

struct ChargeHistoryRangeSummary: Equatable {
    let startPercent: Int
    let endPercent: Int
    let recoveredPercent: Int
    let capacityGainMah: Int?
}

struct ChargeHistoryBucket: Identifiable, Equatable {
    let timestamp: Date
    let percent: Double
    let isCharging: Bool
    let quality: MetricHelpTrendPoint.Quality

    var id: Date { timestamp }
}

enum ChargingHistoryAnalytics {
    static func samples(
        for range: MetricHelpTrendRange,
        from source: [RealtimeDataPoint]
    ) -> [RealtimeDataPoint] {
        let sorted = source.sorted { $0.timestamp < $1.timestamp }
        guard let latest = sorted.last?.timestamp else { return [] }
        let interval = range.bucketDuration
        let end = Date(timeIntervalSince1970: floor(latest.timeIntervalSince1970 / interval) * interval)
        let start = end.addingTimeInterval(-range.duration)
        return sorted.filter { $0.timestamp >= start && $0.timestamp < end }
    }

    static func summary(
        for range: MetricHelpTrendRange,
        from source: [RealtimeDataPoint]
    ) -> ChargeHistoryRangeSummary? {
        let visible = samples(for: range, from: source)
        guard let first = visible.first, let last = visible.last else { return nil }
        let capacityGain: Int?
        if let start = first.rawCurrentCapacity,
           let end = last.rawCurrentCapacity,
           end >= start {
            capacityGain = end - start
        } else {
            capacityGain = nil
        }
        return ChargeHistoryRangeSummary(
            startPercent: first.percent,
            endPercent: last.percent,
            recoveredPercent: max(0, last.percent - first.percent),
            capacityGainMah: capacityGain
        )
    }

    static func buckets(
        for range: MetricHelpTrendRange,
        from source: [RealtimeDataPoint]
    ) -> [ChargeHistoryBucket] {
        let visible = samples(for: range, from: source)
        let percentPoints = range.chartPoints(from: source.map {
            MetricHelpTrendPoint(
                timestamp: $0.timestamp,
                value: Double($0.percent),
                sampleCount: $0.sampleCount
            )
        })
        let halfBucket = range.bucketDuration / 2
        return percentPoints.map { point in
            let bucketSamples = visible.filter {
                abs($0.timestamp.timeIntervalSince(point.timestamp)) < halfBucket
            }
            return ChargeHistoryBucket(
                timestamp: point.timestamp,
                percent: point.value,
                isCharging: point.quality == .measured && bucketSamples.contains(where: isCharging),
                quality: point.quality
            )
        }
    }

    static func isCharging(_ point: RealtimeDataPoint) -> Bool {
        if let watts = point.chargingPower {
            return watts >= DashboardMetricSnapshot.chargeDirectionDeadBandWatts
        }
        return point.isOnAC && point.amperage > 50
    }
}

struct ChargingHistoryDashboard: View {
    let sessions: [ChargingSession]
    let activeSession: ChargingSessionProgress?
    let chargeSpeed: ChargeSpeedEstimate?
    let dataPoints: [RealtimeDataPoint]
    let archivedDataPoints: [RealtimeDataPoint]
    let isLoading: Bool
    let onRefresh: () -> Void

    @State private var selectedRange: MetricHelpTrendRange = .tenMinutes
    @State private var chartMetric: SessionChartMetric = .duration
    @State private var speedWindowMinutes = 10
    @State private var selectedChartDate: Date?

    private enum SessionChartMetric: String, CaseIterable, Identifiable {
        case duration
        case capacity

        var id: String { rawValue }
        var title: String {
            switch self {
            case .duration: return L("hist.metric_duration")
            case .capacity: return L("hist.metric_capacity")
            }
        }
    }

    private var historySource: [RealtimeDataPoint] {
        TelemetryHistoryArchive.mergedHistory(archive: archivedDataPoints, raw: dataPoints)
    }

    private var chartSessions: [ChargingSession] {
        Array(sessions.prefix(10).reversed())
    }

    private var hoveredSession: ChargingSession? {
        guard let selectedChartDate else { return nil }
        return chartSessions.min {
            abs($0.startAt.timeIntervalSince(selectedChartDate))
                < abs($1.startAt.timeIntervalSince(selectedChartDate))
        }
    }

    var body: some View {
        VStack(spacing: 20) {
            rangeOverview

            if let activeSession {
                activeSessionCard(activeSession)
            }

            sessionComparisonCard
            sessionListCard
        }
    }

    private var rangeOverview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                MetricGlyph(.stateOfCharge, tint: AppTheme.batteryGreen, scale: .compact)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("hist.overview_title"))
                        .font(AppTheme.Typography.sectionTitle)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(L("hist.overview_subtitle"))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textTertiary)
                }
                Spacer()
                Text(selectedRange.samplingSummary)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.textTertiary)
            }

            HStack(spacing: 10) {
                ForEach(MetricHelpTrendRange.allCases) { range in
                    rangeCard(range)
                }
            }

            let buckets = ChargingHistoryAnalytics.buckets(for: selectedRange, from: historySource)
            if buckets.isEmpty {
                collectingState
                    .frame(height: 190)
            } else {
                Chart(buckets) { bucket in
                    BarMark(
                        x: .value(L("rt.time"), bucket.timestamp),
                        y: .value(L("rt.percent"), bucket.percent)
                    )
                    .foregroundStyle(bucketStyle(bucket))
                    .opacity(bucket.quality == .fitted ? 0.42 : 1)
                    .cornerRadius(4)
                    .annotation(position: .overlay, alignment: .top, spacing: 4) {
                        if bucket.isCharging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.white)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .chartYScale(domain: 0...100)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, 25, 50, 75, 100]) { value in
                        AxisGridLine().foregroundStyle(AppTheme.divider)
                        AxisValueLabel {
                            if let percent = value.as(Int.self) { Text(LNum("%d%%", percent)) }
                        }
                    }
                }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
                .frame(height: 190)
                .accessibilityLabel(L("hist.overview_a11y"))
            }
        }
        .padding(AppTheme.Spacing.xl)
        .modifier(AppTheme.card())
    }

    private func rangeCard(_ range: MetricHelpTrendRange) -> some View {
        let summary = ChargingHistoryAnalytics.summary(for: range, from: historySource)
        return Button {
            selectedRange = range
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(range.title)
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if selectedRange == range {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                    }
                }
                if let summary {
                    Text(LNum("%d%% → %d%%", summary.startPercent, summary.endPercent))
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    HStack(spacing: 8) {
                        Text(L("hist.recovered_value", summary.recoveredPercent))
                        Text(capacityText(summary.capacityGainMah))
                    }
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                } else {
                    Text(L("hist.collecting"))
                        .font(.system(size: 12, weight: .medium))
                    Text(L("hist.capacity_unavailable"))
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(selectedRange == range ? AppTheme.selectionText : AppTheme.textSecondary)
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 86, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selectedRange == range
                          ? AppTheme.chargingBlue
                          : AppTheme.contrastOverlay(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(selectedRange == range ? AppTheme.chargingCyan.opacity(0.75) : AppTheme.cardBorder)
            )
        }
        .buttonStyle(.plain)
        .pointerOnHover()
        .accessibilityLabel(range.title)
    }

    private func activeSessionCard(_ session: ChargingSessionProgress) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    Circle().fill(AppTheme.batteryGreen.opacity(0.14)).frame(width: 34, height: 34)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(AppTheme.batteryGreen)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("hist.active_title"))
                        .font(AppTheme.Typography.sectionTitle)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(L("hist.active_since", session.startAt.formatted(date: .omitted, time: .shortened)))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textTertiary)
                }
                Spacer()
                Text(LNum("%d%% → %d%%", session.startPercent, session.currentPercent))
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(AppTheme.batteryGreen)
                    .monospacedDigit()
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                liveMetric(L("hist.active_duration"), MenuBarPresentation.durationText(Int(session.activeDurationSeconds / 60)))
                liveMetric(L("hist.recovered"), L("hist.recovered_value", session.recoveredPercent))
                liveMetric(L("hist.net_capacity"), capacityText(session.capacityGainMah))
                liveMetric(L("hist.current_speed"), activeSpeedText)
            }
        }
        .padding(AppTheme.Spacing.xl)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xl, style: .continuous)
                .fill(AppTheme.batteryGreen.opacity(0.055))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.xl, style: .continuous)
                .stroke(AppTheme.batteryGreen.opacity(0.28))
        )
    }

    private var activeSpeedText: String {
        guard let chargeSpeed else { return L("hist.capacity_unavailable") }
        let value = chargeSpeed.gainPercent(overMinutes: Double(speedWindowMinutes))
        let source = chargeSpeed.source == .measured ? L("hist.source_measured") : L("hist.source_derived")
        return L("hist.current_speed_value", value, speedWindowMinutes, source)
    }

    private func liveMetric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textTertiary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(AppTheme.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.contrastOverlay(0.035)))
    }

    private var sessionComparisonCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                MetricGlyph(.charging, tint: AppTheme.chargingCyan, scale: .compact)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("hist.comparison_title"))
                        .font(AppTheme.Typography.sectionTitle)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(L("hist.last_ten_sessions"))
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textTertiary)
                }
                Spacer()
                Picker("", selection: $chartMetric) {
                    ForEach(SessionChartMetric.allCases) { metric in
                        Text(metric.title).tag(metric)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 250)
            }

            if chartSessions.isEmpty {
                emptyState.frame(height: 180)
            } else {
                Chart {
                    ForEach(chartSessions) { session in
                        if let value = chartValue(session) {
                            BarMark(
                                x: .value(L("hist.table_date"), session.startAt),
                                y: .value(chartMetric.title, value)
                            )
                            .foregroundStyle(chartBarColor)
                            .opacity(hoveredSession == nil || hoveredSession?.id == session.id ? 1 : 0.42)
                            .cornerRadius(5)
                            .annotation(position: .top, spacing: 3) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(chartBarColor)
                                    .accessibilityHidden(true)
                            }
                        }
                    }

                    if let hoveredSession {
                        RuleMark(x: .value(L("hist.table_date"), hoveredSession.startAt))
                            .foregroundStyle(AppTheme.textTertiary.opacity(0.45))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .chartXSelection(value: $selectedChartDate)
                .chartYAxis { AxisMarks(position: .leading) }
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 6)) }
                .frame(height: 190)
                .accessibilityLabel(L("hist.comparison_a11y"))

                if let hoveredSession {
                    HStack(spacing: 12) {
                        Text(hoveredSession.startAt.formatted(date: .abbreviated, time: .shortened))
                        Text(chartValueText(hoveredSession))
                        Text(L("hist.range_value", hoveredSession.startPercent, hoveredSession.endPercent))
                    }
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.textSecondary)
                    .monospacedDigit()
                }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .modifier(AppTheme.card())
    }

    private var sessionListCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.accentPurple)
                Text(L("hist.records_title"))
                    .font(AppTheme.Typography.sectionTitle)
                    .foregroundStyle(AppTheme.textPrimary)
                Text(L("hist.record_count", sessions.count))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(AppTheme.textTertiary)
                Spacer()

                Picker("", selection: $speedWindowMinutes) {
                    Text(L("hist.speed_5m")).tag(5)
                    Text(L("hist.speed_10m")).tag(10)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)

                Button(action: onRefresh) {
                    Label(L("hist.refresh"), systemImage: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.chargingCyan)
                .disabled(isLoading)
                .pointerOnHover()
            }

            if isLoading && sessions.isEmpty {
                collectingState.frame(height: 150)
            } else if sessions.isEmpty {
                emptyState.frame(height: 180)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        tableHeader
                        ForEach(sessions) { session in
                            SessionHistoryRow(
                                session: session,
                                speedWindowMinutes: speedWindowMinutes,
                                highlighted: hoveredSession?.id == session.id
                            )
                        }
                    }
                    .frame(minWidth: 860)
                }
            }
        }
        .padding(AppTheme.Spacing.xl)
        .modifier(AppTheme.card())
    }

    private var tableHeader: some View {
        HStack(spacing: 12) {
            tableHeaderText(L("hist.table_date"), width: 170, alignment: .leading)
            tableHeaderText(L("hist.table_range"), width: 120)
            tableHeaderText(L("hist.recovered"), width: 90)
            tableHeaderText(L("hist.active_duration"), width: 105)
            tableHeaderText(L("hist.average_speed"), width: 170)
            tableHeaderText(L("hist.net_capacity"), width: 120, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.contrastOverlay(0.045)))
    }

    private func tableHeaderText(
        _ text: String,
        width: CGFloat,
        alignment: Alignment = .center
    ) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .foregroundStyle(AppTheme.textTertiary)
            .frame(width: width, alignment: alignment)
    }

    private var collectingState: some View {
        VStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(L("hist.collecting"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "battery.25")
                .font(.system(size: 34))
                .foregroundStyle(AppTheme.textTertiary)
            Text(L("hist.empty"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AppTheme.textSecondary)
            Text(L("hist.empty_hint"))
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func bucketStyle(_ bucket: ChargeHistoryBucket) -> AnyShapeStyle {
        if bucket.isCharging {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [AppTheme.batteryGreen, AppTheme.chargingCyan],
                    startPoint: .bottom,
                    endPoint: .top
                )
            )
        }
        return AnyShapeStyle(AppTheme.chargingBlue.opacity(0.45))
    }

    private var chartBarColor: Color {
        chartMetric == .duration ? AppTheme.accentPurple : AppTheme.batteryGreen
    }

    private func chartValue(_ session: ChargingSession) -> Double? {
        switch chartMetric {
        case .duration: return session.activeDurationSeconds / 60
        case .capacity: return session.capacityGainMah.map(Double.init)
        }
    }

    private func chartValueText(_ session: ChargingSession) -> String {
        switch chartMetric {
        case .duration: return L("hist.duration_value", session.durationMinutes)
        case .capacity: return capacityText(session.capacityGainMah)
        }
    }

    private func capacityText(_ value: Int?) -> String {
        guard let value else { return L("hist.capacity_unavailable") }
        return L("hist.capacity_value", value)
    }
}

private struct SessionHistoryRow: View {
    let session: ChargingSession
    let speedWindowMinutes: Int
    let highlighted: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.startAt.formatted(date: .abbreviated, time: .shortened))
                    if session.coverage == .partial {
                        Text(L("hist.partial"))
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(AppTheme.batteryYellow)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(AppTheme.batteryYellow.opacity(0.12)))
                    }
                }
                Text(session.endAt.formatted(date: .omitted, time: .shortened))
                    .foregroundStyle(AppTheme.textTertiary)
            }
            .frame(width: 170, alignment: .leading)

            rowValue(L("hist.range_value", session.startPercent, session.endPercent), width: 120)
            rowValue(L("hist.recovered_value", session.recoveredPercent), width: 90, color: AppTheme.batteryGreen)
            rowValue(L("hist.duration_value", session.durationMinutes), width: 105)
            rowValue(
                L("hist.average_speed_value", session.averageGainPercent(overMinutes: Double(speedWindowMinutes)), speedWindowMinutes),
                width: 170,
                color: AppTheme.chargingCyan
            )
            rowValue(capacityText, width: 120, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(highlighted ? AppTheme.chargingBlue.opacity(0.09) : .clear)
        )
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private var capacityText: String {
        guard let value = session.capacityGainMah else { return L("hist.capacity_unavailable") }
        return L("hist.capacity_value", value)
    }

    private func rowValue(
        _ value: String,
        width: CGFloat,
        alignment: Alignment = .center,
        color: Color = AppTheme.textSecondary
    ) -> some View {
        Text(value)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(color)
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(width: width, alignment: alignment)
    }
}
