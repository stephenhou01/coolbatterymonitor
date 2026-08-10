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

    private var timer: Timer?
    private var terminationObserver: NSObjectProtocol?
    /// Retains per-signal change times across ten-second polls. Recreating this
    /// inside `fetchData` would collapse every source back to the same poll time
    /// and make the freshness arbitration meaningless.
    private var powerConnectionResolver = PowerConnectionResolver()
    /// Live power and process context refresh every ten seconds. Remaining-time
    /// history still applies RuntimeSample's 56-second de-duplication gate, so a
    /// faster UI poll never inflates the system-estimate sample count.
    static let liveRefreshInterval: TimeInterval = 10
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
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    func startMonitoring() {
        timer?.invalidate()
        loadCachedHistory()
        loadActiveChargingSession()
        loadSOCHistory()
        loadRuntimeHistory()
        loadRealtimeHistory()
        loadTelemetryArchive()
        fetchData()
        guard isLiveRefreshEnabled else { return }
        scheduleTimer()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: refreshInterval, repeats: true) { [weak self] _ in
            self?.fetchData()
        }
        // Give macOS room to coalesce this wake-up with process sampling and
        // other system maintenance without changing the visible 10-second rate.
        t.tolerance = min(1.5, refreshInterval * 0.15)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        flushPersistentState()
    }

    func setLiveRefreshEnabled(_ enabled: Bool) {
        guard enabled != isLiveRefreshEnabled else { return }
        isLiveRefreshEnabled = enabled
        if enabled {
            fetchData()
            scheduleTimer()
        } else {
            stopMonitoring()
        }
    }

    /// Manual refresh remains available while automatic refresh is paused.
    func refreshNow() { fetchData() }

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

    private func fetchData() {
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
            data.hardwareDetail = Self.parseHardwareDetail(info, fallbackCycleCount: data.cycleCount,
                                                           previous: data.hardwareDetail)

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

        let rawBatteryCurrent: Int? = {
            if data.hardwareDetail.presentRawFields.contains("InstantAmperage") {
                return data.hardwareDetail.instantAmperage
            }
            if data.hardwareDetail.presentRawFields.contains("Amperage") {
                return data.hardwareDetail.smoothedAmperage
            }
            return data.amperage == 0 ? nil : data.amperage
        }()
        let batteryVoltage = data.hardwareDetail.packVoltage > 0
            ? Double(data.hardwareDetail.packVoltage) / 1000.0
            : data.voltage
        let rawBatteryPower = rawBatteryCurrent.flatMap { milliamps -> Double? in
            let watts = Double(milliamps) / 1000.0 * batteryVoltage
            return watts.isFinite && batteryVoltage > 0 ? watts : nil
        }
        let connection = powerConnectionResolver.resolve(PowerConnectionInput(
            externalConnected: rawExternalConnected,
            systemPowerInMilliwatts: data.hardwareDetail.presentRawFields.contains(
                "PowerTelemetryData.SystemPowerIn"
            ) ? data.hardwareDetail.systemPowerIn : nil,
            systemPowerInAccumulatorCount: data.hardwareDetail.systemPowerInAccumulatorCount,
            batteryPowerWatts: rawBatteryPower,
            gaugeUpdateTime: data.hardwareDetail.gaugeUpdateTime,
            polledAt: data.lastUpdated
        ))
        data.powerConnectionResolution = connection
        data.isOnAC = connection.state == .connected
        // Rating is identity metadata, not a connection fallback. Clearing the
        // product value on disconnect/unknown prevents a previous adapter from
        // being relabelled as the next one; raw hardware detail remains untouched.
        if connection.state != .connected { data.chargerWattage = 0 }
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

        // Self-record charging sessions from the same effective verdict used by
        // the charging-power and speed surfaces.
        recordChargingSession(data)

        // Add real-time data point
        let pointSnapshot = DashboardMetricSnapshot(data: data, realtimeData: [])
        let dataPoint = RealtimeDataPoint(
            timestamp: data.lastUpdated,
            voltage: data.voltage,
            amperage: Double(data.amperage),
            power: data.currentPowerWatts,
            temperature: data.temperatureCelsius,
            percent: data.percent,
            inputPower: data.hardwareDetail.systemPowerIn > 0
                ? Double(data.hardwareDetail.systemPowerIn) / 1000.0
                : nil,
            adapterVoltage: data.hardwareDetail.adapterVoltage > 0
                ? Double(data.hardwareDetail.adapterVoltage) / 1000.0
                : nil,
            adapterCurrent: data.hardwareDetail.adapterCurrent > 0
                ? Double(data.hardwareDetail.adapterCurrent) / 1000.0
                : nil,
            isOnAC: data.isOnAC,
            rawCurrentCapacity: data.hardwareDetail.presentRawFields.contains("AppleRawCurrentCapacity")
                ? data.hardwareDetail.appleRawCurrentCapacity
                : nil,
            adapterRatedPower: data.chargerWattage > 0 ? Double(data.chargerWattage) : nil,
            adapterDescription: data.hardwareDetail.adapterDescription.isEmpty
                ? nil
                : data.hardwareDetail.adapterDescription,
            adapterOutputPower: pointSnapshot.adapterOutputPowerWatts,
            chargingPower: pointSnapshot.batteryChargingPowerWatts,
            cycleCount: data.cycleCount,
            healthPercent: pointSnapshot.healthPercent
        )

        self.batteryData = data
        self.systemDataSnapshot = SystemDataCollector.collect(registry: batteryInfo)
        self.realtimeData.append(dataPoint)
        if self.realtimeData.count > Self.maxRealtimePoints {
            self.realtimeData.removeFirst(self.realtimeData.count - Self.maxRealtimePoints)
        }
        self.realtimeHistoryDirty = true
        recordTelemetryArchive(dataPoint)
        saveRealtimeHistoryIfNeeded()
        saveTelemetryArchiveIfNeeded()
        // Needs the freshly appended sample, so it runs after the buffer update.
        self.chargeSpeed = ChargeSpeedEstimate.resolve(data: data,
                                                      samples: self.realtimeData,
                                                      now: data.lastUpdated)
        refreshDischargeRateIfNeeded(data)

        recordRuntimeSample(data)
        recordSOCSnapshot(data)
        refreshInsightIfNeeded(data)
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
            rawCapacityMah: rawCapacity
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
