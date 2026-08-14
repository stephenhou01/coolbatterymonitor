import SwiftUI

/// A real-time stopwatch projection of charging pace. The number in the ring is
/// explicitly an estimate: real state of charge remains the separate system
/// value and is never interpolated or written back.
struct ChargingMomentumHero: View {
    /// Ten UI-only projection frames per second make the decimal trajectory
    /// visibly continuous without changing the underlying gauge cadence or the
    /// measured/estimated charge rate.
    static let projectionUpdatesPerSecond: Double = 10
    static let projectionRefreshInterval: TimeInterval = 1 / projectionUpdatesPerSecond

    let assessment: PowerAssessment
    let realPercent: Int
    let modelIdentifier: String
    let systemLoadWatts: Double?
    let isLive: Bool
    @Binding var lastAutoPlayedEpoch: UInt64?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ringRotation: Double = 0
    @State private var isWindowVisible = true
    @State private var stopwatchStartedAt: Date?
    @State private var stopwatchAnchorPercent: Double = 0
    private static let benchmarkCatalog = ChargingBenchmarkCatalog.bundled()

    private var estimate: ChargeSpeedEstimate? {
        assessment.chargeSpeed.acceptedValue ?? assessment.chargeSpeed.observedValue
    }

    private var isConflict: Bool {
        assessment.connection.phase == .conflict
            || assessment.supply.phase == .conflict
            || assessment.supply.phase == .unstable
            || assessment.measurementProgress.stage == .conflict
    }

    private var stopwatchIsActive: Bool { isLive && isWindowVisible }
    private var canDecorativelyAnimate: Bool { stopwatchIsActive && !reduceMotion }

    private var benchmark: ChargingBenchmarkResult {
        Self.benchmarkCatalog.evaluate(
            estimate: estimate,
            modelIdentifier: modelIdentifier,
            currentPercent: realPercent,
            systemLoadWatts: systemLoadWatts
        )
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 30) {
                momentumRing
                momentumDetails
            }
            VStack(alignment: .leading, spacing: 18) {
                HStack { Spacer(); momentumRing; Spacer() }
                momentumDetails
            }
        }
        .frame(maxWidth: .infinity, minHeight: 190)
        .padding(.horizontal, 8)
        .background(WindowVisibilityReader(isVisible: $isWindowVisible).frame(width: 0, height: 0))
        .onAppear { refreshAnimation() }
        .onDisappear { haltAnimation() }
        .onChange(of: assessment.epochID) { _, _ in refreshAnimation() }
        .onChange(of: realPercent) { _, _ in restartStopwatch() }
        .onChange(of: estimate) { oldValue, newValue in
            updateEstimate(from: oldValue, to: newValue)
        }
        .onChange(of: stopwatchIsActive) { _, _ in refreshAnimation(allowAutoReplay: false) }
        .onChange(of: canDecorativelyAnimate) { _, _ in refreshDecorativeAnimation() }
    }

    private var momentumRing: some View {
        TimelineView(.periodic(from: Date(), by: Self.projectionRefreshInterval)) { timeline in
            let elapsed = stopwatchElapsed(at: timeline.date)
            let displayPercent = stopwatchPercent(at: timeline.date)
            ZStack {
                Circle()
                    .stroke(AppTheme.cardBorder, lineWidth: 14)

                Circle()
                    .trim(from: 0, to: CGFloat(max(0.001, min(1, displayPercent / 100))))
                    .stroke(AppTheme.chargingGradient,
                            style: StrokeStyle(lineWidth: 14, lineCap: .round))
                    .rotationEffect(.degrees(-90))

                if estimate == nil && !isConflict {
                    Circle()
                        .trim(from: 0.08, to: 0.30)
                        .stroke(AppTheme.chargingCyan,
                                style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(ringRotation - 90))
                        .shadow(color: AppTheme.chargingCyan.opacity(0.45), radius: 7)
                } else if estimate != nil {
                    Circle()
                        .stroke(AppTheme.batteryGreen.opacity(0.30),
                                style: StrokeStyle(lineWidth: 2, dash: [7, 11]))
                        .rotationEffect(.degrees(ringRotation))
                }

                VStack(spacing: 4) {
                    if estimate == nil {
                        Image(systemName: isConflict ? "exclamationmark.triangle.fill" : "bolt.fill")
                            .font(.system(size: 25, weight: .bold))
                            .foregroundStyle(isConflict ? AppTheme.batteryRed : AppTheme.chargingCyan)
                        Text(isConflict ? dashboardText("momentum.conflict_short")
                                        : dashboardText("momentum.syncing_short"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                    } else {
                        Text(LNum("%.4f%%", displayPercent))
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .foregroundStyle(AppTheme.textPrimary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                        Text("\(dashboardText("momentum.speed_demo")) · \(stopwatchText(elapsed))")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(AppTheme.chargingCyan)
                            .monospacedDigit()
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ringAccessibilityLabel(at: timeline.date))
        }
        .frame(width: 176, height: 176)
    }

    private var momentumDetails: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(dashboardText("momentum.current_real"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.textTertiary)
                    Text(LNum("%d%%", realPercent))
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .foregroundStyle(AppTheme.textPrimary)
                        .monospacedDigit()
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(dashboardText("momentum.observed_power"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.textTertiary)
                    Text(observedPowerText)
                        .font(.system(size: 25, weight: .bold, design: .rounded))
                        .foregroundStyle(powerTint)
                        .monospacedDigit()
                }

                Spacer(minLength: 8)

                Button(action: replay) {
                    Label(dashboardText("momentum.restart_stopwatch"), systemImage: "stopwatch")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .disabled(estimate == nil)
            }

            Text(momentumHeadline)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(isConflict ? AppTheme.batteryRed : AppTheme.textPrimary)

            Text(momentumDetail)
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if assessment.chargingPower.acceptedValue == nil,
               assessment.chargingPower.observedValue != nil {
                Text(dashboardText("momentum.observed_power_note"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(AppTheme.batteryYellow)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Image(systemName: benchmarkSymbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(benchmarkTint)
                Text(benchmarkText)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(benchmarkTint.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(benchmarkTint.opacity(0.18)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var momentumHeadline: String {
        if isConflict { return dashboardText("momentum.conflict") }
        guard let estimate else { return dashboardText("momentum.syncing") }
        return LNum(dashboardText("momentum.speed_and_gain"),
                    estimate.percentPerMinute, estimate.percentPerSecond)
    }

    private var momentumDetail: String {
        if isConflict { return dashboardText("momentum.conflict_detail") }
        guard let estimate else { return dashboardText("momentum.syncing_detail") }
        if estimate.source == .measured {
            let seconds = Int((estimate.measuredWindowSeconds ?? 0).rounded())
            return dashboardText("momentum.measured_speed_detail",
                                 replacements: ["seconds": "\(seconds)"])
        }
        switch estimate.estimationBasis {
        case .historicalProfile:
            return dashboardText("momentum.historical_fit_detail")
        case .adapterProfile:
            return dashboardText("momentum.adapter_fit_detail")
        case .batteryCurrent:
            return dashboardText("momentum.current_fit_detail")
        case .powerBalance:
            return dashboardText("momentum.balance_fit_detail")
        case nil:
            return dashboardText("momentum.estimated_detail")
        }
    }

    private var benchmarkText: String {
        switch benchmark.state {
        case .unavailable, .insufficientSample:
            return dashboardText("momentum.benchmark_insufficient")
        case .estimatedLocked:
            return dashboardText("momentum.benchmark_locked")
        case .belowCommon:
            return dashboardText("momentum.benchmark_below")
        case .commonRange:
            return dashboardText("momentum.benchmark_common")
        case .exceeded(let percentile):
            return LNum(dashboardText("momentum.benchmark_exceeded"), percentile)
        case .topFive:
            return dashboardText("momentum.benchmark_top_five")
        }
    }

    private var benchmarkSymbol: String {
        switch benchmark.state {
        case .exceeded(_), .topFive: return "trophy.fill"
        case .commonRange: return "checkmark.seal.fill"
        case .belowCommon: return "gauge.medium"
        case .unavailable, .estimatedLocked, .insufficientSample: return "person.3.fill"
        }
    }

    private var benchmarkTint: Color {
        switch benchmark.state {
        case .exceeded(_), .topFive: return AppTheme.batteryGreen
        case .belowCommon: return AppTheme.batteryYellow
        case .commonRange: return AppTheme.chargingCyan
        case .unavailable, .estimatedLocked, .insufficientSample: return AppTheme.textTertiary
        }
    }

    private var observedPowerText: String {
        guard let watts = assessment.chargingPower.acceptedValue
                ?? assessment.chargingPower.observedValue else { return "—" }
        return DashboardMetricSnapshot.qualifiedPowerText(
            watts: watts,
            quality: assessment.chargingPower.valueQuality
        )
    }

    private var powerTint: Color {
        assessment.chargingPower.acceptedValue == nil
            ? AppTheme.chargingCyan : AppTheme.batteryGreen
    }

    private func ringAccessibilityLabel(at now: Date) -> String {
        if let estimate {
            return L("momentum.a11y_stopwatch", realPercent,
                     stopwatchPercent(at: now), estimate.percentPerSecond)
        }
        return isConflict ? dashboardText("momentum.conflict") : dashboardText("momentum.syncing")
    }

    private func stopwatchElapsed(at now: Date) -> TimeInterval {
        guard stopwatchIsActive, let stopwatchStartedAt else { return 0 }
        return max(0, now.timeIntervalSince(stopwatchStartedAt))
    }

    private func stopwatchPercent(at now: Date) -> Double {
        guard let estimate else { return Double(realPercent) }
        return estimate.simulatedPercent(
            startingAt: stopwatchAnchorPercent,
            afterSeconds: stopwatchElapsed(at: now)
        )
    }

    private func stopwatchText(_ elapsed: TimeInterval) -> String {
        let seconds = max(0, Int(elapsed.rounded(.down)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func refreshAnimation(allowAutoReplay: Bool = true) {
        haltAnimation()
        guard estimate != nil else {
            stopwatchStartedAt = nil
            stopwatchAnchorPercent = Double(realPercent)
            startSpinnerIfNeeded()
            return
        }
        guard stopwatchIsActive else {
            stopwatchStartedAt = nil
            stopwatchAnchorPercent = Double(realPercent)
            return
        }
        guard allowAutoReplay, lastAutoPlayedEpoch != assessment.epochID else {
            if stopwatchStartedAt == nil {
                stopwatchAnchorPercent = Double(realPercent)
                stopwatchStartedAt = Date()
            }
            return
        }
        lastAutoPlayedEpoch = assessment.epochID
        restartStopwatch()
    }

    private func updateEstimate(
        from oldValue: ChargeSpeedEstimate?,
        to newValue: ChargeSpeedEstimate?
    ) {
        guard newValue != nil else {
            refreshAnimation()
            return
        }
        if oldValue == nil {
            refreshAnimation()
        } else if let oldValue {
            let now = Date()
            stopwatchAnchorPercent = oldValue.simulatedPercent(
                startingAt: stopwatchAnchorPercent,
                afterSeconds: stopwatchElapsed(at: now)
            )
            stopwatchStartedAt = stopwatchIsActive ? now : nil
        }
    }

    private func replay() {
        guard estimate != nil else { return }
        restartStopwatch()
    }

    private func restartStopwatch() {
        haltAnimation()
        stopwatchAnchorPercent = Double(realPercent)
        stopwatchStartedAt = stopwatchIsActive ? Date() : nil
    }

    private func startSpinnerIfNeeded() {
        guard canDecorativelyAnimate, !isConflict else { return }
        withTransaction(Transaction(animation: nil)) { ringRotation = 0 }
        withAnimation(.linear(duration: 0.64).repeatForever(autoreverses: false)) {
            ringRotation = 360
        }
    }

    private func haltAnimation() {
        withTransaction(Transaction(animation: nil)) { ringRotation = 0 }
    }

    private func refreshDecorativeAnimation() {
        haltAnimation()
        if estimate == nil { startSpinnerIfNeeded() }
    }
}
