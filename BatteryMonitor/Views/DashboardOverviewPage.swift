import SwiftUI

private struct DashboardMetricFramePreferenceKey: PreferenceKey {
    static var defaultValue: [DashboardOverviewMetric: CGRect] = [:]

    static func reduce(
        value: inout [DashboardOverviewMetric: CGRect],
        nextValue: () -> [DashboardOverviewMetric: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

extension DashboardOverviewMetricGroup {
    var titleKey: String {
        switch self {
        case .batteryBasic: return "shell.metric_group_battery_basic"
        case .batteryDischarge: return "shell.metric_group_battery_discharge"
        case .batteryCharging: return "shell.metric_group_battery_charging"
        case .charger: return "shell.metric_group_charger"
        case .computer: return "shell.metric_group_computer"
        }
    }

    var symbol: String {
        switch self {
        case .batteryBasic: return BatteryMetricIcon.stateOfCharge.symbol
        case .batteryDischarge: return "arrow.down.right.circle.fill"
        case .batteryCharging: return BatteryMetricIcon.charging.symbol
        case .charger: return BatteryMetricIcon.adapter.symbol
        case .computer: return "desktopcomputer"
        }
    }

    var tint: Color {
        switch self {
        case .batteryBasic: return AppTheme.batteryGreen
        case .batteryDischarge: return AppTheme.chargingCyan
        case .batteryCharging: return AppTheme.batteryGreen
        case .charger: return AppTheme.batteryYellow
        case .computer: return AppTheme.chargingCyan
        }
    }
}

struct DashboardOverviewPage: View {
    private static let metricDragCoordinateSpace = "DashboardOverviewMetricRail"

    @EnvironmentObject private var batteryService: BatteryService
    @Environment(DashboardOverviewSettings.self) private var overviewSettings
    @Environment(\.showSystemFieldNames) private var showSystemFieldNames
    @Binding var selectedHelp: MetricHelpContent?
    @Binding var lastAutoPlayedChargingEpoch: UInt64?
    @State private var draggedMetric: DashboardOverviewMetric?
    @State private var draggedMetricGroup: DashboardOverviewMetricGroup?
    @State private var dragPreviewOrders: [DashboardOverviewMetricGroup: [DashboardOverviewMetric]] = [:]
    @State private var metricFrames: [DashboardOverviewMetric: CGRect] = [:]
    @State private var dragLocation: CGPoint?
    @State private var dragGrabOffset = CGSize.zero
    @State private var dragComparisonCenterXs: [Double] = []

    private var data: BatteryData { batteryService.batteryData }
    private var snapshot: DashboardMetricSnapshot {
        DashboardMetricSnapshot(
            data: data,
            realtimeData: batteryService.realtimeData,
            archivedRealtimeData: batteryService.archivedRealtimeData
        )
    }
    private var presentation: MenuBarPresentation {
        .init(data: data, chargeSpeed: batteryService.chargeSpeed)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                DashboardPageHeader(
                    title: L("app.title"),
                    subtitle: L("app.subtitle"),
                    trailing: HStack(spacing: 10) {
                        LanguageSelectionMenu()
                        AppearanceModePicker()
                    }
                )

                overviewHero
                metricRail
                statusBanner
            }
            .frame(maxWidth: 980)
            .padding(.horizontal, 34)
            .padding(.top, 28)
            .padding(.bottom, 34)
            .frame(maxWidth: .infinity)
        }
        .background(overviewBackground)
    }

    private var overviewBackground: some View {
        ZStack {
            AppTheme.background
            LinearGradient(colors: [AppTheme.chargingBlue.opacity(0.08), .clear, AppTheme.batteryGreen.opacity(0.035)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var overviewHero: some View {
        // One snapshot for the whole card: it is a computed property that refilters
        // the realtime buffer on every read, and this card needs six values from it.
        let s = snapshot
        // Stacked rather than side by side: charge and the three runtime
        // estimates answer "how much is left", the diagram answers "where is it
        // going". Putting the second beside the first forced the card wide enough
        // that both halves ran cramped.
        return VStack(alignment: .leading, spacing: 18) {
            if let assessment = data.powerAssessment,
               shouldShowChargingMomentum(assessment) {
                ChargingMomentumHero(
                    assessment: assessment,
                    realPercent: data.percent,
                    modelIdentifier: s.modelIdentifier,
                    systemLoadWatts: assessment.systemLoad.acceptedValue
                        ?? assessment.systemLoad.observedValue,
                    isLive: batteryService.isLiveRefreshEnabled,
                    lastAutoPlayedEpoch: $lastAutoPlayedChargingEpoch
                )
            } else {
                HStack(alignment: .top, spacing: 22) {
                    Text(presentation.percentText)
                        .font(.system(size: 68, weight: .light, design: .rounded))
                        .foregroundStyle(AppTheme.textPrimary)
                        .monospacedDigit()
                        .fixedSize()

                    VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 7) {
                        Text(dashboardText("shell.runtime_comparison"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                        MetricHelpButton(content: DashboardHelp.runtime(s),
                                         selection: $selectedHelp)
                    }

                    if s.designEnergyWh == nil {
                        // Both derived calibres depend on design energy, so an
                        // unrecognised model blanks them together. One honest line
                        // beats two cards showing "—".
                        VStack(spacing: 9) {
                            primaryRuntimeCard(
                                minutes: s.systemRuntimeMinutes,
                                basis: systemRuntimeBasis(s)
                            )
                            derivedUnavailableCard
                        }
                    } else {
                        // Ranked, not three abreast: the system figure is the one
                        // to trust, the other two are cross-checks. Three equal
                        // cards left no way to tell that from the layout. The two
                        // derived rows drop the card shell entirely — a tinted card
                        // beside two plain rows reads as a hierarchy, three cards
                        // with different tints only read as three categories.
                        HStack(alignment: .top, spacing: 14) {
                            primaryRuntimeCard(
                                minutes: s.systemRuntimeMinutes,
                                basis: systemRuntimeBasis(s)
                            )
                            VStack(alignment: .leading, spacing: 0) {
                                secondaryRuntimeRow(
                                    title: dashboardText("p.runtime_stable_label"),
                                    minutes: s.stableRuntimeMinutes,
                                    basis: stableRuntimeBasis(s),
                                    color: AppTheme.accentPurple
                                )
                                Divider().overlay(AppTheme.cardBorder)
                                secondaryRuntimeRow(
                                    title: dashboardText("p.runtime_current_label"),
                                    minutes: s.currentLoadRuntimeMinutes,
                                    basis: currentRuntimeBasis(s),
                                    color: AppTheme.batteryYellow
                                )
                            }
                            .frame(maxWidth: .infinity,
                                   minHeight: Self.runtimeCardHeight,
                                   maxHeight: Self.runtimeCardHeight)
                        }
                    }
                    }
                }
            }

            Divider().overlay(AppTheme.cardBorder)

            batteryStatusPanel(s)
        }
        .padding(28)
        .background(RoundedRectangle(cornerRadius: 16).fill(AppTheme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(AppTheme.cardBorder))
        .shadow(color: Color.black.opacity(0.10), radius: 22, y: 8)
    }

    private func shouldShowChargingMomentum(_ assessment: PowerAssessment) -> Bool {
        guard assessment.connection.target == .connected else { return false }
        switch assessment.measurementProgress.stage {
        case .syncing, .currentChanging, .stabilizing, .directionConfirmed, .conflict:
            return true
        case .stable:
            return assessment.batteryFlow.state == .charging
        case .unavailable:
            return false
        }
    }

    /// Shared so the plain right-hand column ends up exactly as tall as the card
    /// beside it. Fixed rather than intrinsic: with `Spacer` doing the vertical
    /// work, one estimate growing dragged the others with it.
    private static let runtimeCardHeight: CGFloat = 92

    /// The calibre to trust, and the only one that keeps a card shell.
    private func primaryRuntimeCard(minutes: Int?, basis: String) -> some View {
        let color = AppTheme.chargingCyan
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: "clock")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
                Text(dashboardText("p.runtime_system_label"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Text(basis)
                .font(.system(size: 9))
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                // Reserve both lines whether or not the basis needs them, so the
                // figure does not shift as the wording changes between states.
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading)
            Text(runtimeValueText(minutes))
                .font(.system(size: 30, weight: .medium, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity,
               minHeight: Self.runtimeCardHeight,
               maxHeight: Self.runtimeCardHeight,
               alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 11).fill(color.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(color.opacity(0.20)))
        .accessibilityElement(children: .combine)
    }

    /// A cross-check, deliberately quieter: no shell, smaller figure, and the
    /// title sharing a line with the figure so two of these fit the primary
    /// card's height without giving the basis line less than two lines.
    private func secondaryRuntimeRow(
        title: String,
        minutes: Int?,
        basis: String,
        color: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                Text(runtimeValueText(minutes))
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundStyle(color)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            Text(basis)
                .font(.system(size: 8.5))
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }

    private var derivedUnavailableCard: some View {
        Text(dashboardText("shell.derived_runtime_unavailable"))
            .font(.system(size: 10))
            .foregroundStyle(AppTheme.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11).fill(AppTheme.contrastOverlay(0.025)))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(AppTheme.cardBorder))
    }

    /// Concise basis lines. Each says where the number comes from in one breath;
    /// the question mark next to the section title carries the long version.
    private func systemRuntimeBasis(_ s: DashboardMetricSnapshot) -> String {
        guard s.systemRuntimeMinutes != nil else {
            if !data.isOnAC {
                return dashboardText(
                    "shell.apple_runtime_waiting"
                )
            }
            return dashboardText(
                "shell.apple_runtime_unavailable"
            )
        }
        return dashboardText("shell.system_runtime_basis")
    }

    /// A missing duration is a product state, not a formatting glyph. Spell it
    /// out so users do not have to guess whether an em dash means unavailable,
    /// still loading, or a rendering problem.
    private func runtimeValueText(_ minutes: Int?) -> String {
        guard let minutes, minutes > 0 else {
            return dashboardText("p.runtime_unavailable")
        }
        return MenuBarPresentation.durationText(minutes)
    }

    private func stableRuntimeBasis(_ s: DashboardMetricSnapshot) -> String {
        guard s.stableRuntimeMinutes != nil else {
            return dashboardText("shell.stable_runtime_collecting",
                                 replacements: ["samples": "\(s.recentStablePowerSamples.count)"])
        }
        // Quote the span the samples actually cover. The window is capped at ten
        // minutes but the floor is five samples, so this line used to claim "last
        // 10 minutes" over as little as 40 seconds of data. Truncating rather than
        // rounding, because rounding up is the same overstatement in miniature.
        let span = s.stablePowerSpanSeconds ?? 0
        if span < 60 {
            return dashboardText("shell.stable_runtime_basis_seconds",
                                 replacements: ["seconds": "\(span)"])
        }
        return dashboardText("shell.stable_runtime_basis",
                             replacements: ["minutes": "\(span / 60)"])
    }

    private func currentRuntimeBasis(_ s: DashboardMetricSnapshot) -> String {
        guard s.currentLoadRuntimeMinutes != nil else {
            return dashboardText("shell.instant_runtime_waiting")
        }
        // Not "right now": this is one unsmoothed reading, and the gauge only
        // publishes about once a minute, so it can already be that old.
        return dashboardText("shell.current_runtime_basis",
                             replacements: ["power": LNum("%.1f", s.currentPowerWatts)])
    }


    private var batterySymbol: String {
        switch data.percent {
        case 76...: return "battery.100percent"
        case 51...: return "battery.75percent"
        case 26...: return "battery.50percent"
        default: return "battery.25percent"
        }
    }

    /// State plus the two numbers that are not already in the metric rail one row
    /// below: signed battery current, and time to full while charging.
    private func batteryStatusPanel(_ s: DashboardMetricSnapshot) -> some View {
        let state = BatteryPowerState.resolve(s)
        let assessment = data.powerAssessment
        // Diagram left, readings right. Stacking these vertically left the 290pt
        // drawing marooned in the middle of a very wide card with a full-width
        // capsule under it. Pairing them keeps the row compact and reads as one
        // thing: the picture and the numbers behind it.
        return HStack(alignment: .center, spacing: 26) {
            Spacer(minLength: 0)

            PowerFlowDiagram(
                flow: PowerFlow.resolve(s),
                batteryPercent: data.percent,
                batterySymbol: batterySymbol,
                chargeSpeed: batteryService.chargeSpeed,
                isLive: batteryService.isLiveRefreshEnabled
            )
            .fixedSize()

            TimelineView(.periodic(from: Date(), by: 1)) { timeline in
                VStack(alignment: .leading, spacing: 8) {
                    Text(assessmentTitle(assessment, fallback: state,
                                         ratedWatts: data.chargerWattage))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(measurementTint(assessment, fallback: state))
                        .fixedSize(horizontal: false, vertical: true)

                    if let assessment {
                        Text(assessmentCaption(assessment, now: timeline.date))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppTheme.textSecondary)
                            .monospacedDigit()
                            .lineLimit(2)
                    }

                    HStack(spacing: 8) {
                        observedElectricalValue(
                            label: dashboardText("shell.battery_voltage"),
                            value: s.voltageVolts > 0 ? LNum("%.2f V", s.voltageVolts) : "—",
                            tint: measurementTint(assessment, fallback: state)
                        )
                        observedElectricalValue(
                            label: dashboardText("shell.battery_current"),
                            value: observedBatteryCurrentText(s),
                            tint: measurementTint(assessment, fallback: state)
                        )
                    }

                    if let assessment {
                        Text(observationCaption(assessment, now: timeline.date))
                            .font(.system(size: 9))
                            .foregroundStyle(assessment.measurementProgress.isGaugeFresh
                                             ? AppTheme.textSecondary : AppTheme.textTertiary)
                            .monospacedDigit()
                            .lineLimit(2)

                        if assessment.connection.target == .connected,
                           assessment.measurementProgress.stage != .stable {
                            if let progress = assessment.measurementProgress.displayProgress(at: timeline.date) {
                                ProgressView(value: progress)
                                    .progressViewStyle(.linear)
                                    .tint(AppTheme.batteryYellow)
                            } else {
                                ProgressView()
                                    .progressViewStyle(.linear)
                            }
                        }
                    }

                    if assessment?.measurementProgress.stage == .stable,
                       let watts = assessment?.chargingPower.acceptedValue {
                        statusDetailRow(
                            label: dashboardText("shell.net_average_power"),
                            value: LNum("%.1f W", watts), tint: AppTheme.batteryGreen
                        )
                    }
                    if state == .charging {
                        statusDetailRow(
                            label: dashboardText("shell.time_to_full"),
                            value: MenuBarPresentation.localizedDurationText(s.timeToFullMinutes),
                            tint: AppTheme.batteryGreen
                        )
                    }
                }
            }
            .frame(width: 250, alignment: .leading)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
    }

    private func statusDetailRow(label: String, value: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.textTertiary)
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.contrastOverlay(0.03)))
        .accessibilityElement(children: .combine)
    }

    private func observedElectricalValue(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(AppTheme.textTertiary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(AppTheme.contrastOverlay(0.03)))
    }

    /// Signed on purpose: the sign is the direction, and a negative current while
    /// plugged in is exactly the state the old single status line hid.
    private func observedBatteryCurrentText(_ s: DashboardMetricSnapshot) -> String {
        guard let milliamps = s.observedBatteryCurrentMilliamps else { return "—" }
        return LNum("%+.2f A", Double(milliamps) / 1000)
    }

    private func assessmentTitle(
        _ assessment: PowerAssessment?,
        fallback: BatteryPowerState,
        ratedWatts: Int
    ) -> String {
        guard let assessment else { return stateTitle(fallback) }
        if assessment.connection.phase == .conflict { return dashboardText("shell.state_connection_checking") }
        if assessment.supply.state == .unstable { return dashboardText("shell.state_supply_unstable") }
        switch assessment.measurementProgress.stage {
        case .syncing, .currentChanging:
            if assessment.connection.target == .connected, ratedWatts > 0 {
                return dashboardText("shell.state_connected_rating",
                                     replacements: ["watts": "\(ratedWatts)"])
            }
            return dashboardText("shell.state_flow_checking")
        case .stabilizing:
            if (assessment.batteryFlow.observedPowerWatts ?? 0)
                > PowerAssessmentResolver.flowDeadBandWatts {
                return dashboardText("shell.state_charging_observed")
            }
            return stateTitle(fallback)
        case .directionConfirmed: return dashboardText("shell.state_direction_confirmed")
        case .stable:
            return assessment.batteryFlow.state == .charging
                ? dashboardText("shell.state_stable_high") : stateTitle(fallback)
        case .conflict: return dashboardText("shell.state_data_conflict")
        case .unavailable: return stateTitle(fallback)
        }
    }

    private func assessmentCaption(_ assessment: PowerAssessment, now: Date) -> String {
        if !batteryService.isLiveRefreshEnabled {
            return dashboardText("shell.refresh_paused")
        }
        let progress = assessment.measurementProgress
        switch progress.stage {
        case .syncing:
            return dashboardText("shell.waiting_system_reading")
        case .currentChanging:
            return dashboardText("shell.current_changing_hint")
        case .stabilizing:
            let readyAt = assessment.batteryFlow.earliestReadyAt
            if let readyAt, readyAt > now {
                return dashboardText("shell.stabilizing_countdown",
                                     replacements: ["seconds": "\(Int(ceil(readyAt.timeIntervalSince(now))))"])
            }
            return dashboardText("shell.waiting_system_reading")
        case .directionConfirmed:
            return dashboardText("shell.direction_progress", replacements: [
                "elapsed": "\(Int(progress.displayElapsed(at: now).rounded()))",
                "target": "\(Int(progress.targetCapacitySpan))"
            ])
        case .stable: return dashboardText("shell.net_average_high")
        case .conflict: return dashboardText("shell.data_conflict_no_value")
        case .unavailable: return dashboardText("shell.data_unavailable")
        }
    }

    private func observationCaption(_ assessment: PowerAssessment, now: Date) -> String {
        guard let readAt = assessment.batteryFlow.observedAt else {
            return dashboardText("shell.waiting_system_reading")
        }
        let age = max(0, Int(now.timeIntervalSince(readAt).rounded()))
        if assessment.measurementProgress.isGaugeFresh {
            return dashboardText("shell.current_observation_age",
                                 replacements: ["seconds": "\(age)"])
        }
        let next = assessment.batteryFlow.earliestReadyAt.map {
            max(0, Int(ceil($0.timeIntervalSince(now))))
        }
        if let next, next > 0 {
            return dashboardText("shell.previous_observation_expected", replacements: [
                "seconds": "\(next)"
            ])
        }
        return dashboardText("shell.previous_observation_delayed")
    }

    private func measurementTint(
        _ assessment: PowerAssessment?,
        fallback: BatteryPowerState
    ) -> Color {
        guard let assessment else { return stateTint(fallback) }
        if !assessment.measurementProgress.isGaugeFresh { return AppTheme.textTertiary }
        switch assessment.measurementProgress.stage {
        case .syncing, .currentChanging, .directionConfirmed:
            return AppTheme.batteryYellow
        case .stabilizing:
            return (assessment.batteryFlow.observedPowerWatts ?? 0)
                > PowerAssessmentResolver.flowDeadBandWatts
                ? AppTheme.batteryYellow : stateTint(fallback)
        case .stable: return stateTint(fallback)
        case .conflict: return AppTheme.batteryRed
        case .unavailable: return AppTheme.textTertiary
        }
    }

    private func stateTitle(_ state: BatteryPowerState) -> String {
        switch state {
        case .charging: return dashboardText("shell.charging")
        case .full: return dashboardText("shell.state_full")
        case .pluggedIdle: return dashboardText("shell.state_plugged_idle")
        case .pluggedDischarging:
            return dashboardText("shell.state_plugged_discharging")
        case .discharging: return dashboardText("shell.on_battery")
        }
    }

    private func stateTint(_ state: BatteryPowerState) -> Color {
        switch state {
        case .charging, .full: return AppTheme.batteryGreen
        case .pluggedIdle: return AppTheme.batteryYellow
        case .pluggedDischarging: return AppTheme.chargingCyan
        case .discharging: return AppTheme.chargingCyan
        }
    }

    private var metricRail: some View {
        // Five columns keep the overview aligned while the battery owns three
        // semantic subgroups: basics, discharge, and charge.
        // Building the snapshot once here also keeps every value and help drawer
        // on the same poll.
        let s = snapshot
        let recent = Array(s.realtimeData.suffix(60))
        let recentDischargeRates = Array(batteryService.dischargeRateHistory.suffix(60))
        let stamp = s.rawFieldReadAt
        return VStack(spacing: 18) {
            ForEach(DashboardOverviewMetricGroup.allCases) { group in
                metricGroup(
                    group,
                    snapshot: s,
                    recent: recent,
                    recentDischargeRates: recentDischargeRates,
                    stamp: stamp
                )
                if group != DashboardOverviewMetricGroup.allCases.last {
                    Divider().overlay(AppTheme.divider)
                }
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 15).fill(AppTheme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(AppTheme.cardBorder))
        .coordinateSpace(name: Self.metricDragCoordinateSpace)
        .onPreferenceChange(DashboardMetricFramePreferenceKey.self) { metricFrames = $0 }
    }

    private func metricGroup(
        _ group: DashboardOverviewMetricGroup,
        snapshot s: DashboardMetricSnapshot,
        recent: [RealtimeDataPoint],
        recentDischargeRates: [BatteryDischargeRatePoint],
        stamp: MetricReadStamp
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MetricGlyph(systemName: group.symbol, tint: group.tint,
                            scale: .micro, style: .plain)
                Text(dashboardText(group.titleKey))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AppTheme.textSecondary)
            }
            .padding(.horizontal, 8)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5),
                spacing: 0
            ) {
                ForEach(displayedMetrics(in: group)) { metric in
                    let isBeingDragged = draggedMetric == metric
                    ZStack {
                        metricCard(metric, snapshot: s, recent: recent,
                                   recentDischargeRates: recentDischargeRates, stamp: stamp)
                            .contentShape(Rectangle())
                            .offset(metricDragOffset(for: metric))
                            .scaleEffect(isBeingDragged ? 1.02 : 1)
                            .shadow(
                                color: .black.opacity(isBeingDragged ? 0.24 : 0),
                                radius: 12,
                                y: 6
                            )
                            .transaction { transaction in
                                if isBeingDragged {
                                    transaction.animation = nil
                                }
                            }
                    }
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: DashboardMetricFramePreferenceKey.self,
                                value: [
                                    metric: proxy.frame(
                                        in: .named(Self.metricDragCoordinateSpace)
                                    ),
                                ]
                            )
                        }
                    }
                    .zIndex(isBeingDragged ? 1 : 0)
                    .simultaneousGesture(metricDragGesture(metric, in: group))
                }
            }
            .animation(metricReorderAnimation, value: displayedMetrics(in: group))
        }
    }

    private var metricReorderAnimation: Animation {
        .spring(response: 0.26, dampingFraction: 0.80, blendDuration: 0.08)
    }

    private func displayedMetrics(
        in group: DashboardOverviewMetricGroup
    ) -> [DashboardOverviewMetric] {
        guard draggedMetricGroup == group,
              let preview = dragPreviewOrders[group] else {
            return overviewSettings.metrics(in: group)
        }
        return preview
    }

    private func metricDragGesture(
        _ metric: DashboardOverviewMetric,
        in group: DashboardOverviewMetricGroup
    ) -> some Gesture {
        DragGesture(
            minimumDistance: 6,
            coordinateSpace: .named(Self.metricDragCoordinateSpace)
        )
        .onChanged { value in
            if draggedMetric == nil {
                let horizontalDistance = abs(value.translation.width)
                let verticalDistance = abs(value.translation.height)
                guard horizontalDistance > verticalDistance else { return }
                beginMetricDrag(metric, in: group, at: value.startLocation)
            }
            guard draggedMetric == metric,
                  draggedMetricGroup == group else { return }

            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                dragLocation = value.location
            }
            updateMetricOrderForDraggedCenter(in: group)
        }
        .onEnded { _ in
            guard draggedMetric == metric,
                  draggedMetricGroup == group else { return }
            finishMetricDrag(commitIn: group)
        }
    }

    private func beginMetricDrag(
        _ metric: DashboardOverviewMetric,
        in group: DashboardOverviewMetricGroup,
        at startLocation: CGPoint
    ) {
        guard let frame = metricFrames[metric] else { return }
        let current = overviewSettings.metrics(in: group)
        let comparisonCenters = current
            .filter { $0 != metric }
            .compactMap { metricFrames[$0]?.midX }
            .sorted()
        guard comparisonCenters.count == max(current.count - 1, 0) else { return }

        draggedMetric = metric
        draggedMetricGroup = group
        dragPreviewOrders[group] = current
        dragLocation = startLocation
        dragGrabOffset = CGSize(
            width: startLocation.x - frame.midX,
            height: startLocation.y - frame.midY
        )
        dragComparisonCenterXs = comparisonCenters.map(Double.init)
    }

    private func updateMetricOrderForDraggedCenter(
        in group: DashboardOverviewMetricGroup
    ) {
        guard let draggedMetric,
              let dragLocation,
              let current = dragPreviewOrders[group] else { return }
        let draggedCenterX = Double(dragLocation.x - dragGrabOffset.width)
        let destinationIndex = DashboardOverviewSettings.destinationIndex(
            forDraggedCenterX: draggedCenterX,
            comparedWith: dragComparisonCenterXs
        )
        guard current.firstIndex(of: draggedMetric) != destinationIndex,
              let reordered = DashboardOverviewSettings.orderByMoving(
                draggedMetric,
                to: destinationIndex,
                in: current,
                allowed: group.defaultMetrics
              ) else { return }

        withAnimation(metricReorderAnimation) {
            dragPreviewOrders[group] = reordered
        }
    }

    private func metricDragOffset(for metric: DashboardOverviewMetric) -> CGSize {
        guard draggedMetric == metric,
              let dragLocation,
              let frame = metricFrames[metric] else { return .zero }
        return CGSize(
            width: dragLocation.x - dragGrabOffset.width - frame.midX,
            height: dragLocation.y - dragGrabOffset.height - frame.midY
        )
    }

    private func finishMetricDrag(commitIn group: DashboardOverviewMetricGroup) {
        let finalOrder = dragPreviewOrders[group]
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if let finalOrder {
                _ = overviewSettings.commit(finalOrder, in: group)
            }
            dragPreviewOrders.removeAll(keepingCapacity: true)
            draggedMetric = nil
            draggedMetricGroup = nil
            dragLocation = nil
            dragGrabOffset = .zero
            dragComparisonCenterXs = []
        }
    }

    @ViewBuilder
    private func metricCard(
        _ metric: DashboardOverviewMetric,
        snapshot s: DashboardMetricSnapshot,
        recent: [RealtimeDataPoint],
        recentDischargeRates: [BatteryDischargeRatePoint],
        stamp: MetricReadStamp
    ) -> some View {
        switch metric {
        case .currentPower:
            overviewMetric(.power, dashboardText("shell.computer_host_power"),
                           s.qualifiedCurrentPowerWatts.map {
                               DashboardMetricSnapshot.qualifiedPowerText(
                                   watts: $0, quality: s.currentPowerQuality
                               )
                           } ?? "—",
                           AppTheme.chargingBlue,
                           data.powerAssessment?.systemLoad.phase == .conflict
                            ? dashboardText("shell.data_conflict_no_value")
                            : dashboardText("shell.power_hint"),
                           field: "BatteryData.SystemPower", cadence: .gauge, stamp: stamp,
                           series: recent.compactMap(\.systemLoad),
                           help: { DashboardHelp.power(s) })
        case .adapterPower:
            overviewMetric(.adapter, dashboardText("shell.adapter"),
                           data.isOnAC && data.chargerWattage > 0 ? "\(data.chargerWattage) W" : "—",
                           AppTheme.textSecondary,
                           data.isOnAC ? dashboardText("shell.adapter_connected") : dashboardText("shell.not_connected"),
                           // A rating negotiated once at plug-in, not a measurement.
                           field: "AdapterDetails.Watts", cadence: .onPlug, stamp: stamp,
                           help: { DashboardHelp.adapterPower(s) })
        case .adapterOutputPower:
            overviewMetric(.adapterOutput, dashboardText("shell.adapter_output_power"),
                           adapterInputText(s),
                           AppTheme.chargingCyan,
                           data.isOnAC ? dashboardText("shell.whole_mac_input") : dashboardText("shell.not_connected"),
                           // Derived, and labelled as such: SystemPowerIn was
                           // measured reading 0 mW while plugged in and charging.
                           field: "SystemPower + Voltage × Amperage", cadence: .gauge, stamp: stamp,
                           series: recent.compactMap(\.adapterOutputPower),
                           help: { DashboardHelp.adapterOutputPower(s) })
        case .chargingPower:
            overviewMetric(.charging, dashboardText("shell.charge_power"),
                           chargingPowerText(s), AppTheme.batteryGreen,
                           chargingPowerHint(s),
                           field: "Voltage × Amperage", cadence: .gauge, stamp: stamp,
                           series: recent.compactMap(\.chargingPower),
                           help: { DashboardHelp.chargingPower(s) })
        case .dischargePower:
            overviewMetric(.power, dashboardText("shell.discharge_power"),
                           s.batteryDischargingPowerWatts.map {
                               DashboardMetricSnapshot.qualifiedPowerText(
                                   watts: $0, quality: s.batteryDischargingPowerQuality
                               )
                           } ?? "—",
                           AppTheme.chargingCyan,
                           dischargeMetricHint(s, fallbackKey: "p.help_summary_discharging_power"),
                           field: "Voltage × max(−Amperage, 0)", cadence: .gauge, stamp: stamp,
                           series: recent.map { DashboardHelp.dischargeWatts($0) },
                           help: { DashboardHelp.dischargingPower(s) })
        case .chargingCurrent:
            overviewMetric(.current, dashboardText("shell.charging_current"),
                           milliampsText(s.batteryChargingCurrentMilliamps),
                           AppTheme.batteryGreen,
                           dashboardText("p.help_summary_charging_current"),
                           field: "max(InstantAmperage / Amperage, 0)",
                           cadence: .gauge, stamp: stamp,
                           series: recent.map { max(0, $0.amperage) },
                           sparklineMinimumRange: 50,
                           help: { DashboardHelp.chargingCurrent(s) })
        case .timeToFull:
            overviewMetric(.runtime, dashboardText("shell.time_to_full"),
                           MenuBarPresentation.localizedDurationText(s.timeToFullMinutes),
                           AppTheme.batteryGreen,
                           dashboardText("p.time_to_full_hint"),
                           field: "AvgTimeToFull", cadence: .gauge, stamp: stamp,
                           series: recent.compactMap { point in
                               guard point.isOnAC else { return nil }
                               return point.rawCurrentCapacity.map(Double.init)
                           },
                           sparklineMinimumRange: 10,
                           help: { DashboardHelp.timeToFull(s) })
        case .dischargeCurrent:
            overviewMetric(.current, dashboardText("shell.discharge_current"),
                           s.batteryDischargingCurrentMilliamps.map {
                               DashboardMetricSnapshot.qualifiedCurrentText(
                                   milliamps: $0, isFitted: s.isBatteryDischargeFitted
                               )
                           } ?? "—",
                           AppTheme.chargingCyan,
                           dischargeMetricHint(s, fallbackKey: "p.help_summary_discharging_current"),
                           field: "max(−InstantAmperage / Amperage, 0)",
                           cadence: .gauge, stamp: stamp,
                           series: recent.map { max(0, -$0.amperage) },
                           sparklineMinimumRange: 50,
                           help: { DashboardHelp.dischargingCurrent(s) })
        case .batteryLevel:
            overviewMetric(.stateOfCharge, dashboardText("shell.battery_level"),
                           presentation.percentText, AppTheme.batteryGreen,
                           dashboardText("p.battery_level_hint"),
                           field: "CurrentCapacity", cadence: .gauge, stamp: stamp,
                           series: recent.map { Double($0.percent) },
                           help: { DashboardHelp.stateOfCharge(s) })
        case .dischargeRate:
                           overviewMetric(.usedCapacity, dashboardText("shell.discharge_rate"),
                           dischargeRateText, AppTheme.chargingCyan,
                           s.hasObservedChargingFlow
                            ? dashboardText("p.charging_no_discharge_data")
                            : DashboardHelp.dischargeStateText(batteryService.dischargeRateState),
                           field: "ΔAppleRawCurrentCapacity ÷ AppleRawMaxCapacity",
                           cadence: .gauge, stamp: stamp,
                           series: recentDischargeRates.map(\.percentPerMinute),
                           sparklineMinimumRange: 0.01,
                           help: {
                               DashboardHelp.dischargeRate(
                                   s,
                                   state: batteryService.dischargeRateState,
                                   history: batteryService.dischargeRateHistory
                               )
                           })
        case .temperature:
            overviewMetric(.temperature, MenuBarMetric.temperature.title,
                           LNum("%.1f ℃", data.temperatureCelsius), AppTheme.textSecondary,
                           dashboardText("shell.temp_range"),
                           field: "Temperature", cadence: .gauge, stamp: stamp,
                           series: recent.map(\.temperature),
                           help: { DashboardHelp.temperature(s) })
        case .cycles:
            overviewMetric(.cycles, MenuBarMetric.cycles.title, "\(data.cycleCount)", AppTheme.accentPurple,
                           dashboardText("shell.cycle_reference"),
                           // Re-read on the gauge's beat like everything else; it
                           // just rarely moves. Saying "constant" here would be a lie.
                           field: "CycleCount", cadence: .gauge, stamp: stamp,
                           help: { DashboardHelp.cycleCount(s) })
        case .health:
            overviewMetric(.health, MenuBarMetric.health.title,
                           LNum("%.1f%%", s.healthPercent), AppTheme.batteryGreen,
                           healthLabel,
                           field: "AppleRawMaxCapacity ÷ DesignCapacity",
                           cadence: .gauge, stamp: stamp,
                           help: { DashboardHelp.health(s) })
        case .batteryVoltage:
            overviewMetric(.voltage, dashboardText("shell.battery_pack_voltage"),
                           voltageText(s.batteryVoltageMillivolts), AppTheme.accentPurple,
                           dashboardText("p.battery_voltage_hint"),
                           field: "Voltage", cadence: .gauge, stamp: stamp,
                           series: recent.compactMap { $0.voltage > 0 ? $0.voltage : nil },
                           sparklineMinimumRange: 0.02,
                           help: { DashboardHelp.batteryVoltage(s) })
        case .inputVoltage:
            overviewMetric(.adapterOutput, dashboardText("shell.input_voltage"),
                           voltageText(s.inputVoltageMillivolts), AppTheme.chargingCyan,
                           inputElectricalHint(
                               value: s.inputVoltageMillivolts,
                               detailKey: "p.raw_voltage_in_explain"
                           ),
                           field: s.inputVoltageFieldName, cadence: .gauge, stamp: stamp,
                           series: currentInputSeries(recent, epochID: data.powerAssessment?.epochID)
                            .compactMap(\.systemVoltageIn),
                           sparklineMinimumRange: 0.02,
                           help: { DashboardHelp.inputVoltage(s) })
        case .inputCurrent:
            overviewMetric(.current, dashboardText("shell.input_current"),
                           milliampsText(s.inputCurrentMilliamps), AppTheme.chargingCyan,
                           inputElectricalHint(
                               value: s.inputCurrentMilliamps,
                               detailKey: "p.raw_current_in_explain"
                           ),
                           field: s.inputCurrentFieldName, cadence: .gauge, stamp: stamp,
                           series: currentInputSeries(recent, epochID: data.powerAssessment?.epochID)
                            .compactMap { $0.systemCurrentIn.map { $0 * 1000 } },
                           sparklineMinimumRange: 50,
                           help: { DashboardHelp.inputCurrent(s) })
        case .averagePower1m, .averagePower5m, .averagePower10m, .averagePower30m:
            // All four windows are the same card with a different span, so they
            // share one builder instead of four near-identical copies.
            averagePowerMetric(metric, snapshot: s, stamp: stamp)
        }
    }

    @ViewBuilder
    private func averagePowerMetric(
        _ metric: DashboardOverviewMetric,
        snapshot s: DashboardMetricSnapshot,
        stamp: MetricReadStamp
    ) -> some View {
        let window = metric.averageWindow ?? .oneMinute
        let state = batteryService.systemLoadAverages.state(window)
        let history = batteryService.systemLoadAverages.history(window)
        overviewMetric(.averagePower, dashboardText(window.titleKey),
                       DashboardMetricSnapshot.averagePowerText(state),
                       AppTheme.chargingCyan,
                       DashboardMetricSnapshot.averagePowerHint(state),
                       field: "ΔAccumulatedSystemLoad ÷ ΔSystemLoadAccumulatorCount",
                       cadence: .gauge, stamp: stamp,
                       series: history.suffix(60).map(\.watts),
                       help: {
                           DashboardHelp.averagePower(
                               s, window: window, state: state, history: history
                           )
                       })
    }

    private func voltageText(_ millivolts: Int?) -> String {
        millivolts.map { LNum("%.2f V", Double($0) / 1000) } ?? "—"
    }

    private func signedMilliampsText(_ milliamps: Int?) -> String {
        milliamps.map { LNum("%+d mA", $0) } ?? "—"
    }

    private func milliampsText(_ milliamps: Int?) -> String {
        milliamps.map { LNum("%d mA", $0) } ?? "—"
    }

    private func inputElectricalHint(value: Int?, detailKey: String) -> String {
        guard data.isOnAC else { return dashboardText("shell.not_connected") }
        guard value != nil else { return dashboardText("shell.data_unavailable") }
        return dashboardText(detailKey)
    }

    /// Input telemetry must never draw a line across unplug/replug boundaries.
    /// Legacy fixture points without an epoch stay together only when the live
    /// snapshot also has no epoch.
    private func currentInputSeries(
        _ points: [RealtimeDataPoint],
        epochID: UInt64?
    ) -> [RealtimeDataPoint] {
        points.filter { $0.isOnAC && $0.powerEpochID == epochID }
    }

    private func adapterInputText(_ s: DashboardMetricSnapshot) -> String {
        if let watts = s.adapterOutputPowerWatts {
            return DashboardMetricSnapshot.qualifiedPowerText(
                watts: watts, quality: s.adapterInputQuality
            )
        }
        return "—"
    }

    private func chargingPowerHint(_ s: DashboardMetricSnapshot) -> String {
        guard let assessment = data.powerAssessment else {
            return s.isEffectivelyCharging ? dashboardText("shell.charging") : dashboardText("shell.not_charging")
        }
        switch assessment.measurementProgress.stage {
        case .syncing: return dashboardText("shell.waiting_system_reading")
        case .currentChanging: return dashboardText("shell.current_changing_hint")
        case .stabilizing: return dashboardText("shell.stabilizing_hint")
        case .directionConfirmed: return dashboardText("shell.direction_confirmed_hint")
        case .stable: return dashboardText("shell.net_average_high")
        case .conflict: return dashboardText("shell.data_conflict_no_value")
        case .unavailable: return dashboardText("shell.data_unavailable")
        }
    }

    private func dischargeMetricHint(
        _ s: DashboardMetricSnapshot,
        fallbackKey: String
    ) -> String {
        dashboardText(s.hasObservedChargingFlow
            ? "p.charging_no_discharge_data" : fallbackKey)
    }

    private func chargingPowerText(_ s: DashboardMetricSnapshot) -> String {
        s.chargingPowerText
    }

    private var dischargeRateText: String {
        guard let point = batteryService.dischargeRateState.measuredPoint else { return "—" }
        return LNum("%.2f %%/min", point.percentPerMinute)
    }

    private func overviewMetric(
        _ icon: BatteryMetricIcon,
        _ title: String,
        _ value: String,
        _ color: Color,
        _ hint: String,
        /// The lowest-level key this number comes from. Shown verbatim so the
        /// card can be checked against `ioreg` without opening the drawer.
        field: String,
        cadence: MetricCardCadence,
        stamp: MetricReadStamp,
        /// Recent samples for the trend line. Empty means no series exists for
        /// this metric — a rated wattage has nothing to plot.
        series: [Double] = [],
        sparklineMinimumRange: Double = MetricSparkline.minimumRange,
        /// Built on tap: the rail holds sixteen of these, so eager construction
        /// would create sixteen unused help sheets per redraw.
        help: @escaping () -> MetricHelpContent
    ) -> some View {
        VStack(spacing: 7) {
            MetricGlyph(icon, tint: color, scale: .card)
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .multilineTextAlignment(.center)
            // The trend sits behind the value instead of under it: a chart row of
            // its own would add its height to every grid cell.
            Text(value)
                .font(.system(size: 20, weight: .medium, design: .rounded))
                .foregroundStyle(AppTheme.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(alignment: .bottom) {
                    MetricSparkline(
                        values: series,
                        tint: color,
                        minimumVisibleRange: sparklineMinimumRange
                    )
                        .frame(height: 26)
                        .padding(.horizontal, 2)
                }
            Text(hint)
                .font(.system(size: 8.5))
                .foregroundStyle(AppTheme.textTertiary)
                .lineLimit(2)
                .multilineTextAlignment(.center)

            Spacer(minLength: 0)

            // Fixed height so all sixteen footers share a baseline regardless of
            // how many lines each cadence sentence needs.
            VStack(spacing: 2) {
                Text(SystemFieldPresentation.fieldLabel(
                    rawName: field,
                    friendlyName: dashboardText("p.system_field_parameter_alias"),
                    showRaw: showSystemFieldNames
                ))
                    .font(.system(size: 8, design: showSystemFieldNames ? .monospaced : .default))
                    .foregroundStyle(AppTheme.textTertiary.opacity(0.75))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                TimelineView(.periodic(from: Date(), by: 1)) { timeline in
                    Text(cadence.text(stamp, now: timeline.date))
                        .font(.system(size: 8))
                        .foregroundStyle(AppTheme.textTertiary.opacity(0.75))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(height: 24)
        }
        // Sized to the content. It was 186 while the stack only needed ~145, and
        // the Spacer turned that slack into a gap under the hint line.
        .frame(maxWidth: .infinity, minHeight: 148)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .overlay(alignment: .topTrailing) {
            MetricHelpButton(content: help(), selection: $selectedHelp)
                .padding(9)
        }
        .overlay(alignment: .trailing) { Rectangle().fill(AppTheme.divider).frame(width: 1) }
    }

    private var healthLabel: String {
        let health = snapshot.healthPercent
        if health >= 90 { return dashboardText("shell.health_good") }
        if health >= 80 { return dashboardText("shell.health_fair") }
        return dashboardText("shell.health_attention")
    }

    private var statusBanner: some View {
        // One snapshot for the banner. needsAttention reads healthPercent, and it
        // used to be re-evaluated by statusColor, statusSymbol and statusHeadline
        // separately — three snapshot rebuilds for one boolean.
        let attention = needsAttention
        return HStack(spacing: 16) {
            ZStack {
                Circle().fill(attention ? AppTheme.batteryOrange : AppTheme.batteryGreen)
                    .frame(width: 48, height: 48)
                Image(systemName: attention ? "exclamationmark" : "checkmark")
                    .font(.system(size: 20, weight: .bold)).foregroundStyle(AppTheme.selectionText)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(attention
                     ? dashboardText("shell.status_attention")
                     : dashboardText("shell.status_good"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(AppTheme.textPrimary)
                Text(statusSubtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.textTertiary)
            }
            Spacer()
            Text(batteryService.isLiveRefreshEnabled
                 ? dashboardText("p.live_10s")
                 : dashboardText("p.live_paused"))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(AppTheme.textTertiary)
        }
        .padding(18)
        .background(RoundedRectangle(cornerRadius: 15).fill(AppTheme.cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(AppTheme.cardBorder))
    }

    private var needsAttention: Bool { snapshot.healthPercent < 80 || data.temperatureCelsius >= 45 }
    private var statusSubtitle: String {
        dashboardText("shell.status_subtitle")
    }
}
