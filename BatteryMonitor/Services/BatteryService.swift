import Foundation
import Combine
import AppKit
import IOKit
import IOKit.ps

class BatteryService: ObservableObject {
    @Published var batteryData = BatteryData()
    @Published var chargingHistory: [ChargingSession] = []
    @Published private(set) var activeChargingSession: ChargingSessionProgress? = nil
    @Published var realtimeData: [RealtimeDataPoint] = []
    /// Three-minute permanent archive loaded only for the chart's trailing
    /// 24-hour window. Older daily files remain on disk and are never pruned.
    @Published private(set) var archivedRealtimeData: [RealtimeDataPoint] = []
    /// Four-layer live evidence merged with the 464-row metadata catalog.
    @Published private(set) var systemDataSnapshot = SystemDataSnapshot()
    @Published private(set) var isLiveRefreshEnabled = true
    /// 仅包含电池供电时由系统直接给出的有效剩余时间，约56秒一个持久化样本。
    @Published private(set) var runtimeSamples: [RuntimeSample] = []
    @Published var isLoadingHistory = false
    @Published var lastHistoryUpdate: Date? = nil
    /// 消费者层洞察。nil = 首帧还没算出来。
    @Published var insight: BatteryInsight? = nil
    /// 充电速度预测。nil = 没在充电、已充满，或还没有可用读数。
    ///
    /// 在这里算而不是在 View 里算：菜单栏 label 每次重绘都会走一遍 body，而这个
    /// 值只可能在电量计发布新样本时变化，跟着十秒轮询算一次就够。
    @Published private(set) var chargeSpeed: ChargeSpeedEstimate? = nil
    /// Capacity-counter-based five-minute discharge rate for the overview card.
    /// History is derived from the existing telemetry and is not persisted as a
    /// second cache or schema.
    @Published private(set) var dischargeRateState: BatteryDischargeRateState = .collecting
    @Published private(set) var dischargeRateHistory: [BatteryDischargeRatePoint] = []
    /// Whole-computer average power over 1/5/10/30 minutes, differenced off the
    /// gauge's accumulated energy counter. All four windows are published as one
    /// value so the four cards always describe the same segment.
    @Published private(set) var systemLoadAverages = SystemLoadAverageSet.unavailable

    private struct PowerSourceProbe: Equatable {
        let externalConnected: Bool
        let gaugeUpdateTime: Date?
        let readAt: Date
    }

    private var timer: Timer?
    private var probeTimer: Timer?
    private var batteryProbeService: io_service_t = IO_OBJECT_NULL
    private var lastProbe: PowerSourceProbe?
    private var lastHandledGaugeUpdateTime: Date?
    private var connectionChangedAt: Date?
    private var transitionEstimateReady = true
    private var transitionEstimateAppliedAt: Date?
    private var lastFullRefreshAt: Date?
    private var probeWasUnavailable = false
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var powerSourceRefreshWorkItem: DispatchWorkItem?
    private var terminationObserver: NSObjectProtocol?
    /// Retains per-signal change times across Gauge frames and transition probes. Recreating this
    /// inside `fetchData` would collapse every source back to the same poll time
    /// and make the freshness arbitration meaningless.
    private var powerAssessmentResolver = PowerAssessmentResolver()
    /// Live power and process context refresh every ten seconds. Remaining-time
    /// history still applies RuntimeSample's 56-second de-duplication gate, so a
    /// faster UI poll never inflates the system-estimate sample count.
    static let liveRefreshInterval: TimeInterval = 10
    static let powerSourceProbeInterval: TimeInterval = 1
    static let connectionEstimateDelay: TimeInterval = 3
    static let missingGaugeFallbackInterval: TimeInterval = 60
    static let probeInterruptionThreshold: TimeInterval = 25
    static let powerSourceProbeFieldNames = ["ExternalConnected", "UpdateTime"]
    private let refreshInterval = BatteryService.liveRefreshInterval
    private var lastKnownPercent: Int? = nil
    private var lastKnownPercentTime: Date? = nil
    /// Keep one complete day of ten-second telemetry so every metric drawer can
    /// switch between 10 minutes, 1 hour and 24 hours without inventing points.
    /// The chart downsamples only for drawing; calculations keep the raw samples.
    static let maxRealtimePoints = Int(24 * 60 * 60 / liveRefreshInterval) + 1
    private let maxRuntimeSamples = 10_000
    /// Runtime history changes at the fuel-gauge cadence, but encoding and
    /// rewriting up to 10,000 samples every minute is needless disk activity.
    /// Keep live samples in memory and flush at most once every five minutes,
    /// plus on pause/termination.
    static let runtimePersistenceInterval: TimeInterval = 5 * 60
    private var runtimeHistoryDirty = false
    private var lastRuntimeHistorySave: Date?

    // Self-recording charging history
    private var chargingSessionTracker = ChargingSessionTracker()
    private var lastActiveChargingSessionSave: Date?
    private static let activeChargingSessionPersistenceInterval: TimeInterval = 60

    // History cache (sandboxed container)
    private let cacheDir: URL = {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let dir = base
            .appendingPathComponent("BatteryMonitor", isDirectory: true)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private var historyCacheURL: URL { cacheDir.appendingPathComponent("history_cache.json") }
    private var activeChargingSessionURL: URL { cacheDir.appendingPathComponent("active_charging_session.json") }
    private var socHistoryURL: URL { cacheDir.appendingPathComponent("soc_history.json") }
    private var runtimeHistoryURL: URL { cacheDir.appendingPathComponent("runtime_history.json") }
    private var realtimeHistoryURL: URL { cacheDir.appendingPathComponent("realtime_history.json") }
    private var realtimeHistoryDirty = false
    private var lastRealtimeHistorySave: Date?
    private var telemetryArchiveDirectory: URL {
        cacheDir.appendingPathComponent("TelemetryHistory", isDirectory: true)
    }
    private var telemetryArchiveDirtyDay: String?
    private var lastTelemetryArchiveSave: Date?
    /// Rebuilding a full 24-hour derived rate series on every ten-second UI poll
    /// would be wasteful. Refresh when the gauge publishes, the capacity changes,
    /// or the external-power/direction state changes instead.
    private var lastDischargeRateRefreshStamp: Date?
    private var lastDischargeRateCapacity: Int?
    private var lastDischargeRateFullCapacity: Int?
    private var lastDischargeRateConnectionState: Bool?
    private var lastDischargeRateDirection = 0
    private var lastDischargeRateObservationTimestamp: Date?
    /// The accumulators only move when the gauge publishes, so the window
    /// averages cannot change between frames. Rebuild on a counter change or an
    /// observation gap, not on every ten-second poll.
    private var lastSystemLoadAverageAccumulated: Int64?
    private var lastSystemLoadAverageCount: Int64?
    private var lastSystemLoadAverageObservationTimestamp: Date?

    /// 自记录的每日 SOC / 温度 / 满充存放快照。习惯评分、周报、循环速率都靠它。
    private var socHistory = SOCHistory()
    private var lastInsightRefresh: Date?
    /// 上次算 insight 时的语言，用来在切换语言后立即重算
    private var lastInsightLanguage: String?
    /// 洞察使用更慢的独立节流，避免同一批硬件值反复重算。
    private let insightRefreshInterval: TimeInterval = 30

    /// 最近一次进程采样，供耗电分析用
    private var latestProcesses: [ProcessPowerInfo] = []

    init() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.flushPersistentState()
        }
    }

    deinit {
        timer?.invalidate()
        probeTimer?.invalidate()
        removePowerSourceNotifications()
        releaseBatteryProbeService()
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    func startMonitoring() {
        timer?.invalidate()
        probeTimer?.invalidate()
        loadCachedHistory()
        loadActiveChargingSession()
        loadSOCHistory()
        loadRuntimeHistory()
        loadRealtimeHistory()
        loadTelemetryArchive()
        fetchData(recordHistorySample: true)
        guard isLiveRefreshEnabled else { return }
        installPowerSourceNotifications()
        scheduleHistoryTimer()
        scheduleProbeTimer()
    }

    private func scheduleHistoryTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] _ in
            self?.recordCachedRealtimeSample()
        }
        // Give macOS room to coalesce this wake-up with process sampling and
        // other system maintenance without changing the visible 10-second rate.
        t.tolerance = min(1.5, refreshInterval * 0.15)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func scheduleProbeTimer() {
        probeTimer?.invalidate()
        pollPowerSourceProbe()
        let t = Timer(timeInterval: Self.powerSourceProbeInterval, repeats: true) { [weak self] _ in
            self?.pollPowerSourceProbe()
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        probeTimer = t
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        probeTimer?.invalidate()
        probeTimer = nil
        removePowerSourceNotifications()
        releaseBatteryProbeService()
        flushPersistentState()
    }

    func setLiveRefreshEnabled(_ enabled: Bool) {
        guard enabled != isLiveRefreshEnabled else { return }
        isLiveRefreshEnabled = enabled
        if enabled {
            fetchData(recordHistorySample: true)
            installPowerSourceNotifications()
            scheduleHistoryTimer()
            scheduleProbeTimer()
        } else {
            stopMonitoring()
        }
    }

    /// Manual refresh remains available while automatic refresh is paused.
    func refreshNow() { fetchData(recordHistorySample: true) }

    /// IOPowerSources publishes the connection event before the battery gauge's
    /// minute-scale frame usually changes. The callback shares the same narrow
    /// probe path as the one-second timer; it never turns a connection event into
    /// an expensive full telemetry refresh by itself.
    private func installPowerSourceNotifications() {
        guard powerSourceRunLoopSource == nil else { return }
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let service = Unmanaged<BatteryService>
                .fromOpaque(context)
                .takeUnretainedValue()
            service.schedulePowerSourceEventRefresh()
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let unmanagedSource = IOPSNotificationCreateRunLoopSource(callback, context) else {
            return
        }
        let source = unmanagedSource.takeRetainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        powerSourceRunLoopSource = source
    }

    private func removePowerSourceNotifications() {
        powerSourceRefreshWorkItem?.cancel()
        powerSourceRefreshWorkItem = nil
        guard let source = powerSourceRunLoopSource else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        powerSourceRunLoopSource = nil
    }

    private func schedulePowerSourceEventRefresh() {
        guard isLiveRefreshEnabled else { return }
        powerSourceRefreshWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isLiveRefreshEnabled else { return }
            self.pollPowerSourceProbe()
            self.powerSourceRefreshWorkItem = nil
        }
        powerSourceRefreshWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: item)
    }

    // MARK: - One-Second Power Source Probe

    private func pollPowerSourceProbe(now: Date = Date()) {
        guard isLiveRefreshEnabled else { return }
        guard let probe = readPowerSourceProbe(at: now) else {
            probeWasUnavailable = true
            powerAssessmentResolver.observeProbe(at: now)
            if (lastFullRefreshAt.map({ now.timeIntervalSince($0) })
                ?? Self.missingGaugeFallbackInterval) >= Self.missingGaugeFallbackInterval {
                fetchData()
            }
            return
        }

        powerAssessmentResolver.observeProbe(at: probe.readAt)
        let recovered = probeWasUnavailable
        probeWasUnavailable = false
        let previous = lastProbe
        lastProbe = probe

        if Self.probeRequiresRecoveryRefresh(
            previousReadAt: previous?.readAt,
            currentReadAt: probe.readAt,
            recoveredFromFailure: recovered
        ) {
            fetchData()
            return
        }

        if let previous, previous.externalConnected != probe.externalConnected {
            connectionChangedAt = probe.readAt
            transitionEstimateReady = false
            transitionEstimateAppliedAt = nil
            publishProbeTopology(probe)
        }

        if let gauge = probe.gaugeUpdateTime,
           gauge != lastHandledGaugeUpdateTime {
            lastHandledGaugeUpdateTime = gauge
            fetchData()
            return
        }

        if probe.gaugeUpdateTime == nil,
           (lastFullRefreshAt.map({ probe.readAt.timeIntervalSince($0) })
                ?? Self.missingGaugeFallbackInterval) >= Self.missingGaugeFallbackInterval {
            fetchData()
            return
        }

        if let changedAt = connectionChangedAt,
           transitionEstimateAppliedAt != changedAt,
           probe.readAt.timeIntervalSince(changedAt) >= Self.connectionEstimateDelay {
            transitionEstimateReady = true
            transitionEstimateAppliedAt = changedAt
            refreshTransitionEstimate(externalConnected: probe.externalConnected, at: probe.readAt)
        }
    }

    private func readPowerSourceProbe(at readAt: Date) -> PowerSourceProbe? {
        for _ in 0..<2 {
            let service = ensureBatteryProbeService()
            guard service != IO_OBJECT_NULL else { continue }
            guard let externalValue = probeProperty(Self.powerSourceProbeFieldNames[0], service: service),
                  let externalConnected = boolValue(externalValue) else {
                releaseBatteryProbeService()
                continue
            }
            let gaugeUpdateTime = probeProperty(Self.powerSourceProbeFieldNames[1], service: service)
                .flatMap(Self.gaugeDate)
            return PowerSourceProbe(
                externalConnected: externalConnected,
                gaugeUpdateTime: gaugeUpdateTime,
                readAt: readAt
            )
        }
        return nil
    }

    static func probeRequiresRecoveryRefresh(
        previousReadAt: Date?,
        currentReadAt: Date,
        recoveredFromFailure: Bool
    ) -> Bool {
        if recoveredFromFailure { return true }
        guard let previousReadAt else { return false }
        return currentReadAt.timeIntervalSince(previousReadAt) > probeInterruptionThreshold
    }

    private func ensureBatteryProbeService() -> io_service_t {
        if batteryProbeService != IO_OBJECT_NULL { return batteryProbeService }
        batteryProbeService = IOServiceGetMatchingService(
            kIOMainPortDefault,
            IOServiceMatching("AppleSmartBattery")
        )
        return batteryProbeService
    }

    private func releaseBatteryProbeService() {
        guard batteryProbeService != IO_OBJECT_NULL else { return }
        IOObjectRelease(batteryProbeService)
        batteryProbeService = IO_OBJECT_NULL
    }

    private func probeProperty(_ key: String, service: io_service_t) -> Any? {
        IORegistryEntryCreateCFProperty(
            service,
            key as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue()
    }

    private func boolValue(_ value: Any) -> Bool? {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        return nil
    }

    private func publishProbeTopology(_ probe: PowerSourceProbe) {
        var data = batteryData
        let assessment = resolveAssessment(
            data: data,
            detail: data.hardwareDetail,
            externalConnected: probe.externalConnected,
            rawExternalConnected: probe.externalConnected,
            polledAt: probe.readAt,
            transitionEstimateReady: false,
            isTransitionProbe: true
        )
        applyAssessment(assessment, to: &data)
        if !probe.externalConnected { data.chargerWattage = 0 }
        batteryData = data
    }

    private func refreshTransitionEstimate(externalConnected: Bool, at readAt: Date) {
        guard let info = Self.readRegistry() else { return }
        let detail = Self.parseHardwareDetail(
            info,
            fallbackCycleCount: batteryData.cycleCount,
            previous: batteryData.hardwareDetail
        )
        var data = batteryData
        let external = (info["ExternalConnected"] as? Bool) ?? externalConnected
        guard external == externalConnected else { return }
        let assessment = resolveAssessment(
            data: data,
            detail: detail,
            externalConnected: external,
            rawExternalConnected: detail.appleRawExternalConnected ?? external,
            polledAt: readAt,
            transitionEstimateReady: true,
            isTransitionProbe: true
        )
        applyAssessment(assessment, to: &data)
        if external, detail.adapterWatts > 0 {
            data.chargerWattage = detail.adapterWatts
        } else if !external {
            data.chargerWattage = 0
        }
        batteryData = data
    }

    func refreshHistory() {
        // History is self-recorded; just reload from cache
        loadCachedHistory()
        lastHistoryUpdate = Date()
    }

    // MARK: - Native IOKit Data Fetching

    /// 电量计用65535表示尚未就绪/不适用；产品层也拒绝超过24小时的夸张值。
    /// 插电状态不把任何电量计时间当作当前放电续航。
    static func preferredSystemTimeRemaining(
        isOnAC: Bool,
        timeRemaining: Int?,
        avgTimeToEmpty: Int?
    ) -> Int? {
        guard !isOnAC else { return nil }
        if let timeRemaining, RuntimeSample.isValid(minutes: timeRemaining) {
            return timeRemaining
        }
        if let avgTimeToEmpty, RuntimeSample.isValid(minutes: avgTimeToEmpty) {
            return avgTimeToEmpty
        }
        return nil
    }

    /// 功耗口径：BatteryData.SystemPower直读优先，SystemLoad次之，I×V只作回退。
    static func preferredPowerWatts(
        hardwareDetail: BatteryHardwareDetail,
        amperage: Int,
        voltage: Double
    ) -> Double {
        let direct = hardwareDetail.systemPowerWatts
        if direct.isFinite, direct > 0 { return direct }

        if hardwareDetail.systemLoad != 0 {
            return Double(abs(hardwareDetail.systemLoad)) / 1000.0
        }

        guard amperage != 0, voltage.isFinite, voltage > 0 else { return 0 }
        return Double(abs(amperage)) / 1000.0 * voltage
    }

    private func fetchData(recordHistorySample: Bool = false) {
        var data = BatteryData()
        data.lastUpdated = Date()
        data.batteryModel = Host.current().localizedName ?? ""
        data.modelIdentifier = Self.hardwareModel()
        var rawExternalConnected: Bool?

        // Get battery service from IOKit registry
        let batteryInfo = getBatteryProperties()

        if let info = batteryInfo {
            data.percent = info["CurrentCapacity"] as? Int ?? 0
            let maxCap = info["MaxCapacity"] as? Int ?? 100
            if maxCap > 0 && maxCap <= 100 {
                data.percent = Int(Double(data.percent) / Double(maxCap) * 100.0)
            }

            data.isCharging = (info["IsCharging"] as? Bool) ?? false
            rawExternalConnected = info["ExternalConnected"] as? Bool
            data.isFullyCharged = (info["FullyCharged"] as? Bool) ?? false

            if let amperage = info["Amperage"] as? Int {
                data.amperage = amperage
            }
            if let voltage = info["Voltage"] as? Int {
                data.voltage = voltage > 1000 ? Double(voltage) / 1000.0 : Double(voltage)
            }
            if let cycleCount = info["CycleCount"] as? Int {
                data.cycleCount = cycleCount
            }
            if let temp = info["Temperature"] as? Int {
                data.temperatureCelsius = Self.decodeTemperature(temp)
            }
            if let designCap = info["DesignCapacity"] as? Int {
                data.designCapacity = designCap
            }
            if let rawMaxCap = info["AppleRawMaxCapacity"] as? Int, rawMaxCap > 200 {
                data.maxCapacity = rawMaxCap
            } else if let maxCapmAh = info["MaxCapacity"] as? Int, maxCapmAh > 200 {
                data.maxCapacity = maxCapmAh
            }

            // Charger wattage from AdapterDetails
            if let adapterDetails = info["AdapterDetails"] as? [String: Any] {
                if let watts = adapterDetails["Watts"] as? Int {
                    data.chargerWattage = watts
                } else if let watts = adapterDetails["AdapterWatts"] as? Int {
                    data.chargerWattage = watts
                }
            }

            // 上一拍的解析结果只为一件事传进去：比对两个 UpdateTime 学出电量计的真实
            // 发布周期，倒计时才不用写死 60 秒。
            data.hardwareDetail = Self.parseHardwareDetail(
                info,
                fallbackCycleCount: data.cycleCount,
                previous: batteryData.hardwareDetail
            )

            // 主界面和洞察统一使用系统对齐口径；拿不到PackReserve才退回裸容量比例。
            if let systemHealth = data.hardwareDetail.systemHealthPercent,
               systemHealth.isFinite, systemHealth > 0 {
                data.maxCapacityPercent = min(100, max(0, Int(systemHealth.rounded())))
            } else if data.maxCapacity > 0 && data.designCapacity > 0 {
                let rawHealth = Double(data.maxCapacity) / Double(data.designCapacity) * 100.0
                data.maxCapacityPercent = min(100, max(0, Int(rawHealth.rounded())))
            }

            if data.maxCapacityPercent >= 80 {
                data.condition = .normal
            } else if data.maxCapacityPercent >= 60 {
                data.condition = .replaceSoon
            } else {
                data.condition = .replaceNow
            }
        }

        // Fallback: use IOPowerSources for basic info if IOKit failed
        if data.percent == 0 {
            rawExternalConnected = rawExternalConnected ?? fetchFromIOPowerSources(&data)
        }

        let detail = data.hardwareDetail
        let assessment = resolveAssessment(
            data: data,
            detail: detail,
            externalConnected: rawExternalConnected,
            rawExternalConnected: detail.appleRawExternalConnected,
            polledAt: data.lastUpdated,
            transitionEstimateReady: transitionEstimateReady
        )
        applyAssessment(assessment, to: &data)
        // Rating is identity metadata, not a connection fallback. Clearing the
        // product value on disconnect/unknown prevents a previous adapter from
        // being relabelled as the next one; raw hardware detail remains untouched.
        if assessment.connection.target != .connected { data.chargerWattage = 0 }
        data.timeRemainingMinutes = Self.preferredSystemTimeRemaining(
            isOnAC: data.isOnAC,
            timeRemaining: data.hardwareDetail.timeRemainingRaw,
            avgTimeToEmpty: data.hardwareDetail.avgTimeToEmpty
        )

        data.currentPowerWatts = Self.preferredPowerWatts(
            hardwareDetail: data.hardwareDetail,
            amperage: data.amperage,
            voltage: data.voltage
        )

        // Charge rate calculation
        calculateChargeRate(&data)

        self.systemDataSnapshot = SystemDataCollector.collect(registry: batteryInfo)
        // Compatibility surface for existing menu/trends consumers. The value is
        // resolved once inside PowerAssessmentResolver; no second formula lives here.
        self.chargeSpeed = assessment.chargeSpeed.acceptedValue
        self.batteryData = data
        self.lastFullRefreshAt = data.lastUpdated
        self.lastHandledGaugeUpdateTime = detail.gaugeUpdateTime
        if let external = rawExternalConnected {
            lastProbe = PowerSourceProbe(
                externalConnected: external,
                gaugeUpdateTime: detail.gaugeUpdateTime,
                readAt: data.lastUpdated
            )
        }
        if recordHistorySample { recordCachedRealtimeSample(at: data.lastUpdated) }
        refreshDischargeRateIfNeeded(data)
        refreshSystemLoadAveragesIfNeeded(data)

        recordRuntimeSample(data)
        recordSOCSnapshot(data)
        refreshInsightIfNeeded(data)
    }

    private func resolveAssessment(
        data: BatteryData,
        detail: BatteryHardwareDetail,
        externalConnected: Bool?,
        rawExternalConnected: Bool?,
        polledAt: Date,
        transitionEstimateReady: Bool,
        isTransitionProbe: Bool = false
    ) -> PowerAssessment {
        let rawBatteryCurrent: Int? = {
            if detail.presentRawFields.contains("InstantAmperage") {
                return detail.instantAmperage
            }
            if detail.presentRawFields.contains("Amperage") {
                return detail.smoothedAmperage
            }
            return data.amperage == 0 ? nil : data.amperage
        }()
        let batteryVoltage = detail.packVoltage > 0
            ? Double(detail.packVoltage) / 1000.0
            : data.voltage
        let fullChargeCapacity = detail.presentRawFields.contains("AppleRawMaxCapacity")
            && detail.appleRawMaxCapacity > 0
            ? detail.appleRawMaxCapacity
            : data.maxCapacity
        let qualifiedTimeToFull: Int? = {
            guard let minutes = detail.avgTimeToFull,
                  RuntimeSample.isValid(minutes: minutes) else { return nil }
            return minutes
        }()
        return powerAssessmentResolver.resolve(PowerAssessmentInput(
            externalConnected: externalConnected,
            rawExternalConnected: rawExternalConnected,
            adapterDetailsPresent: detail.adapterWatts > 0 || !detail.adapterDescription.isEmpty,
            adapterRatedWatts: detail.adapterWatts > 0 ? detail.adapterWatts : nil,
            isCharging: data.isCharging,
            isFullyCharged: data.isFullyCharged,
            gaugeUpdateTime: detail.gaugeUpdateTime,
            learnedGaugeInterval: detail.gaugePublishInterval,
            currentPercent: data.percent,
            fullChargeCapacity: fullChargeCapacity > 0 ? fullChargeCapacity : nil,
            avgTimeToFullMinutes: qualifiedTimeToFull,
            rawCurrentCapacity: detail.presentRawFields.contains("AppleRawCurrentCapacity")
                ? detail.appleRawCurrentCapacity : nil,
            rawMaxCapacity: detail.presentRawFields.contains("AppleRawMaxCapacity")
                ? detail.appleRawMaxCapacity : nil,
            batteryCurrentMilliamps: rawBatteryCurrent,
            batteryVoltageVolts: batteryVoltage > 0 ? batteryVoltage : nil,
            systemPowerInWatts: detail.presentRawFields.contains("PowerTelemetryData.SystemPowerIn")
                ? Double(detail.systemPowerIn) / 1000 : nil,
            systemVoltageInVolts: detail.presentRawFields.contains("PowerTelemetryData.VoltageIn")
                || detail.presentRawFields.contains("PowerTelemetryData.SystemVoltageIn")
                ? Double(detail.systemVoltageIn) / 1000 : nil,
            systemCurrentInAmps: detail.presentRawFields.contains("PowerTelemetryData.CurrentIn")
                || detail.presentRawFields.contains("PowerTelemetryData.SystemCurrentIn")
                ? Double(detail.systemCurrentIn) / 1000 : nil,
            systemPowerInAccumulatorCount: detail.systemPowerInAccumulatorCount,
            systemPowerWatts: detail.presentRawFields.contains("BatteryData.SystemPower")
                ? detail.systemPowerWatts : nil,
            systemLoadWatts: detail.presentRawFields.contains("PowerTelemetryData.SystemLoad")
                ? Double(detail.systemLoad) / 1000 : nil,
            portControllers: detail.portControllers,
            transitionEstimateReady: transitionEstimateReady,
            isTransitionProbe: isTransitionProbe,
            polledAt: polledAt
        ))
    }

    private func applyAssessment(_ assessment: PowerAssessment, to data: inout BatteryData) {
        data.powerAssessment = assessment
        data.powerConnectionResolution = assessment.legacyConnectionResolution
        data.isOnAC = assessment.connection.target == .connected
        data.timeRemainingMinutes = Self.preferredSystemTimeRemaining(
            isOnAC: data.isOnAC,
            timeRemaining: data.hardwareDetail.timeRemainingRaw,
            avgTimeToEmpty: data.hardwareDetail.avgTimeToEmpty
        )
    }

    private func recordCachedRealtimeSample(at timestamp: Date = Date()) {
        guard batteryData.powerAssessment != nil else { return }
        var data = batteryData
        data.lastUpdated = timestamp
        recordChargingSession(data)
        let dataPoint = makeRealtimeDataPoint(data: data, timestamp: timestamp)
        realtimeData.append(dataPoint)
        if realtimeData.count > Self.maxRealtimePoints {
            realtimeData.removeFirst(realtimeData.count - Self.maxRealtimePoints)
        }
        realtimeHistoryDirty = true
        recordTelemetryArchive(dataPoint)
        saveRealtimeHistoryIfNeeded()
        saveTelemetryArchiveIfNeeded()
        refreshInsightIfNeeded(data)
    }

    private func makeRealtimeDataPoint(data: BatteryData, timestamp: Date) -> RealtimeDataPoint {
        let detail = data.hardwareDetail
        let assessment = data.powerAssessment
        let pointSnapshot = DashboardMetricSnapshot(data: data, realtimeData: [])
        let hasVoltageIn = detail.presentRawFields.contains("PowerTelemetryData.VoltageIn")
            || detail.presentRawFields.contains("PowerTelemetryData.SystemVoltageIn")
        let hasCurrentIn = detail.presentRawFields.contains("PowerTelemetryData.CurrentIn")
            || detail.presentRawFields.contains("PowerTelemetryData.SystemCurrentIn")
        return RealtimeDataPoint(
            timestamp: timestamp,
            voltage: data.voltage,
            amperage: Double(data.amperage),
            power: assessment?.systemLoad.acceptedValue
                ?? assessment?.systemLoad.observedValue
                ?? data.currentPowerWatts,
            temperature: data.temperatureCelsius,
            percent: data.percent,
            inputPower: data.isOnAC
                ? (assessment?.adapterInput.acceptedValue ?? assessment?.adapterInput.observedValue)
                : 0,
            adapterVoltage: data.isOnAC && detail.adapterVoltage > 0
                ? Double(detail.adapterVoltage) / 1000.0 : nil,
            adapterCurrent: data.isOnAC && detail.adapterCurrent > 0
                ? Double(detail.adapterCurrent) / 1000.0 : nil,
            isOnAC: data.isOnAC,
            rawCurrentCapacity: detail.presentRawFields.contains("AppleRawCurrentCapacity")
                ? detail.appleRawCurrentCapacity : nil,
            adapterRatedPower: data.chargerWattage > 0 ? Double(data.chargerWattage) : nil,
            adapterDescription: data.isOnAC && !detail.adapterDescription.isEmpty
                ? detail.adapterDescription : nil,
            adapterOutputPower: data.isOnAC
                ? (assessment?.adapterInput.acceptedValue ?? assessment?.adapterInput.observedValue)
                : 0,
            batteryPower: assessment?.batteryPower.acceptedValue
                ?? assessment?.batteryPower.observedValue,
            chargingPower: pointSnapshot.batteryChargingPowerWatts,
            cycleCount: data.cycleCount,
            healthPercent: pointSnapshot.healthPercent,
            powerEpochID: assessment?.epochID,
            connectionPhase: assessment?.connection.phase,
            connectionConfidence: assessment?.connection.confidence.rawValue,
            batteryFlowState: assessment?.batteryFlow.state,
            batteryFlowPhase: assessment?.batteryFlow.phase,
            batteryFlowConfidence: assessment?.batteryFlow.confidence.rawValue,
            supplyState: assessment?.supply.state,
            supplyConfidence: assessment?.supply.confidence.rawValue,
            gaugeFrameAt: detail.gaugeUpdateTime,
            rawMaxCapacity: detail.presentRawFields.contains("AppleRawMaxCapacity")
                ? detail.appleRawMaxCapacity : nil,
            appleRawBatteryVoltage: detail.presentRawFields.contains("AppleRawBatteryVoltage")
                ? Double(detail.appleRawBatteryVoltage ?? 0) / 1000 : nil,
            instantAmperage: detail.presentRawFields.contains("InstantAmperage")
                ? Double(detail.instantAmperage) : nil,
            systemVoltageIn: data.isOnAC && hasVoltageIn
                ? Double(detail.systemVoltageIn) / 1000 : nil,
            systemCurrentIn: data.isOnAC && hasCurrentIn
                ? Double(detail.systemCurrentIn) / 1000 : nil,
            systemLoad: assessment?.systemLoad.acceptedValue
                ?? assessment?.systemLoad.observedValue,
            observedAdapterInputPower: assessment?.adapterInput.observedValue,
            observedChargingPower: assessment?.chargingPower.observedValue,
            systemPowerQuality: assessment?.systemLoad.valueQuality,
            adapterInputQuality: assessment?.adapterInput.valueQuality,
            batteryPowerQuality: assessment?.batteryPower.valueQuality,
            chargingPowerQuality: assessment?.chargingPower.valueQuality,
            systemPowerOrigin: assessment?.systemLoad.origin,
            adapterInputOrigin: assessment?.adapterInput.origin,
            batteryPowerOrigin: assessment?.batteryPower.origin,
            chargingPowerOrigin: assessment?.chargingPower.origin,
            measurementStage: assessment?.measurementProgress.stage,
            measurementConnectionStartedAt: assessment?.measurementProgress.connectionStartedAt,
            measurementBaselineGaugeAt: assessment?.measurementProgress.capacityBaselineGaugeAt,
            measurementDirectionFrames: assessment?.measurementProgress.validDirectionFrames,
            measurementVerifiedSpan: assessment?.measurementProgress.verifiedCapacitySpan,
            measurementTargetSpan: assessment?.measurementProgress.targetCapacitySpan,
            measurementExpectedCompletionAt: assessment?.measurementProgress.expectedCompletionAt,
            measurementGaugeFresh: assessment?.measurementProgress.isGaugeFresh,
            accumulatedSystemLoad: detail.presentRawFields
                .contains(SystemLoadAverage.accumulatedFieldPath)
                ? detail.accumulatedSystemLoad : nil,
            systemLoadAccumulatorCount: detail.presentRawFields
                .contains(SystemLoadAverage.countFieldPath)
                ? detail.systemLoadAccumulatorCount : nil
        )
    }

    // MARK: - Consumer Insight

    private func recordSOCSnapshot(_ data: BatteryData) {
        let before = socHistory
        socHistory.record(percent: data.percent,
                          cycleCount: data.cycleCount,
                          temperature: data.temperatureCelsius,
                          isCharging: data.isCharging,
                          isFullyCharged: data.isFullyCharged,
                          isOnAC: data.isOnAC)
        if socHistory != before { saveSOCHistory() }
    }

    /// 洞察是纯计算，但没必要在同一批硬件值上反复运行。
    /// 进程列表更新时，ProcessMonitorService 会单独触发一次。
    ///
    /// 语言变化也必须立即重算：InsightEngine 里的 headline / 各项 detail / note 是
    /// 在 body 之外算好存进结构体的本地化字符串，Observation 追踪不到它们。若不在
    /// 这里比对语言，切换语言后这些句子会残留旧语言直到下次 30 秒周期 —— 实测出现过
    /// 日语界面里夹一句中文诊断。
    /// （更彻底的做法是让 model 只存 key+参数、由 View 求值，但那要改 6 个字段和
    ///   所有构造点；这里比对语言能把不一致窗口压到 0，代价小得多。）
    private func refreshInsightIfNeeded(_ data: BatteryData, force: Bool = false) {
        let lang = L10n.shared.effectiveCode
        let languageChanged = lang != lastInsightLanguage
        if !force, !languageChanged, let last = lastInsightRefresh,
           Date().timeIntervalSince(last) < insightRefreshInterval { return }
        lastInsightRefresh = Date()
        lastInsightLanguage = lang
        insight = InsightEngine.analyze(data: data,
                                        history: chargingHistory,
                                        processes: latestProcesses,
                                        socLog: socHistory)
    }

    /// 由 ContentView 在进程列表更新时调用，让耗电分析跟得上进程变化。
    func updateProcesses(_ processes: [ProcessPowerInfo]) {
        latestProcesses = processes
        refreshInsightIfNeeded(batteryData, force: true)
    }

    private func loadSOCHistory() {
        guard let d = try? Data(contentsOf: socHistoryURL),
              let h = try? JSONDecoder().decode(SOCHistory.self, from: d) else { return }
        socHistory = h
    }

    private func saveSOCHistory() {
        guard let d = try? JSONEncoder().encode(socHistory) else { return }
        try? d.write(to: socHistoryURL, options: .atomic)
    }

    // MARK: - System Runtime History

    private func recordRuntimeSample(_ data: BatteryData) {
        guard !data.isOnAC, let minutes = data.timeRemainingMinutes else { return }
        let sample = RuntimeSample(timestamp: data.lastUpdated,
                                   minutesRemaining: minutes,
                                   percent: data.percent)
        guard RuntimeSample.shouldAppend(sample, after: runtimeSamples.last) else { return }

        runtimeSamples.append(sample)
        if runtimeSamples.count > maxRuntimeSamples {
            runtimeSamples.removeFirst(runtimeSamples.count - maxRuntimeSamples)
        }
        runtimeHistoryDirty = true
        saveRuntimeHistoryIfNeeded()
    }

    private func loadRuntimeHistory() {
        guard let data = try? Data(contentsOf: runtimeHistoryURL),
              let decoded = try? JSONDecoder().decode([RuntimeSample].self, from: data) else {
            runtimeSamples = []
            return
        }
        runtimeSamples = Array(decoded
            .filter { RuntimeSample.isValid(minutes: $0.minutesRemaining) }
            .sorted { $0.timestamp < $1.timestamp }
            .suffix(maxRuntimeSamples))
        runtimeHistoryDirty = false
        lastRuntimeHistorySave = (try? FileManager.default.attributesOfItem(atPath: runtimeHistoryURL.path)[.modificationDate]) as? Date
    }

    static func shouldPersistRuntimeHistory(
        dirty: Bool,
        lastSaved: Date?,
        now: Date,
        force: Bool = false
    ) -> Bool {
        guard dirty else { return false }
        guard !force else { return true }
        guard let lastSaved else { return true }
        return now.timeIntervalSince(lastSaved) >= runtimePersistenceInterval
    }

    private func saveRuntimeHistoryIfNeeded(force: Bool = false, now: Date = Date()) {
        guard Self.shouldPersistRuntimeHistory(
            dirty: runtimeHistoryDirty,
            lastSaved: lastRuntimeHistorySave,
            now: now,
            force: force
        ) else { return }
        guard let data = try? JSONEncoder().encode(runtimeSamples) else { return }
        do {
            try data.write(to: runtimeHistoryURL, options: .atomic)
            runtimeHistoryDirty = false
            lastRuntimeHistorySave = now
        } catch {
            // Preserve the dirty flag so the next scheduled or terminal flush
            // can retry instead of silently losing the pending samples.
        }
    }

    private func flushPersistentState() {
        saveCachedHistory(chargingHistory)
        saveActiveChargingSession(force: true)
        saveRuntimeHistoryIfNeeded(force: true)
        saveRealtimeHistoryIfNeeded(force: true)
        saveTelemetryArchiveIfNeeded(force: true)
    }

    // MARK: - Rolling Realtime History

    /// Restore only physically valid samples from the trailing 24-hour window.
    /// A small future tolerance accepts the next poll across a clock adjustment,
    /// while rejecting corrupted timestamps far ahead of the current time.
    static func retainedRealtimeSamples(
        _ samples: [RealtimeDataPoint],
        now: Date
    ) -> [RealtimeDataPoint] {
        let start = now.addingTimeInterval(-24 * 60 * 60)
        let end = now.addingTimeInterval(liveRefreshInterval)
        return Array(samples.filter {
            $0.timestamp >= start && $0.timestamp <= end
                && $0.voltage.isFinite
                && $0.amperage.isFinite
                && $0.power.isFinite
                && $0.temperature.isFinite
        }
        .sorted { $0.timestamp < $1.timestamp }
        .suffix(maxRealtimePoints))
    }

    private func loadRealtimeHistory(now: Date = Date()) {
        guard let data = try? Data(contentsOf: realtimeHistoryURL),
              let decoded = try? JSONDecoder().decode([RealtimeDataPoint].self, from: data) else {
            realtimeData = []
            realtimeHistoryDirty = false
            return
        }
        realtimeData = Self.retainedRealtimeSamples(decoded, now: now)
        realtimeHistoryDirty = false
        lastRealtimeHistorySave = (try? FileManager.default.attributesOfItem(atPath: realtimeHistoryURL.path)[.modificationDate]) as? Date
    }

    /// The ten-second sampler stays memory-only during normal operation. Write
    /// once on pause or normal termination so a restart can still show the last
    /// 24 hours without turning a battery monitor into a disk-write workload.
    private func saveRealtimeHistoryIfNeeded(force: Bool = false, now: Date = Date()) {
        guard Self.shouldPersistRuntimeHistory(
            dirty: realtimeHistoryDirty,
            lastSaved: lastRealtimeHistorySave,
            now: now,
            force: force
        ) else { return }
        let retained = Self.retainedRealtimeSamples(realtimeData, now: now)
        guard let data = try? JSONEncoder().encode(retained) else { return }
        do {
            try data.write(to: realtimeHistoryURL, options: .atomic)
            realtimeData = retained
            realtimeHistoryDirty = false
            lastRealtimeHistorySave = now
        } catch {
            // Keep dirty so a later pause/termination can retry.
        }
    }

    // MARK: - Permanent Three-Minute Telemetry Archive

    private static func telemetryDayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func telemetryArchiveURL(dayKey: String) -> URL {
        telemetryArchiveDirectory.appendingPathComponent("\(dayKey).json")
    }

    private func recordTelemetryArchive(_ point: RealtimeDataPoint) {
        archivedRealtimeData = TelemetryHistoryArchive.appending(point, to: archivedRealtimeData)
        archivedRealtimeData = TelemetryHistoryArchive.retainedForCharts(
            archivedRealtimeData,
            now: point.timestamp
        )
        telemetryArchiveDirtyDay = Self.telemetryDayKey(point.timestamp)
    }

    private func refreshDischargeRateIfNeeded(_ data: BatteryData, force: Bool = false) {
        let rawCapacity = data.hardwareDetail.presentRawFields.contains("AppleRawCurrentCapacity")
            ? data.hardwareDetail.appleRawCurrentCapacity
            : nil
        let fullCapacity = data.hardwareDetail.presentRawFields.contains("AppleRawMaxCapacity")
            ? data.hardwareDetail.appleRawMaxCapacity
            : 0
        let batteryWatts = DashboardMetricSnapshot(data: data, realtimeData: []).batteryPowerWatts ?? 0
        let direction: Int
        if batteryWatts <= -DashboardMetricSnapshot.chargeDirectionDeadBandWatts {
            direction = -1
        } else if batteryWatts >= DashboardMetricSnapshot.chargeDirectionDeadBandWatts {
            direction = 1
        } else {
            direction = 0
        }
        // UpdateTime is the real gauge clock. Machines that do not publish it use
        // a fixed minute boundary so the fallback still avoids six identical
        // rebuilds per minute.
        let refreshStamp = data.hardwareDetail.gaugeUpdateTime ?? Date(
            timeIntervalSince1970: floor(data.lastUpdated.timeIntervalSince1970 / 60) * 60
        )
        let observationWasInterrupted = BatteryDischargeRate.observationWasInterrupted(
            previous: lastDischargeRateObservationTimestamp,
            current: data.lastUpdated
        )
        // Always advance this clock, even if no gauge value changed. A wake after
        // sleep must invalidate the old measured result before the normal gauge
        // cadence eventually publishes another capacity value.
        lastDischargeRateObservationTimestamp = data.lastUpdated
        let changed = refreshStamp != lastDischargeRateRefreshStamp
            || rawCapacity != lastDischargeRateCapacity
            || fullCapacity != lastDischargeRateFullCapacity
            || data.isOnAC != lastDischargeRateConnectionState
            || direction != lastDischargeRateDirection
            || observationWasInterrupted
        guard force || changed else { return }

        lastDischargeRateRefreshStamp = refreshStamp
        lastDischargeRateCapacity = rawCapacity
        lastDischargeRateFullCapacity = fullCapacity
        lastDischargeRateConnectionState = data.isOnAC
        lastDischargeRateDirection = direction

        let historySource = TelemetryHistoryArchive.mergedHistory(
            archive: archivedRealtimeData,
            raw: realtimeData
        )
        dischargeRateHistory = BatteryDischargeRate.history(
            samples: historySource,
            fullChargeCapacity: fullCapacity
        )
        // The current verdict needs only the longest accepted window plus a small
        // endpoint margin, not the complete 24-hour buffer.
        let livePointCount = Int(BatteryDischargeRate.maximumWindowSeconds / Self.liveRefreshInterval) + 3
        dischargeRateState = BatteryDischargeRate.resolve(
            data: data,
            samples: Array(realtimeData.suffix(livePointCount)),
            now: data.lastUpdated
        )
    }

    private func refreshSystemLoadAveragesIfNeeded(_ data: BatteryData, force: Bool = false) {
        let detail = data.hardwareDetail
        let accumulated = detail.presentRawFields.contains(SystemLoadAverage.accumulatedFieldPath)
            ? detail.accumulatedSystemLoad
            : nil
        let count = detail.presentRawFields.contains(SystemLoadAverage.countFieldPath)
            ? detail.systemLoadAccumulatorCount
            : nil
        let observationWasInterrupted = BatteryDischargeRate.observationWasInterrupted(
            previous: lastSystemLoadAverageObservationTimestamp,
            current: data.lastUpdated
        )
        // Advance unconditionally: a wake must be able to invalidate a window
        // whose two endpoints now straddle the sleep.
        lastSystemLoadAverageObservationTimestamp = data.lastUpdated
        let changed = accumulated != lastSystemLoadAverageAccumulated
            || count != lastSystemLoadAverageCount
            || observationWasInterrupted
        guard force || changed else { return }

        lastSystemLoadAverageAccumulated = accumulated
        lastSystemLoadAverageCount = count

        let longestWindow = SystemLoadAverageWindow.allCases
            .map(\.maximumSeconds)
            .max() ?? SystemLoadAverageWindow.thirtyMinutes.maximumSeconds
        // The longest accepted window plus an endpoint margin is enough for the
        // live verdict; the raw buffer already covers 24 hours for the trends.
        let livePointCount = Int(longestWindow / Self.liveRefreshInterval) + 3
        systemLoadAverages = SystemLoadAverage.resolve(
            data: data,
            samples: Array(realtimeData.suffix(livePointCount)),
            historySamples: TelemetryHistoryArchive.mergedHistory(
                archive: archivedRealtimeData,
                raw: realtimeData
            ),
            now: data.lastUpdated
        )
    }

    private func loadTelemetryArchive(now: Date = Date()) {
        let manager = FileManager.default
        try? manager.createDirectory(at: telemetryArchiveDirectory, withIntermediateDirectories: true)
        let calendar = Calendar.current
        let dates = [now, now.addingTimeInterval(-24 * 60 * 60), now.addingTimeInterval(-48 * 60 * 60)]
        let dayKeys = Set(dates.map { Self.telemetryDayKey($0, calendar: calendar) })
        var loaded: [RealtimeDataPoint] = []
        var newestModification: Date?
        for dayKey in dayKeys {
            let url = telemetryArchiveURL(dayKey: dayKey)
            if let data = try? Data(contentsOf: url),
               let points = try? JSONDecoder().decode([RealtimeDataPoint].self, from: data) {
                loaded.append(contentsOf: points)
            }
            if let modified = (try? manager.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date,
               newestModification == nil || modified > newestModification! {
                newestModification = modified
            }
        }
        let unique = Dictionary(grouping: loaded, by: \.timestamp).compactMap { $0.value.last }
        archivedRealtimeData = TelemetryHistoryArchive.retainedForCharts(unique, now: now)
        telemetryArchiveDirtyDay = nil
        lastTelemetryArchiveSave = newestModification
    }

    private func saveTelemetryArchiveIfNeeded(force: Bool = false, now: Date = Date()) {
        guard let dirtyDay = telemetryArchiveDirtyDay,
              Self.shouldPersistRuntimeHistory(
                dirty: true,
                lastSaved: lastTelemetryArchiveSave,
                now: now,
                force: force
              ) else { return }
        let points = archivedRealtimeData.filter { Self.telemetryDayKey($0.timestamp) == dirtyDay }
        guard !points.isEmpty, let encoded = try? JSONEncoder().encode(points) else { return }
        do {
            try FileManager.default.createDirectory(at: telemetryArchiveDirectory, withIntermediateDirectories: true)
            try encoded.write(to: telemetryArchiveURL(dayKey: dirtyDay), options: .atomic)
            telemetryArchiveDirtyDay = nil
            lastTelemetryArchiveSave = now
        } catch {
            // Keep the dirty day so the next five-minute or terminal flush retries.
        }
    }

    // MARK: - IOKit Battery Properties

    private func getBatteryProperties() -> [String: Any]? { Self.readRegistry() }

    /// 读 AppleSmartBattery 的全部属性。不依赖实例状态，抽成 static 便于测试与探针复用。
    static func readRegistry() -> [String: Any]? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        var properties: Unmanaged<CFMutableDictionary>?
        let result = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        guard result == KERN_SUCCESS, let props = properties?.takeRetainedValue() as NSDictionary? else {
            return nil
        }
        return props as? [String: Any]
    }

    // MARK: - IOPowerSources Fallback

    private func fetchFromIOPowerSources(_ data: inout BatteryData) -> Bool? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]

        for source in sources {
            if let desc = IOPSGetPowerSourceDescription(info, source).takeUnretainedValue() as? [String: Any] {
                if let level = desc[kIOPSCurrentCapacityKey] as? Int {
                    data.percent = level
                }
                if let isCharging = desc[kIOPSIsChargingKey] as? Bool {
                    data.isCharging = isCharging
                }
                if let isPresent = desc[kIOPSIsPresentKey] as? Bool, isPresent {
                    break
                }
            }
        }

        // Power source type (AC or Battery)
        if let psType = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? {
            data.isOnAC = (psType == kIOPSACPowerValue)
            return data.isOnAC
        }
        return nil
    }

    // MARK: - Charge Rate

    private func calculateChargeRate(_ data: inout BatteryData) {
        let now = Date()
        guard data.isOnAC else {
            data.chargeRatePerHour = 0
            lastKnownPercent = data.percent
            lastKnownPercentTime = now
            return
        }
        if let lastPct = lastKnownPercent, let lastTime = lastKnownPercentTime {
            let elapsed = now.timeIntervalSince(lastTime)
            if elapsed > 30 && data.percent != lastPct {
                let pctChange = data.percent - lastPct
                let hours = elapsed / 3600.0
                if hours > 0 && pctChange > 0 {
                    data.chargeRatePerHour = Double(pctChange) / hours
                }
            }
        }
        if data.percent != lastKnownPercent {
            lastKnownPercent = data.percent
            lastKnownPercentTime = now
        }
    }

    // MARK: - Self-Recording Charging History

    private func recordChargingSession(_ data: BatteryData) {
        let snapshot = DashboardMetricSnapshot(data: data, realtimeData: realtimeData)
        let rawCapacity = data.hardwareDetail.presentRawFields.contains("AppleRawCurrentCapacity")
            ? data.hardwareDetail.appleRawCurrentCapacity
            : nil
        let observation = ChargingObservation(
            timestamp: data.lastUpdated,
            isOnAC: data.isOnAC,
            isEffectivelyCharging: snapshot.isEffectivelyCharging,
            percent: data.percent,
            rawCapacityMah: rawCapacity,
            rawMaxCapacityMah: data.hardwareDetail.presentRawFields.contains("AppleRawMaxCapacity")
                ? data.hardwareDetail.appleRawMaxCapacity : nil,
            gaugeUpdateTime: data.hardwareDetail.gaugeUpdateTime,
            hasPositiveChargeEvidence: snapshot.isEffectivelyCharging
                || (data.powerAssessment?.batteryFlow.observedPowerWatts ?? 0) > DashboardMetricSnapshot.chargeDirectionDeadBandWatts
        )

        let previouslyHadSession = chargingSessionTracker.hasSession
        let completed = chargingSessionTracker.record(observation)
        if let completed {
            chargingHistory.insert(completed, at: 0)
            chargingHistory = Array(chargingHistory
                .sorted { $0.startAt > $1.startAt }
                .prefix(50))
            saveCachedHistory(chargingHistory)
        }
        activeChargingSession = chargingSessionTracker.progress
        saveActiveChargingSession(
            force: completed != nil || previouslyHadSession != chargingSessionTracker.hasSession,
            now: observation.timestamp
        )
    }

    // MARK: - Cache

    private func loadCachedHistory() {
        guard let data = try? Data(contentsOf: historyCacheURL) else { return }
        do {
            let sessions = try JSONDecoder().decode([ChargingSession].self, from: data)
            self.chargingHistory = Array(sessions
                .sorted { $0.startAt > $1.startAt }
                .prefix(50))
        } catch {
            NSLog("BatteryMonitor: failed to decode charge history: %@", error.localizedDescription)
            return
        }
        self.lastHistoryUpdate = try? FileManager.default.attributesOfItem(atPath: historyCacheURL.path)[.modificationDate] as? Date
    }

    private func saveCachedHistory(_ sessions: [ChargingSession]) {
        do {
            let data = try JSONEncoder().encode(Array(sessions.prefix(50)))
            try data.write(to: historyCacheURL, options: .atomic)
            lastHistoryUpdate = Date()
        } catch {
            NSLog("BatteryMonitor: failed to persist charge history: %@", error.localizedDescription)
        }
    }

    private func loadActiveChargingSession() {
        guard let data = try? Data(contentsOf: activeChargingSessionURL) else { return }
        do {
            chargingSessionTracker = try JSONDecoder().decode(ChargingSessionTracker.self, from: data)
            activeChargingSession = chargingSessionTracker.progress
            lastActiveChargingSessionSave = try? FileManager.default
                .attributesOfItem(atPath: activeChargingSessionURL.path)[.modificationDate] as? Date
        } catch {
            NSLog("BatteryMonitor: failed to decode active charge session: %@", error.localizedDescription)
        }
    }

    private func saveActiveChargingSession(force: Bool = false, now: Date = Date()) {
        guard force || chargingSessionTracker.hasSession else { return }
        if !force, let lastActiveChargingSessionSave,
           now.timeIntervalSince(lastActiveChargingSessionSave)
            < Self.activeChargingSessionPersistenceInterval {
            return
        }
        do {
            let data = try JSONEncoder().encode(chargingSessionTracker)
            try data.write(to: activeChargingSessionURL, options: .atomic)
            lastActiveChargingSessionSave = now
        } catch {
            NSLog("BatteryMonitor: failed to persist active charge session: %@", error.localizedDescription)
        }
    }
}
