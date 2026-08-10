import Foundation

// MARK: - Battery Condition Enum

enum BatteryCondition: String, Codable {
    case normal
    case replaceSoon
    case replaceNow

    var localizedDescription: String {
        switch self {
        case .normal: return L("condition.normal")
        case .replaceSoon: return L("condition.replace_soon")
        case .replaceNow: return L("condition.replace_now")
        }
    }
}

// MARK: - Usage Level Enum (for charging history notes)

enum UsageLevel: String, Codable {
    case heavy
    case moderate
    case light
    case idle

    var localizedDescription: String {
        switch self {
        case .heavy: return L("usage.heavy")
        case .moderate: return L("usage.moderate")
        case .light: return L("usage.light")
        case .idle: return L("usage.idle")
        }
    }

    static func from(ratePerHour: Double) -> UsageLevel {
        if ratePerHour < 20 { return .heavy }
        else if ratePerHour < 35 { return .moderate }
        else if ratePerHour < 50 { return .light }
        else { return .idle }
    }
}

// MARK: - Battery Data

struct BatteryData: Equatable {
    var percent: Int = 0
    var isCharging: Bool = false
    var isOnAC: Bool = false
    /// Stateful product verdict built from connection, input-power and battery-
    /// current evidence. nil keeps hand-built fixtures source-compatible; the
    /// live service sets it after its first complete registry read.
    var powerConnectionResolution: PowerConnectionResolution? = nil
    /// 分钟数；nil = 系统尚在测算。存数字而不是本地化字符串 —— model 层不碰译文，
    /// 否则切换语言后已有实例不会更新（Observation 追踪不到 body 之外的 L() 调用）。
    var timeRemainingMinutes: Int? = nil
    var amperage: Int = 0       // mA, signed
    var voltage: Double = 0     // V
    var currentPowerWatts: Double = 0
    var chargerWattage: Int = 0   // 0 = no adapter
    var cycleCount: Int = 0
    var maxCapacityPercent: Int = 100
    var condition: BatteryCondition = .normal
    var temperatureCelsius: Double = 0
    var designCapacity: Int = 0  // mAh
    var maxCapacity: Int = 0     // mAh
    var isFullyCharged: Bool = false
    var chargeRatePerHour: Double = 0
    var batteryModel: String = ""
    var firmwareVersion: String = ""
    var lastUpdated: Date = Date()
    /// `hw.model`，例如 Mac16,12；用于匹配Apple公开的设计能量与续航规格。
    var modelIdentifier: String = ""
    /// IOKit 原始硬件数据。有完整默认值，缺字段时各处按 0/空数组优雅降级。
    var hardwareDetail = BatteryHardwareDetail()

    var modelSpecification: BatteryModelSpecification? {
        BatteryModelSpecification.lookup(modelIdentifier: modelIdentifier)
    }

    /// 与主界面统一的系统口径健康度。无法取得预留容量时退回裸容量比例。
    var systemHealthPercent: Double? {
        hardwareDetail.systemHealthPercent
    }

    /// 产品统一健康度口径，单位为百分比。
    var systemHealth: Double? { systemHealthPercent }

    /// 这块电池目前充满时可提供的能量。统一用机型额定Wh缩放，避免用满电瞬时
    /// 高电压乘mAh而高估整段放电能量。
    var currentFullEnergyWh: Double? {
        guard let spec = modelSpecification,
              hardwareDetail.designCapacity > 0,
              hardwareDetail.appleRawMaxCapacity > 0 else { return nil }
        return spec.designEnergyWh
            * Double(hardwareDetail.appleRawMaxCapacity)
            / Double(hardwareDetail.designCapacity)
    }

    /// 当前真正剩余的能量；当前mAh最多按FCC封顶。
    var remainingEnergyWh: Double? {
        guard let spec = modelSpecification,
              hardwareDetail.designCapacity > 0,
              hardwareDetail.presentRawFields.contains("AppleRawCurrentCapacity"),
              hardwareDetail.appleRawCurrentCapacity >= 0,
              hardwareDetail.appleRawMaxCapacity > 0 else { return nil }
        let current = min(hardwareDetail.appleRawCurrentCapacity,
                          hardwareDetail.appleRawMaxCapacity)
        return spec.designEnergyWh * Double(current) / Double(hardwareDetail.designCapacity)
    }

    /// 插电时也可展示的“按当前电脑状态拔电预计”；这是推导值，不是系统剩余时间。
    var unplugEstimateMinutes: Int? {
        guard let energy = remainingEnergyWh, currentPowerWatts > 0.5 else { return nil }
        let minutes = max(0, Int((energy / currentPowerWatts * 60).rounded()))
        return RuntimeSample.isValid(minutes: minutes) ? minutes : nil
    }

    /// Apple官方网页续航隐含的平均测试功耗。
    var officialImpliedPowerWatts: Double? {
        guard let spec = modelSpecification, spec.officialWebHours > 0 else { return nil }
        return spec.designEnergyWh / spec.officialWebHours
    }

    /// 与产品指标命名一致；单位为 W。
    var officialImpliedPower: Double? { officialImpliedPowerWatts }

    /// 当前电池容量若回到Apple网页测试负载，大约可使用多久。
    var sameLoadRuntimeHours: Double? {
        guard let energy = currentFullEnergyWh,
              let power = officialImpliedPowerWatts,
              power > 0 else { return nil }
        return energy / power
    }

    /// 与产品指标命名一致；单位为小时。
    var sameLoadRuntime: Double? { sameLoadRuntimeHours }

    var averageTelemetryPowerWatts: Double? {
        hardwareDetail.averageTelemetryPowerWatts
    }

    /// 与产品指标命名一致；单位为 W。
    var averageTelemetryPower: Double? { averageTelemetryPowerWatts }
}

enum ChargingSessionCoverage: String, Codable, Equatable {
    case complete
    case partial
}

enum ChargingSessionEndReason: String, Codable, Equatable {
    case stopped
    case disconnected
    case observationGap
    case legacy
}

/// One measured interval during which charge was actually entering the pack.
/// Pauses shorter than the recorder's merge window stay inside one logical
/// session, but `activeDurationSeconds` excludes those paused seconds.
struct ChargingSession: Identifiable, Equatable, Codable {
    let startAt: Date
    let endAt: Date
    let startPercent: Int
    let endPercent: Int
    let activeDurationSeconds: TimeInterval
    let startCapacityMah: Int?
    let endCapacityMah: Int?
    let capacityGainMah: Int?
    let coverage: ChargingSessionCoverage
    let endReason: ChargingSessionEndReason
    let note: UsageLevel

    var id: String { Self.identifierFormatter.string(from: startAt) }
    var recoveredPercent: Int { max(0, endPercent - startPercent) }
    var durationMinutes: Int { max(0, Int((activeDurationSeconds / 60).rounded())) }
    var ratePerHour: Double {
        guard activeDurationSeconds > 0 else { return 0 }
        return Double(recoveredPercent) / (activeDurationSeconds / 3600)
    }
    var date: String { Self.dayFormatter.string(from: startAt) }
    var startTime: String { Self.timeFormatter.string(from: startAt) }
    var endTime: String { Self.timeFormatter.string(from: endAt) }

    func averageGainPercent(overMinutes minutes: Double) -> Double {
        guard minutes > 0, activeDurationSeconds > 0 else { return 0 }
        return Double(recoveredPercent) / (activeDurationSeconds / 60) * minutes
    }

    init(
        startAt: Date,
        endAt: Date,
        startPercent: Int,
        endPercent: Int,
        activeDurationSeconds: TimeInterval,
        startCapacityMah: Int?,
        endCapacityMah: Int?,
        capacityGainMah: Int? = nil,
        coverage: ChargingSessionCoverage = .complete,
        endReason: ChargingSessionEndReason = .stopped,
        note: UsageLevel? = nil
    ) {
        self.startAt = startAt
        self.endAt = max(endAt, startAt)
        self.startPercent = startPercent
        self.endPercent = endPercent
        self.activeDurationSeconds = max(0, activeDurationSeconds)
        self.startCapacityMah = startCapacityMah
        self.endCapacityMah = endCapacityMah
        if let capacityGainMah {
            self.capacityGainMah = max(0, capacityGainMah)
        } else if let startCapacityMah, let endCapacityMah, endCapacityMah >= startCapacityMah {
            self.capacityGainMah = endCapacityMah - startCapacityMah
        } else {
            self.capacityGainMah = nil
        }
        self.coverage = coverage
        self.endReason = endReason
        let calculatedRate = self.activeDurationSeconds > 0
            ? Double(max(0, endPercent - startPercent)) / (self.activeDurationSeconds / 3600)
            : 0
        self.note = note ?? UsageLevel.from(ratePerHour: calculatedRate)
    }

    /// Source-compatible initializer for fixtures and callers that still use
    /// the old human-readable cache shape.
    init(
        date: String,
        startTime: String,
        endTime: String = "",
        startPercent: Int,
        endPercent: Int,
        durationMinutes: Int,
        ratePerHour: Double,
        note: UsageLevel = .moderate
    ) {
        let start = Self.legacyDate(date: date, time: startTime) ?? .distantPast
        var end = Self.legacyDate(date: date, time: endTime)
            ?? start.addingTimeInterval(TimeInterval(max(0, durationMinutes) * 60))
        if end < start { end = Calendar.current.date(byAdding: .day, value: 1, to: end) ?? start }
        self.init(
            startAt: start,
            endAt: end,
            startPercent: startPercent,
            endPercent: endPercent,
            activeDurationSeconds: TimeInterval(max(0, durationMinutes) * 60),
            startCapacityMah: nil,
            endCapacityMah: nil,
            coverage: .complete,
            endReason: .legacy,
            note: note
        )
    }

    private enum CodingKeys: String, CodingKey {
        case startAt, endAt, startPercent, endPercent, activeDurationSeconds
        case startCapacityMah, endCapacityMah, capacityGainMah, coverage, endReason, note
        // Legacy cache keys retained on encode so the file remains inspectable.
        case date, startTime, endTime, durationMinutes, ratePerHour
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedStartPercent = try container.decode(Int.self, forKey: .startPercent)
        let decodedEndPercent = try container.decode(Int.self, forKey: .endPercent)
        let decodedStart: Date
        let decodedEnd: Date
        let decodedDuration: TimeInterval

        if let start = try container.decodeIfPresent(Date.self, forKey: .startAt) {
            decodedStart = start
            decodedEnd = try container.decodeIfPresent(Date.self, forKey: .endAt) ?? start
            decodedDuration = try container.decodeIfPresent(TimeInterval.self, forKey: .activeDurationSeconds)
                ?? max(0, decodedEnd.timeIntervalSince(start))
        } else {
            let day = try container.decode(String.self, forKey: .date)
            let startText = try container.decode(String.self, forKey: .startTime)
            let endText = try container.decodeIfPresent(String.self, forKey: .endTime) ?? ""
            let minutes = try container.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
            decodedStart = Self.legacyDate(date: day, time: startText) ?? .distantPast
            var legacyEnd = Self.legacyDate(date: day, time: endText)
                ?? decodedStart.addingTimeInterval(TimeInterval(max(0, minutes) * 60))
            if legacyEnd < decodedStart {
                legacyEnd = Calendar.current.date(byAdding: .day, value: 1, to: legacyEnd) ?? decodedStart
            }
            decodedEnd = legacyEnd
            decodedDuration = TimeInterval(max(0, minutes) * 60)
        }

        let legacyRate = try container.decodeIfPresent(Double.self, forKey: .ratePerHour) ?? 0
        let decodedNote: UsageLevel
        if let level = try? container.decode(UsageLevel.self, forKey: .note) {
            decodedNote = level
        } else if let string = try? container.decode(String.self, forKey: .note) {
            switch string {
            case "重度使用", "heavy": decodedNote = .heavy
            case "中度使用", "moderate": decodedNote = .moderate
            case "轻度使用", "light": decodedNote = .light
            case "息屏/空闲", "idle": decodedNote = .idle
            default: decodedNote = UsageLevel.from(ratePerHour: legacyRate)
            }
        } else {
            decodedNote = UsageLevel.from(ratePerHour: legacyRate)
        }

        self.init(
            startAt: decodedStart,
            endAt: decodedEnd,
            startPercent: decodedStartPercent,
            endPercent: decodedEndPercent,
            activeDurationSeconds: decodedDuration,
            startCapacityMah: try container.decodeIfPresent(Int.self, forKey: .startCapacityMah),
            endCapacityMah: try container.decodeIfPresent(Int.self, forKey: .endCapacityMah),
            capacityGainMah: try container.decodeIfPresent(Int.self, forKey: .capacityGainMah),
            coverage: try container.decodeIfPresent(ChargingSessionCoverage.self, forKey: .coverage) ?? .complete,
            endReason: try container.decodeIfPresent(ChargingSessionEndReason.self, forKey: .endReason) ?? .legacy,
            note: decodedNote
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(startAt, forKey: .startAt)
        try container.encode(endAt, forKey: .endAt)
        try container.encode(startPercent, forKey: .startPercent)
        try container.encode(endPercent, forKey: .endPercent)
        try container.encode(activeDurationSeconds, forKey: .activeDurationSeconds)
        try container.encodeIfPresent(startCapacityMah, forKey: .startCapacityMah)
        try container.encodeIfPresent(endCapacityMah, forKey: .endCapacityMah)
        try container.encodeIfPresent(capacityGainMah, forKey: .capacityGainMah)
        try container.encode(coverage, forKey: .coverage)
        try container.encode(endReason, forKey: .endReason)
        try container.encode(note, forKey: .note)
        try container.encode(date, forKey: .date)
        try container.encode(startTime, forKey: .startTime)
        try container.encode(endTime, forKey: .endTime)
        try container.encode(durationMinutes, forKey: .durationMinutes)
        try container.encode(ratePerHour, forKey: .ratePerHour)
    }

    private static func legacyDate(date: String, time: String) -> Date? {
        guard !date.isEmpty, !time.isEmpty else { return nil }
        return legacyFormatter.date(from: "\(date) \(time)")
    }

    private static let legacyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
    private static let identifierFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}

struct ChargingSessionProgress: Equatable {
    let startAt: Date
    let currentAt: Date
    let startPercent: Int
    let currentPercent: Int
    let activeDurationSeconds: TimeInterval
    let startCapacityMah: Int?
    let currentCapacityMah: Int?

    var recoveredPercent: Int { max(0, currentPercent - startPercent) }
    var capacityGainMah: Int? {
        guard let startCapacityMah, let currentCapacityMah,
              currentCapacityMah >= startCapacityMah else { return nil }
        return currentCapacityMah - startCapacityMah
    }
}

struct ChargingObservation: Equatable {
    let timestamp: Date
    let isOnAC: Bool
    let isEffectivelyCharging: Bool
    let percent: Int
    let rawCapacityMah: Int?
}

/// Pure state machine owned by BatteryService. Keeping transitions here makes
/// pause merging, gap handling and cache restoration independently testable.
struct ChargingSessionTracker: Codable, Equatable {
    static let pauseMergeSeconds: TimeInterval = 3 * 60
    static let minimumSessionSeconds: TimeInterval = 2 * 60

    private(set) var startAt: Date?
    private(set) var lastObservationAt: Date?
    private(set) var lastActiveAt: Date?
    private(set) var startPercent = 0
    private(set) var latestPercent = 0
    private(set) var startCapacityMah: Int?
    private(set) var latestCapacityMah: Int?
    private(set) var activeDurationSeconds: TimeInterval = 0
    private(set) var wasActivelyCharging = false
    private(set) var pauseStartedAt: Date?

    var hasSession: Bool { startAt != nil }

    var progress: ChargingSessionProgress? {
        guard wasActivelyCharging, let startAt, let currentAt = lastActiveAt else { return nil }
        return ChargingSessionProgress(
            startAt: startAt,
            currentAt: currentAt,
            startPercent: startPercent,
            currentPercent: latestPercent,
            activeDurationSeconds: activeDurationSeconds,
            startCapacityMah: startCapacityMah,
            currentCapacityMah: latestCapacityMah
        )
    }

    mutating func record(_ observation: ChargingObservation) -> ChargingSession? {
        guard hasSession else {
            if observation.isEffectivelyCharging { begin(with: observation) }
            return nil
        }

        let gap = observation.timestamp.timeIntervalSince(lastObservationAt ?? observation.timestamp)
        if gap < 0 || gap > Self.pauseMergeSeconds {
            let completed = finish(coverage: .partial, reason: .observationGap)
            reset()
            if observation.isEffectivelyCharging { begin(with: observation) }
            return completed
        }

        if !observation.isOnAC {
            let completed = finish(coverage: .complete, reason: .disconnected)
            reset()
            return completed
        }

        if observation.isEffectivelyCharging,
           !wasActivelyCharging,
           let pauseStartedAt,
           observation.timestamp.timeIntervalSince(pauseStartedAt) > Self.pauseMergeSeconds {
            let completed = finish(coverage: .complete, reason: .stopped)
            reset()
            begin(with: observation)
            return completed
        }

        if observation.isEffectivelyCharging {
            if wasActivelyCharging { activeDurationSeconds += max(0, gap) }
            wasActivelyCharging = true
            pauseStartedAt = nil
            lastActiveAt = observation.timestamp
            latestPercent = observation.percent
            if let raw = observation.rawCapacityMah { latestCapacityMah = raw }
            lastObservationAt = observation.timestamp
            return nil
        }

        if wasActivelyCharging {
            wasActivelyCharging = false
            pauseStartedAt = observation.timestamp
        }
        lastObservationAt = observation.timestamp

        if let pauseStartedAt,
           observation.timestamp.timeIntervalSince(pauseStartedAt) > Self.pauseMergeSeconds {
            let completed = finish(coverage: .complete, reason: .stopped)
            reset()
            return completed
        }
        return nil
    }

    private mutating func begin(with observation: ChargingObservation) {
        startAt = observation.timestamp
        lastObservationAt = observation.timestamp
        lastActiveAt = observation.timestamp
        startPercent = observation.percent
        latestPercent = observation.percent
        startCapacityMah = observation.rawCapacityMah
        latestCapacityMah = observation.rawCapacityMah
        activeDurationSeconds = 0
        wasActivelyCharging = true
        pauseStartedAt = nil
    }

    private func finish(
        coverage: ChargingSessionCoverage,
        reason: ChargingSessionEndReason
    ) -> ChargingSession? {
        guard let startAt, let endAt = lastActiveAt,
              activeDurationSeconds >= Self.minimumSessionSeconds else { return nil }
        let capacityGain = {
            guard let startCapacityMah, let latestCapacityMah,
                  latestCapacityMah >= startCapacityMah else { return nil as Int? }
            return latestCapacityMah - startCapacityMah
        }()
        guard latestPercent > startPercent || (capacityGain ?? 0) > 0 else { return nil }
        return ChargingSession(
            startAt: startAt,
            endAt: endAt,
            startPercent: startPercent,
            endPercent: latestPercent,
            activeDurationSeconds: activeDurationSeconds,
            startCapacityMah: startCapacityMah,
            endCapacityMah: latestCapacityMah,
            capacityGainMah: capacityGain,
            coverage: coverage,
            endReason: reason
        )
    }

    private mutating func reset() {
        startAt = nil
        lastObservationAt = nil
        lastActiveAt = nil
        startPercent = 0
        latestPercent = 0
        startCapacityMah = nil
        latestCapacityMah = nil
        activeDurationSeconds = 0
        wasActivelyCharging = false
        pauseStartedAt = nil
    }
}

// Real-time data point for live charts
struct RealtimeDataPoint: Identifiable, Codable {
    let timestamp: Date
    let voltage: Double      // V
    let amperage: Double     // mA (signed)
    let power: Double        // W
    let temperature: Double  // °C
    let percent: Int
    /// Whole-Mac input power reported by PowerTelemetryData while connected to AC.
    /// This is intentionally separate from `power`, which is the Mac's load.
    let inputPower: Double?  // W
    let adapterVoltage: Double? // negotiated V
    let adapterCurrent: Double? // negotiated A
    /// Whether the adapter was attached when this sample was taken. Recorded
    /// because `inputPower` cannot stand in for it: SystemPowerIn is measured to
    /// drop to 0 while plugged in, so "no input reading" and "no adapter" are
    /// genuinely different states and only this flag distinguishes them.
    let isOnAC: Bool
    /// `AppleRawCurrentCapacity` in mAh at this sample. Recorded alongside
    /// `percent` rather than instead of it because charge *speed* cannot be
    /// differenced off an integer percentage: over a two-minute window the
    /// displayed SOC moves 2–3 points, so ±1 of quantisation is a ±35% error on
    /// the rate. This counter is ~1 mAh out of ~5000. nil when the field is absent.
    let rawCurrentCapacity: Int?
    /// Values captured with the same timestamp so the overview help charts and
    /// the Trends page can use one honest history source instead of rebuilding
    /// old readings from the latest battery snapshot.
    let adapterRatedPower: Double?
    /// System-provided adapter description at this sample (for example
    /// "pd charger" or "magsafe"). It is intentionally stored beside the
    /// rating so charger changes can be explained from the historical sample,
    /// instead of relabelling old points with whichever adapter is connected now.
    let adapterDescription: String?
    let adapterOutputPower: Double?
    let chargingPower: Double?
    let cycleCount: Int?
    let healthPercent: Double?
    /// Raw samples have a weight of one. Three-minute archive buckets carry the
    /// number of real polls they summarize, which lets an interrupted bucket be
    /// resumed after relaunch without counting an average as one fresh sample.
    var sampleCount: Int = 1

    var id: Date { timestamp }

    init(
        timestamp: Date,
        voltage: Double,
        amperage: Double,
        power: Double,
        temperature: Double,
        percent: Int,
        inputPower: Double? = nil,
        adapterVoltage: Double? = nil,
        adapterCurrent: Double? = nil,
        isOnAC: Bool = false,
        rawCurrentCapacity: Int? = nil,
        adapterRatedPower: Double? = nil,
        adapterDescription: String? = nil,
        adapterOutputPower: Double? = nil,
        chargingPower: Double? = nil,
        cycleCount: Int? = nil,
        healthPercent: Double? = nil,
        sampleCount: Int = 1
    ) {
        self.timestamp = timestamp
        self.voltage = voltage
        self.amperage = amperage
        self.power = power
        self.temperature = temperature
        self.percent = percent
        self.inputPower = inputPower
        self.adapterVoltage = adapterVoltage
        self.adapterCurrent = adapterCurrent
        self.isOnAC = isOnAC
        self.rawCurrentCapacity = rawCurrentCapacity
        self.adapterRatedPower = adapterRatedPower
        self.adapterDescription = adapterDescription
        self.adapterOutputPower = adapterOutputPower
        self.chargingPower = chargingPower
        self.cycleCount = cycleCount
        self.healthPercent = healthPercent
        self.sampleCount = max(1, sampleCount)
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, voltage, amperage, power, temperature, percent
        case inputPower, adapterVoltage, adapterCurrent, isOnAC, rawCurrentCapacity
        case adapterRatedPower, adapterDescription, adapterOutputPower, chargingPower, cycleCount, healthPercent
        case sampleCount
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try values.decode(Date.self, forKey: .timestamp)
        voltage = try values.decode(Double.self, forKey: .voltage)
        amperage = try values.decode(Double.self, forKey: .amperage)
        power = try values.decode(Double.self, forKey: .power)
        temperature = try values.decode(Double.self, forKey: .temperature)
        percent = try values.decode(Int.self, forKey: .percent)
        inputPower = try values.decodeIfPresent(Double.self, forKey: .inputPower)
        adapterVoltage = try values.decodeIfPresent(Double.self, forKey: .adapterVoltage)
        adapterCurrent = try values.decodeIfPresent(Double.self, forKey: .adapterCurrent)
        isOnAC = try values.decodeIfPresent(Bool.self, forKey: .isOnAC) ?? false
        rawCurrentCapacity = try values.decodeIfPresent(Int.self, forKey: .rawCurrentCapacity)
        adapterRatedPower = try values.decodeIfPresent(Double.self, forKey: .adapterRatedPower)
        adapterDescription = try values.decodeIfPresent(String.self, forKey: .adapterDescription)
        adapterOutputPower = try values.decodeIfPresent(Double.self, forKey: .adapterOutputPower)
        chargingPower = try values.decodeIfPresent(Double.self, forKey: .chargingPower)
        cycleCount = try values.decodeIfPresent(Int.self, forKey: .cycleCount)
        healthPercent = try values.decodeIfPresent(Double.self, forKey: .healthPercent)
        sampleCount = max(1, try values.decodeIfPresent(Int.self, forKey: .sampleCount) ?? 1)
    }
}
