import SwiftUI
import Charts

struct MetricHelpButton: View {
    /// An autoclosure, which is the whole point: a heavy page holds ~50 of these
    /// buttons, and building every card's formula, substitution and raw-field
    /// list on every redraw — for panels nobody has opened — was the largest
    /// single cost of a page. Taking it unevaluated keeps every call site
    /// unchanged while deferring the work to the tap.
    let content: () -> MetricHelpContent
    @Binding var selection: MetricHelpContent?

    @Environment(\.dashboardDataVersion) private var dataVersion
    /// Set only while this button's own panel is the one on screen, so exactly
    /// one content object gets rebuilt per poll instead of fifty.
    @State private var presentedID: String?

    init(content: @autoclosure @escaping () -> MetricHelpContent,
         selection: Binding<MetricHelpContent?>) {
        self.content = content
        self._selection = selection
    }

    var body: some View {
        Button {
            let built = content()
            presentedID = built.id
            selection = built
        } label: {
            Text("?")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(AppTheme.textSecondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(AppTheme.contrastOverlay(0.055)))
                .overlay(Circle().stroke(AppTheme.contrastOverlay(0.10), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .pointerOnHover()
        .accessibilityLabel(dashboardText("p.help_open"))
        .help(dashboardText("p.help_open"))
        // The drawer holds a value copy, so it would otherwise freeze at the
        // moment of the tap. Rebuild on each poll, but only for the panel that is
        // actually open — `content()` here is the closure from the current body
        // pass, so it reads current data.
        .onChange(of: dataVersion) { _, _ in
            guard let presentedID, selection?.id == presentedID else { return }
            selection = content()
        }
        // Another button took over, or the drawer was dismissed: stop refreshing.
        .onChange(of: selection?.id) { _, newID in
            if newID != presentedID { presentedID = nil }
        }
    }
}

/// One chart shape for every help panel, so hovering behaves identically
/// wherever a trend appears. Selection state lives here rather than in the
/// drawer: each chart tracks its own pointer, and nothing has to be reset when
/// the drawer swaps to another metric.
struct MetricTrendChart: View {
    let trend: MetricHelpTrend
    var height: CGFloat = 170

    /// Where the pointer is on the x axis, driven by Charts' own
    /// `chartXSelection`. nil whenever the pointer is outside the plot.
    @State private var selectedDate: Date?

    private var hoveredPoint: MetricHelpTrendPoint? {
        if trend.presentation == .stateChanges {
            return MetricHelpDrawer.stateTrendPoint(trend.points, at: selectedDate)
        }
        return MetricHelpDrawer.nearestTrendPoint(trend.points, to: selectedDate)
    }

    /// Where the scroll window has been dragged to, or nil for "follow the
    /// newest reading" — which is how it starts and what it returns to whenever a
    /// new bucket closes. Keeping the untouched state as nil rather than a
    /// concrete date avoids having to seed it before the first render, which
    /// would show the oldest bucket for a frame and then jump.
    @State private var scrollX: Date?

    private var lowestValue: Double {
        trend.points.map(\.value).min() ?? 0
    }

    private var highestValue: Double {
        trend.points.map(\.value).max() ?? 0
    }

    /// Typical spacing between plotted points. Median rather than mean so one
    /// long gap in an event series does not stretch the axis padding.
    private var medianPointGap: TimeInterval {
        let dates = trend.points.map(\.timestamp).sorted()
        guard dates.count > 1 else { return 60 }
        let gaps = zip(dates, dates.dropFirst()).map { $1.timeIntervalSince($0) }.sorted()
        return max(gaps[gaps.count / 2], 1)
    }

    /// Pin the x scale by domain instead of padding its range. `.plotDimension`
    /// padding insets the plotted marks without moving the axis labels with
    /// them, which left every time label sitting a short distance to the right
    /// of the point it belongs to. Padding the domain keeps marks and ticks on
    /// one mapping, so a point sits exactly on its own gridline.
    private var xDomain: ClosedRange<Date> {
        let dates = trend.points.map(\.timestamp).sorted()
        let first = dates.first ?? Date()
        let last = max(dates.last ?? first, trend.currentTimestamp ?? first)
        let pad = medianPointGap * 0.6
        return first.addingTimeInterval(-pad)...last.addingTimeInterval(pad)
    }

    /// How much of the domain is on screen at once, in seconds. Charts scrolls
    /// the plot content while keeping both axes pinned, which is the whole reason
    /// this replaced an outer `ScrollView`: that one scrolled the y-axis labels
    /// out of the viewport along with the line, leaving a chart with no scale.
    ///
    /// 8.5 buckets, because the drawer is a fixed 470pt wide: about 340pt of plot
    /// after the y-axis gutter, and an 8.5pt monospaced `HH:mm` measures 32pt, so
    /// anything tighter than ~40pt per bucket starts colliding. Returning the
    /// full span when it is shorter leaves short series unscrolled.
    private var visibleDomainLength: TimeInterval {
        let full = xDomain.upperBound.timeIntervalSince(xDomain.lowerBound)
        return min(full, medianPointGap * 8.5)
    }

    /// Left edge of the window that shows the newest reading.
    private var trailingScrollX: Date {
        xDomain.upperBound.addingTimeInterval(-visibleDomainLength)
    }

    /// `chartScrollPosition` needs a non-optional plottable, so nil resolves to
    /// the trailing edge on every read.
    private var scrollBinding: Binding<Date> {
        Binding(get: { scrollX ?? trailingScrollX }, set: { scrollX = $0 })
    }

    /// The two endpoints of the dashed stub joining the last closed bucket to
    /// the live diamond. Empty whenever there is no current reading, so metrics
    /// without one are unchanged.
    private var currentLink: [CurrentLinkPoint] {
        guard let current = trend.currentValue,
              let currentAt = trend.currentTimestamp,
              let last = trend.points.last,
              currentAt > last.timestamp else { return [] }
        return [
            CurrentLinkPoint(id: 0, timestamp: last.timestamp, value: last.value),
            CurrentLinkPoint(id: 1, timestamp: currentAt, value: current)
        ]
    }

    private struct CurrentLinkPoint: Identifiable {
        let id: Int
        let timestamp: Date
        let value: Double
    }

    /// Keep labels inside the plot at vertical extrema. Intermediate points
    /// still alternate to reduce collisions when adjacent readings are close.
    private func dataLabelPosition(for point: MetricHelpTrendPoint, index: Int) -> AnnotationPosition {
        let span = highestValue - lowestValue
        guard span > 0.000_001 else { return .top }
        let tolerance = max(span * 0.000_001, 0.000_001)
        if abs(point.value - highestValue) <= tolerance { return .bottom }
        if abs(point.value - lowestValue) <= tolerance { return .top }
        return index.isMultiple(of: 2) ? .top : .bottom
    }

    var body: some View {
        Chart {
            ForEach(Array(trend.points.enumerated()), id: \.element.id) { index, point in
                LineMark(
                    x: .value("Time", point.timestamp),
                    y: .value("Value", point.value),
                    series: .value("Segment", point.segmentID)
                )
                .foregroundStyle(trend.tint)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(trend.presentation == .stateChanges ? .stepStart : .linear)

                PointMark(
                    x: .value("Point time", point.timestamp),
                    y: .value("Point value", point.value)
                )
                .foregroundStyle(trend.tint)
                .symbolSize(24)
                .annotation(
                    position: dataLabelPosition(for: point, index: index),
                    alignment: .center,
                    spacing: 4,
                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                ) {
                    Text(MetricHelpDrawer.trendDataLabelText(
                        point,
                        unit: trend.unit,
                        fractionDigits: trend.valueFractionDigits
                    ))
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(AppTheme.textPrimary)
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5)
                        .fill(AppTheme.surfaceRaised.opacity(0.92)))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(trend.tint.opacity(0.22)))
                }

                if point.quality == .fitted {
                    PointMark(
                        x: .value("Fitted time", point.timestamp),
                        y: .value("Fitted value", point.value)
                    )
                    .foregroundStyle(AppTheme.surfaceRaised)
                    .symbolSize(10)
                }
            }

            if let ceiling = trend.ceiling, ceiling > 0 {
                RuleMark(y: .value("Ceiling", ceiling))
                    .foregroundStyle(AppTheme.batteryYellow.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }

            // Dashed, and on its own series, because the diamond is a live
            // reading while the line is closed-bucket means: a solid join
            // would claim the current value is a bucket like the others.
            // With no join at all the chart simply read as broken.
            ForEach(currentLink) { link in
                LineMark(
                    x: .value("Link time", link.timestamp),
                    y: .value("Link value", link.value),
                    series: .value("Segment", Int.min)
                )
                .foregroundStyle(trend.tint.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 3]))
                .interpolationMethod(trend.presentation == .stateChanges ? .stepStart : .linear)
            }

            // Sits outside the ForEach on purpose, so it joins no bucket
            // `series`. Putting it in as a single-element segment would
            // instead have it picked up by the generic PointMark above,
            // given a bucket-style annotation, and counted into
            // `nearestTrendPoint`, `trendXAxisTickDates` and `chartWidth` —
            // all of which treat it as a mean bucket, which is exactly what
            // it is not. The dashed link above carries no annotation and
            // enters none of those, so that stays true.
            if let current = trend.currentValue, let currentAt = trend.currentTimestamp {
                PointMark(
                    x: .value("Current time", currentAt),
                    y: .value("Current value", current)
                )
                .foregroundStyle(trend.tint)
                .symbol(.diamond)
                .symbolSize(44)
                .annotation(
                    position: .top,
                    alignment: .center,
                    spacing: 4,
                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                ) {
                    Text(
                        trend.unit.isEmpty
                            ? trend.formattedValue(current)
                            : "\(trend.formattedValue(current)) \(trend.unit)"
                    )
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(trend.tint)
                    .monospacedDigit()
                    .fixedSize()
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 5)
                        .fill(AppTheme.surfaceRaised.opacity(0.92)))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .stroke(trend.tint.opacity(0.5)))
                }
            }

            if let hovered = hoveredPoint {
                RuleMark(x: .value("Hovered", hovered.timestamp))
                    .foregroundStyle(trend.tint.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        Text(MetricHelpDrawer.trendHoverText(
                            hovered,
                            unit: trend.unit,
                            fractionDigits: trend.valueFractionDigits
                        ))
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(AppTheme.textPrimary)
                        .monospacedDigit()
                        .fixedSize()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7)
                            .fill(AppTheme.surfaceRaised.opacity(0.96)))
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .stroke(AppTheme.cardBorder))
                    }
                PointMark(x: .value("Hovered", hovered.timestamp),
                          y: .value("Value", hovered.value))
                    .foregroundStyle(trend.tint)
                    .symbolSize(46)
            }
        }
        .chartXSelection(value: $selectedDate)
        .chartXAxis {
            AxisMarks(values: MetricHelpDrawer.trendXAxisTickDates(trend.points)) { _ in
                // The pull line the label hangs from. Every plotted bucket
                // gets one, so a point can be traced straight down to the
                // minute it was measured — and any residual offset between
                // mark and tick is visible instead of guessed at.
                AxisGridLine()
                    .foregroundStyle(AppTheme.contrastOverlay(0.11))
                AxisTick(length: 4)
                    .foregroundStyle(AppTheme.contrastOverlay(0.2))
                // Collision resolution off: the tick set is already thinned
                // to what fits, and silently hiding labels would undo the
                // point of labelling every bucket.
                AxisValueLabel(
                    format: .dateTime.hour().minute(),
                    anchor: .top,
                    collisionResolution: .disabled
                )
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .chartXScale(domain: xDomain)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(AppTheme.contrastOverlay(0.05))
                AxisValueLabel {
                    if let number = value.as(Double.self) {
                        Text("\(trend.formattedValue(number))\(trend.unit)")
                    }
                }
                .foregroundStyle(AppTheme.textTertiary)
            }
        }
        .chartYScale(domain: domain)
        // Charts' own scrolling, not an outer ScrollView: it moves the plot
        // content while leaving both axes in place. The previous wrapper
        // scrolled the y-axis labels away with the line, so any series long
        // enough to scroll — eight buckets was already enough — lost its
        // scale entirely.
        .chartScrollableAxes(.horizontal)
        .chartXVisibleDomain(length: visibleDomainLength)
        .chartScrollPosition(x: scrollBinding)
        // Follow each newly closed bucket, which the old trailing scroll anchor
        // did for free. Between buckets the window stays where it was dragged to,
        // so scrolling back to read older readings is not undone a second later.
        .onChange(of: trend.points.last?.timestamp) { _, _ in
            scrollX = nil
        }
        .frame(height: height)
    }

    /// Power reads from zero so "half the wattage" looks like half. Temperature
    /// gets a padded window around its own range instead, because a 0℃ floor
    /// would render every real swing as a flat line.
    /// `chartYScale` clips rather than scrolls, so the current-value mark has to
    /// be inside the domain or it renders pinned to the plot edge. Folded in the
    /// same way `ceiling` already is: a 918 mA peak of bucket means with a
    /// 1,835 mA current reading has to scale to 1,835, even though that pushes
    /// the mean line into the lower half of the plot.
    private var domain: ClosedRange<Double> {
        let values = trend.points.map(\.value) + [trend.currentValue].compactMap { $0 }
        let peak = max(values.max() ?? 0, trend.ceiling ?? 0)
        guard !trend.baselineAtZero else {
            return 0...(max(peak, 1) * 1.08)
        }
        let low = values.min() ?? 0
        let pad = max((peak - low) * 0.18, 0.5)
        return (low - pad)...(peak + pad)
    }
}

/// Window-level trailing drawer. ContentView owns the selection so the panel is
/// not clipped by the dashboard's ScrollView.
struct MetricHelpDrawer: View {
    let content: MetricHelpContent
    let onClose: () -> Void
    @Environment(\.showSystemFieldNames) private var showSystemFieldNames
    @FocusState private var closeFocused: Bool
    @State private var selectedTrendRange: MetricHelpTrendRange = .tenMinutes
    var body: some View {
        HStack(spacing: 0) {
            Button(action: onClose) {
                Color.black.opacity(0.58)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    drawerHeader

                    VStack(alignment: .leading, spacing: 7) {
                        Text(content.title)
                            .font(.system(size: 23, weight: .bold, design: .rounded))
                            .foregroundStyle(AppTheme.textPrimary)
                        Text(SystemFieldPresentation.explanatoryText(
                            content.summary,
                            rawFieldNames: content.rawFields.map(\.name),
                            showRaw: showSystemFieldNames
                        ))
                            .font(.system(size: 12.5))
                            .foregroundStyle(AppTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineSpacing(4)
                    }

                    resultBlock
                    adapterHistoryBlock
                    trendBlock
                    rawFieldsBlock
                    formulaBlock
                    sourceBlock
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 24)
            }
            .frame(width: 470)
            .background(
                LinearGradient(
                    colors: [AppTheme.surfaceRaised, AppTheme.cardBackground],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(AppTheme.chargingCyan.opacity(0.22))
                    .frame(width: 1)
            }
            .shadow(color: .black.opacity(0.55), radius: 30, x: -12)
        }
        .ignoresSafeArea()
        .transition(.opacity.combined(with: .move(edge: .trailing)))
        .onAppear { closeFocused = true }
        .onChange(of: content.id) { _, _ in selectedTrendRange = .tenMinutes }
        .onExitCommand(perform: onClose)
        .accessibilityElement(children: .contain)
    }

    private var drawerHeader: some View {
        HStack {
            Text(dashboardText("p.help_title"))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(1.1)
                .foregroundStyle(AppTheme.chargingCyan)
            Spacer()
            Button(action: onClose) {
                Label(dashboardText("p.help_close"), systemImage: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(AppTheme.contrastOverlay(0.05)))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .focused($closeFocused)
            .pointerOnHover()
        }
        .padding(.bottom, 14)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.contrastOverlay(0.07)).frame(height: 1)
        }
    }

    private var resultBlock: some View {
        return VStack(alignment: .leading, spacing: 9) {
            drawerEyebrow(dashboardText("p.help_current"))

            if let usage = content.adapterUsage {
                adapterUsageBlock(usage)
            } else if content.comparisonResults.isEmpty {
                Text(content.result)
                    .font(.system(size: 27, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.chargingCyan)
                    .minimumScaleFactor(0.75)
                    .lineLimit(2)
            } else {
                if let primary = content.comparisonResults.first {
                    comparisonResultCard(primary, primary: true)
                }
                HStack(alignment: .top, spacing: 9) {
                    ForEach(content.comparisonResults.dropFirst()) { item in
                        comparisonResultCard(item, primary: false)
                    }
                }
            }
        }
    }

    private func adapterUsageBlock(_ usage: MetricAdapterUsage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 11) {
                Image(systemName: usage.isConnected ? "powerplug.fill" : "powerplug")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(usage.isConnected ? AppTheme.chargingCyan : AppTheme.textTertiary)
                    .frame(width: 40, height: 40)
                    .background(
                        RoundedRectangle(cornerRadius: 11)
                            .fill((usage.isConnected ? AppTheme.chargingCyan : AppTheme.textTertiary).opacity(0.08))
                    )
                VStack(alignment: .leading, spacing: 3) {
                    Text(usage.stateTitle)
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.textPrimary)
                    Text(usage.stateDetail)
                        .font(.system(size: 9.5))
                        .foregroundStyle(AppTheme.textTertiary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                Text(dashboardText(usage.isConnected
                                   ? "p.adapter_in_use_badge"
                                   : "p.adapter_unplugged_badge"))
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(usage.isConnected ? AppTheme.batteryGreen : AppTheme.textTertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(Capsule().fill((usage.isConnected ? AppTheme.batteryGreen : AppTheme.textTertiary).opacity(0.08)))
            }

            HStack(spacing: 7) {
                adapterUsageMetric(icon: "powerplug.fill", label: usage.modelLabel,
                                   value: usage.modelText, tint: AppTheme.chargingCyan)
                adapterUsageMetric(icon: "bolt.fill", label: usage.powerLabel,
                                   value: usage.powerText, tint: AppTheme.batteryYellow)
                adapterUsageMetric(icon: "clock.fill", label: usage.durationLabel,
                                   value: usage.durationText, tint: AppTheme.accentPurple)
            }

            Text(usage.durationNote)
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(AppTheme.contrastOverlay(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(AppTheme.contrastOverlay(0.08), lineWidth: 1))
    }

    private func adapterUsageMetric(icon: String, label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
            Text(label)
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(AppTheme.textPrimary)
                .minimumScaleFactor(0.72)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 78, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 9).fill(tint.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(tint.opacity(0.13), lineWidth: 1))
    }

    @ViewBuilder
    private var adapterHistoryBlock: some View {
        if let usage = content.adapterUsage {
            trendCard(usage.trend)
            adapterEventsBlock(usage)
        }
    }

    private func adapterEventsBlock(_ usage: MetricAdapterUsage) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            drawerEyebrow(usage.eventsTitle)
            if usage.events.isEmpty {
                Text(usage.emptyEventsText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .center)
            } else {
                ForEach(usage.events) { event in
                    adapterEventRow(event)
                }
            }
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11).fill(AppTheme.contrastOverlay(0.02)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(AppTheme.contrastOverlay(0.07), lineWidth: 1))
    }

    private func adapterEventRow(_ event: MetricAdapterHistoryEvent) -> some View {
        let appearance: (icon: String, tint: Color) = switch event.kind {
        case .observedConnected: ("clock.badge.checkmark", AppTheme.textSecondary)
        case .connected: ("powerplug.fill", AppTheme.batteryGreen)
        case .disconnected: ("powerplug", AppTheme.textTertiary)
        case .changed: ("arrow.triangle.2.circlepath", AppTheme.batteryYellow)
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: appearance.icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(appearance.tint)
                .frame(width: 26, height: 26)
                .background(Circle().fill(appearance.tint.opacity(0.08)))

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(event.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                    Spacer(minLength: 8)
                    Text(MetricFieldFreshness.minuteText(event.timestamp))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppTheme.textTertiary)
                }
                Text(event.detail)
                    .font(.system(size: 9.5))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var trendBlock: some View {
        if let trend = content.trend {
            trendCard(trend)
        }
        ForEach(Array(content.additionalTrends.enumerated()), id: \.offset) { _, trend in
            trendCard(trend)
        }
    }

    private func trendCard(_ trend: MetricHelpTrend) -> some View {
        let visibleTrend = MetricHelpTrend(
            title: trend.title,
            latestText: trend.latestText,
            note: trend.note,
            unit: trend.unit,
            tint: trend.tint,
            points: selectedTrendRange.chartPoints(
                from: trend.points,
                presentation: trend.presentation,
                preservesSourceSegments: trend.preservesSourceSegments
            ),
            ceiling: trend.ceiling,
            valueFractionDigits: trend.valueFractionDigits,
            preservesSourceSegments: trend.preservesSourceSegments,
            baselineAtZero: trend.baselineAtZero,
            presentation: trend.presentation,
            currentValue: trend.currentValue,
            currentTimestamp: trend.currentTimestamp,
            waitingText: trend.waitingText
        )
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                drawerEyebrow(visibleTrend.title)
                Spacer()
                Text(visibleTrend.latestText)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(visibleTrend.tint)
            }

            Picker("", selection: $selectedTrendRange) {
                ForEach(MetricHelpTrendRange.allCases) { range in
                    Text(range.title).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel(dashboardText("p.trend_range"))

            if visibleTrend.presentation == .averaged {
                Text(selectedTrendRange.samplingSummary)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.textTertiary)
            }

            if visibleTrend.isPlottable {
                MetricTrendChart(trend: visibleTrend)
            } else {
                HStack(spacing: 9) {
                    Image(systemName: "chart.xyaxis.line")
                        .foregroundStyle(AppTheme.textTertiary)
                    Text(visibleTrend.waitingText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(AppTheme.textTertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .center)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(visibleTrend.note)
                if visibleTrend.latestText.hasSuffix(" E")
                    || visibleTrend.points.contains(where: { $0.quality != .measured }) {
                    Text(dashboardText("p.trend_estimated_marker_note"))
                }
                // Names the diamond without inventing a string: the mark is the
                // same number as the "current result" row above it.
                if visibleTrend.isPlottable, visibleTrend.currentValue != nil {
                    Text("◆ \(dashboardText("p.help_current"))")
                }
            }
            .font(.system(size: 9.5))
            .foregroundStyle(AppTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(2)
        }
        .padding(13)
        .background(RoundedRectangle(cornerRadius: 11).fill(AppTheme.contrastOverlay(0.02)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(AppTheme.contrastOverlay(0.07), lineWidth: 1))
    }

    /// Snaps the pointer's x position to a recorded sample. Snapping rather than
    /// interpolating keeps the readout honest: every figure it shows was
    /// measured, not drawn between two measurements.
    ///
    /// nil in, nil out — point labels remain visible, while the larger crosshair
    /// readout appears only when the pointer is actually inside the plot.
    static func nearestTrendPoint(_ points: [MetricHelpTrendPoint], to date: Date?) -> MetricHelpTrendPoint? {
        guard let date else { return nil }
        return points.min { lhs, rhs in
            abs(lhs.timestamp.timeIntervalSince(date)) < abs(rhs.timestamp.timeIntervalSince(date))
        }
    }

    /// A stepped state remains in force until the next event. Hovering at 10:45
    /// therefore reads the last event at or before 10:45, not whichever endpoint
    /// is mathematically nearer (which could already be the 11:00 unplug).
    static func stateTrendPoint(_ points: [MetricHelpTrendPoint], at date: Date?) -> MetricHelpTrendPoint? {
        guard let date, !points.isEmpty else { return nil }
        let sorted = points.sorted { $0.timestamp < $1.timestamp }
        guard let index = sorted.lastIndex(where: { $0.timestamp <= date }) else {
            return sorted.first
        }
        let candidate = sorted[index]
        if sorted.indices.contains(index + 1) {
            let next = sorted[index + 1]
            if next.segmentID != candidate.segmentID,
               date > candidate.timestamp,
               date < next.timestamp {
                return nil
            }
        }
        return candidate
    }

    /// Minute granularity, as asked: these are 10-second samples of values that
    /// mostly republish once a minute, so seconds would imply a precision the
    /// series does not have.
    static func trendHoverText(
        _ point: MetricHelpTrendPoint,
        unit: String = "W",
        fractionDigits: Int = 1
    ) -> String {
        "\(MetricFieldFreshness.minuteText(point.timestamp)) · \(trendDataLabelText(point, unit: unit, fractionDigits: fractionDigits))"
    }

    static func trendDataLabelText(
        _ point: MetricHelpTrendPoint,
        unit: String,
        fractionDigits: Int
    ) -> String {
        let digits = min(max(fractionDigits, 0), 3)
        let value = LNum("%.\(digits)f", point.value)
        let marker = point.quality == .measured ? "" : " E"
        return unit.isEmpty ? "\(value)\(marker)" : "\(value) \(unit)\(marker)"
    }

    /// A horizontally scrolling chart needs ticks selected from its real
    /// buckets. Automatic ticks are chosen for the full off-screen chart and can
    /// leave the current viewport with only one time label.
    ///
    /// Every plotted bucket gets its own label. The chart is scrollable and
    /// sized per point precisely so there is room for that: tracing a point down
    /// should land on the minute it was measured, not somewhere between two
    /// labelled minutes.
    ///
    /// `.stateChanges` series are event times, not a fixed grid, so ticks closer
    /// together than 55% of the typical gap are dropped — two charger events
    /// seconds apart would otherwise print two labels on top of each other.
    /// Evenly spaced bucket series keep every tick, because there every gap
    /// equals the median.
    static func trendXAxisTickDates(_ points: [MetricHelpTrendPoint]) -> [Date] {
        let dates = points.map(\.timestamp).sorted()
        guard dates.count > 1, let finalDate = dates.last else { return dates }

        let gaps = zip(dates, dates.dropFirst()).map { $1.timeIntervalSince($0) }.sorted()
        let minimumGap = gaps[gaps.count / 2] * 0.55

        var kept: [Date] = [dates[0]]
        for date in dates.dropFirst() {
            guard let previous = kept.last else { continue }
            if date.timeIntervalSince(previous) >= minimumGap { kept.append(date) }
        }
        // The end of the window is the reading a viewer looks for first, so it
        // takes over the tick it would have crowded rather than being dropped.
        if kept.last != finalDate {
            if kept.count > 1 {
                kept[kept.count - 1] = finalDate
            } else {
                kept.append(finalDate)
            }
        }
        return kept
    }

    private func comparisonResultCard(_ item: MetricHelpResult, primary: Bool) -> some View {
        let tint = item.style.tint
        return VStack(alignment: .leading, spacing: primary ? 7 : 5) {
            Text(item.title)
                .font(.system(size: primary ? 10.5 : 9.5, weight: .semibold))
                .foregroundStyle(primary ? tint : AppTheme.textSecondary)
                .lineLimit(1)
            Text(item.value)
                .font(.system(size: primary ? 27 : 18, weight: .medium, design: .monospaced))
                .foregroundStyle(tint)
                .minimumScaleFactor(0.72)
                .lineLimit(1)
            Text(item.note)
                .font(.system(size: primary ? 10 : 9))
                .foregroundStyle(AppTheme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
        }
        .padding(primary ? 14 : 11)
        .frame(maxWidth: .infinity, minHeight: primary ? 94 : 106, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 11).fill(tint.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(tint.opacity(0.16), lineWidth: 1))
    }

    @ViewBuilder
    private var rawFieldsBlock: some View {
        if !content.rawFields.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                drawerEyebrow(dashboardText("p.help_raw"))
                // One ticking clock for the whole list so the "N s ago" part
                // keeps counting between the ten-second polls. It only drives
                // the freshness lines, and stops when the drawer closes.
                TimelineView(.periodic(from: Date(), by: 1)) { timeline in
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(content.rawFields) { field in
                            rawFieldRow(field, now: timeline.date)
                        }
                    }
                }
            }
        }
    }

    private func rawFieldRow(_ field: MetricRawField, now: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(SystemFieldPresentation.explanatoryText(
                    field.localizedExplanation,
                    rawFieldNames: content.rawFields.map(\.name),
                    showRaw: showSystemFieldNames
                ))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if showSystemFieldNames {
                    Text(field.name)
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(AppTheme.textTertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                        .allowsTightening(true)
                        .textSelection(.enabled)
                }
                if let freshness = MetricFieldFreshness.text(for: field, cardReadAt: content.readAt, now: now) {
                    Text(freshness)
                        .font(.system(size: 9))
                        .foregroundStyle(AppTheme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text([field.value, field.unit].filter { !$0.isEmpty }.joined(separator: " "))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(AppTheme.chargingCyan)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
                .minimumScaleFactor(0.72)
                .textSelection(.enabled)
                .frame(maxWidth: 145, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.contrastOverlay(0.025)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(AppTheme.contrastOverlay(0.065), lineWidth: 1))
    }

    private var formulaBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            drawerEyebrow(dashboardText("p.help_formula"))
            formulaText(
                SystemFieldPresentation.formula(content.formula, showRaw: showSystemFieldNames),
                tint: AppTheme.accentPurple
            )
            drawerEyebrow(dashboardText("p.help_substitution"))
                .padding(.top, 3)
            formulaText(
                SystemFieldPresentation.substitution(content.substitution, showRaw: showSystemFieldNames),
                tint: AppTheme.chargingCyan
            )
        }
    }

    private var sourceBlock: some View {
        VStack(alignment: .leading, spacing: 9) {
            drawerEyebrow(dashboardText("p.help_source"))
            Text(SystemFieldPresentation.source(
                content.source,
                rawFieldNames: content.rawFields.map(\.name),
                showRaw: showSystemFieldNames
            ))
                .font(.system(size: 11.5))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(3)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 9).fill(AppTheme.batteryYellow.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(AppTheme.batteryYellow.opacity(0.14), lineWidth: 1))
        }
    }

    private func drawerEyebrow(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .tracking(1)
            .foregroundStyle(AppTheme.textTertiary)
    }

    private func formulaText(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(AppTheme.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .lineSpacing(4)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.055)))
            .overlay(alignment: .leading) { Rectangle().fill(tint).frame(width: 2) }
    }
}

/// Resolve dashboard copy exclusively from generated language packs. The built-in
/// English pack is the runtime fallback when the selected language lacks a key.
func dashboardText(
    _ key: String,
    replacements: [String: String] = [:]
) -> String {
    dashboardNativeText(L(key), replacements: replacements)
}

/// Prototype copy occasionally contains small HTML fragments and named
/// placeholders. Native SwiftUI text must never expose those implementation
/// details, so normalize them at the localization boundary.
private func dashboardNativeText(_ source: String, replacements: [String: String]) -> String {
    var result = source
    // A dashboard redraw makes hundreds of these calls, and almost none of the
    // shipped copy contains markup — the seven scans below (six of them
    // case-insensitive, so ICU case folding) were pure waste on every one of
    // them. One cheap probe for the only two characters that can start a
    // fragment cuts the string cost of a full page redraw roughly in half.
    if source.contains("<") || source.contains("&") {
        result = result
            .replacingOccurrences(of: "<br>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br/>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<br />", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<strong>", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "</strong>", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "&nbsp;", with: " ", options: .caseInsensitive)
            .replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
    }

    guard !replacements.isEmpty else { return result }
    for (name, value) in replacements {
        result = result.replacingOccurrences(of: "{\(name)}", with: value)
    }
    return result
}
