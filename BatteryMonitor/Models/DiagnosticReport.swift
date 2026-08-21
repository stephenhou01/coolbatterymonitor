import Foundation

/// 一次诊断快照的纯文本报告，供用户复制后连同截图一起提交。
///
/// 存在的理由是截图不够：它只能显示 App 最终算出的数字，看不到系统给的原始值，
/// 更看不到那个原始值的**真实类型**。实测过一次——另一台机器把整机功率显示成
/// 1,091,582,484 W，那正是 9.0142 W 的 float32 位模式被当整数读（`0x41103A14`）。
/// 从界面上完全无法分辨，因为 Swift 的 `as? Double` 对整数 NSNumber 同样成功。
/// 只有把「原始值 + CFNumber 真实类型 + App 采用值」并排列出，问题才自己浮出来。
///
/// 报告正文用英文技术格式：它是导出给维护者的诊断数据，不是界面文案，所以不进
/// 十语言语言包；只有触发它的按钮文字走本地化。
///
/// 硬边界：不联网、不上传、不含设备或电池序列号。机型加系统版本已足够定位机型
/// 差异，序列号只会让用户不敢把日志贴出来。
struct DiagnosticReport {
    /// 整机功率的合理区间。超出即判为不可信，而不是照原样显示。
    static let saneWatts = 0.1...250.0

    struct Environment {
        let appVersion: String
        let appBuild: String
        let systemVersion: String
        let hardwareModel: String
        let generatedAt: Date
    }

    struct Finding {
        let level: SystemFieldAnomalyLevel
        let text: String
    }

    // MARK: - 原始字典取值

    /// 按 `BatteryData.SystemPower` 这样的点分路径取嵌套值。
    static func rawValue(_ registry: [String: Any]?, _ path: String) -> Any? {
        guard let registry else { return nil }
        var current: Any? = registry
        for part in path.split(separator: ".") {
            guard let dict = current as? [String: Any] else { return nil }
            current = dict[String(part)]
        }
        return current
    }

    /// CFNumber 的**真实**类型。这是整份报告里最关键的一列：`as? Double` 会把
    /// 整数一并接受，所以只有问 CoreFoundation 才知道系统给的究竟是浮点还是整数。
    static func kind(of value: Any?) -> String {
        guard let value else { return "absent" }
        if CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() { return "bool" }
        if let number = value as? NSNumber {
            return CFNumberIsFloatType(number as CFNumber) ? "real" : "integer"
        }
        if value is String { return "string" }
        if value is [String: Any] { return "dict" }
        return "other"
    }

    /// 把一个整数按 IEEE 754 float32 位模式重新解释。
    ///
    /// 只对整数做，且只在结果有限时返回。这不是猜测手段而是判据：驱动想通过只能
    /// 装整数的 `OSNumber` 传浮点值时，位模式是最常见的编码。
    static func float32BitPattern(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber,
              !CFNumberIsFloatType(number as CFNumber) else { return nil }
        let raw = number.int64Value
        guard raw > 0, raw <= Int64(UInt32.max) else { return nil }
        let reinterpreted = Float(bitPattern: UInt32(truncatingIfNeeded: raw))
        guard reinterpreted.isFinite else { return nil }
        return Double(reinterpreted)
    }

    static func describe(_ value: Any?) -> String {
        guard let value else { return "—" }
        if let number = value as? NSNumber {
            return CFNumberIsFloatType(number as CFNumber)
                ? String(format: "%.6f", number.doubleValue)
                : "\(number.int64Value)"
        }
        return "\(value)"
    }

    // MARK: - 自检

    /// 报告的核心。没有这一段，维护者只能拿到一堆数字再反推；有了它，一份日志加
    /// 一张截图就能定位。规则只增不减，每条都对应一个真实发生过的故障。
    static func findings(
        registry: [String: Any]?,
        snapshot: DashboardMetricSnapshot
    ) -> [Finding] {
        var result: [Finding] = []

        // 1) 瓦数量级越界。先试位模式重解释，能解释就直接指名根因。
        let wattPaths = ["BatteryData.SystemPower"]
        for path in wattPaths {
            let raw = rawValue(registry, path)
            guard let number = raw as? NSNumber else { continue }
            let asWatts = number.doubleValue
            guard !saneWatts.contains(asWatts) else { continue }
            if let hint = float32BitPattern(raw), saneWatts.contains(hint) {
                result.append(Finding(
                    level: .critical,
                    text: String(
                        format: "%@ = %@ is out of range but decodes to %.4f W as an "
                            + "IEEE-754 float32 bit pattern (0x%08X). The driver is "
                            + "passing a float through an integer OSNumber and the app "
                            + "is reading it as an integer.",
                        path, describe(raw), hint,
                        UInt32(truncatingIfNeeded: number.int64Value)
                    )
                ))
            } else {
                result.append(Finding(
                    level: .critical,
                    text: "\(path) = \(describe(raw)) is out of the sane range "
                        + "\(saneWatts.lowerBound)–\(saneWatts.upperBound) W and no known "
                        + "encoding explains it. It must be treated as unavailable."
                ))
            }
        }

        // 2) 整数字段被当瓦数用。即使量级看着合理也值得记一笔：精度已经丢了。
        if kind(of: rawValue(registry, "BatteryData.SystemPower")) == "integer" {
            result.append(Finding(
                level: .attention,
                text: "BatteryData.SystemPower is an integer on this Mac, not a real. "
                    + "Machines differ here; any wattage decoded from it needs an "
                    + "explicit encoding check rather than a plain cast."
            ))
        }

        // 3) 适配器输出超过额定值。这类越界通常是上游污染的下游表现，标出来避免
        //    维护者把它当成独立故障去查。
        if let output = snapshot.adapterOutputPowerWatts,
           snapshot.data.chargerWattage > 0,
           output > Double(snapshot.data.chargerWattage) * 1.5 {
            result.append(Finding(
                level: .warning,
                text: String(
                    format: "Adapter output %.1f W exceeds its %d W rating; expect the "
                        + "upstream system-power field to be the actual fault.",
                    output, snapshot.data.chargerWattage
                )
            ))
        }

        // 4) 电量计沉默期：解释「为什么卡片是横线或拟合值」，避免被当成 bug 上报。
        if let assessment = snapshot.data.powerAssessment,
           assessment.batteryFlow.phase != .stable {
            result.append(Finding(
                level: .none,
                text: "batteryFlow phase is "
                    + "\(assessment.batteryFlow.phase.rawValue), not stable, so "
                    + "directional cards may legitimately show a fitted value or an "
                    + "em dash. This is expected for up to ~2 minutes after the cable "
                    + "moves."
            ))
        }

        if result.isEmpty {
            result.append(Finding(level: .none, text: "No inconsistency detected."))
        }
        return result
    }

    // MARK: - 每张总览卡的单行值

    /// 一张总览卡在报告里的值。
    ///
    /// 用穷尽 `switch` 而不是手写一串 `append`：新增一张卡时编译器会在这里当场
    /// 报错，逼着人把它加进报告。上一版是手写的，二十张卡只印了八张，漏掉的恰好
    /// 包含健康度和四档平均功率——也就是最需要现场数据来核对的那几个。
    static func cardLine(
        _ metric: DashboardOverviewMetric,
        snapshot: DashboardMetricSnapshot,
        loadAverages: SystemLoadAverageSet,
        dischargeRate: BatteryDischargeRateState
    ) -> String {
        let detail = snapshot.data.hardwareDetail
        func watts(_ value: Double?) -> String {
            value.map { String(format: "%.3f W", $0) } ?? "—"
        }

        switch metric {
        case .batteryLevel:
            return "\(snapshot.data.percent)%"
        case .batteryVoltage:
            return String(format: "%.3f V", snapshot.voltageVolts)
        case .health:
            // 首选口径是逆推公式（见 BatteryHardwareDetail.systemHealthPercent），
            // 所以两个口径连三个输入一起印：只有这样维护者才能拿系统设置里的百分比
            // 对照，判断是公式在这台机型上不成立，还是取值本身就错了。
            return String(format: "%.1f%%", snapshot.healthPercent)
                + "  system=" + (detail.systemHealthPercent.map { String(format: "%.2f", $0) } ?? "nil")
                + "  raw=" + (detail.rawHealthPercent.map { String(format: "%.2f", $0) } ?? "nil")
                + "  (rawMax=\(detail.appleRawMaxCapacity)"
                + " design=\(detail.designCapacity)"
                + " packReserve=\(detail.packReserve))"
        case .cycles:
            return "\(snapshot.data.cycleCount)"
        case .temperature:
            return String(format: "%.2f C", snapshot.data.temperatureCelsius)
        case .dischargePower:
            return watts(snapshot.batteryDischargingPowerWatts)
                + "  quality=\(snapshot.batteryDischargingPowerQuality?.rawValue ?? "nil")"
        case .dischargeCurrent:
            return (snapshot.batteryDischargingCurrentMilliamps.map { "\($0) mA" } ?? "—")
                + "  fitted=\(snapshot.isBatteryDischargeFitted)"
        case .dischargeRate:
            return dischargeRateLine(dischargeRate)
        case .chargingPower:
            return watts(snapshot.batteryChargingPowerWatts)
        case .chargingCurrent:
            return snapshot.batteryChargingCurrentMilliamps.map { "\($0) mA" } ?? "—"
        case .timeToFull:
            return snapshot.timeToFullMinutes.map { "\($0) min" } ?? "—"
        case .adapterPower:
            return (snapshot.data.chargerWattage > 0
                    ? "\(snapshot.data.chargerWattage) W rated"
                    : "—")
                + "  onAC=\(snapshot.data.isOnAC)"
        case .adapterOutputPower:
            return watts(snapshot.adapterOutputPowerWatts)
        case .inputVoltage:
            return snapshot.inputVoltageMillivolts.map { "\($0) mV" } ?? "—"
        case .inputCurrent:
            return snapshot.inputCurrentMilliamps.map { "\($0) mA" } ?? "—"
        case .currentPower:
            return watts(snapshot.qualifiedCurrentPowerWatts)
                + "  quality=\(snapshot.currentPowerQuality?.rawValue ?? "nil")"
        case .averagePower1m, .averagePower5m, .averagePower10m, .averagePower30m:
            guard let window = metric.averageWindow else { return "—" }
            return averagePowerLine(loadAverages.state(window))
        }
    }

    // MARK: - 窗口值的单行格式

    /// 放电速度连同实际窗口、采样数和容量端点一起印。
    ///
    /// 只印一个 `%/min` 没法判断可信度：这个速率是容量计数器两端相减除以时间，
    /// 窗口偏短或采样偏少时同一个百分比的含义完全不同，而端点容量还能让维护者
    /// 直接复算。
    static func dischargeRateLine(_ state: BatteryDischargeRateState) -> String {
        guard let point = state.measuredPoint else {
            switch state {
            case .collecting: return "—  state=collecting"
            case .notDischarging: return "—  state=notDischarging"
            case .unavailable: return "—  state=unavailable"
            case .measured: return "—"
            }
        }
        return String(format: "%.2f %%/min", point.percentPerMinute)
            + "  window=\(Int(point.windowSeconds.rounded()))s"
            + "  samples=\(point.sampleCount)"
            + "  capacity=\(point.olderCapacityMilliampHours)->"
            + "\(point.newerCapacityMilliampHours)"
            + " of \(point.fullChargeCapacityMilliampHours) mAh"
    }

    /// 平均功率连同状态、真实跨度和电量计采样数一起印。
    ///
    /// `partial` 必须带上它实际覆盖的跨度：那是真实测得的均值，只是窗口比卡片
    /// 标题短，不标出来就等于把短窗口的结果当整窗口报。累计器端点一并给出，
    /// 因为整个值就是 `Δaccumulated ÷ Δcount ÷ 1000`，印出来即可复算。
    static func averagePowerLine(_ state: SystemLoadAverageState) -> String {
        func line(_ point: SystemLoadAveragePoint, _ name: String) -> String {
            String(format: "%.3f W", point.watts)
                + "  state=\(name)"
                + "  span=\(Int(point.windowSeconds.rounded()))s"
                + "  gaugeSamples=\(point.gaugeSampleCount)"
                + "  accumulated=\(point.startAccumulated)->\(point.endAccumulated)"
        }
        switch state {
        case let .measured(point): return line(point, "measured")
        case let .partial(point): return line(point, "partial")
        case .collecting: return "—  state=collecting"
        case .unavailable: return "—  state=unavailable"
        }
    }

    // MARK: - 组装

    static func make(
        registry: [String: Any]?,
        snapshot: DashboardMetricSnapshot,
        samples: [RealtimeDataPoint],
        loadAverages: SystemLoadAverageSet,
        dischargeRate: BatteryDischargeRateState,
        environment: Environment
    ) -> String {
        let stamp = ISO8601DateFormatter()
        stamp.timeZone = .current
        var out: [String] = []

        out.append("BatteryMonitor diagnostic report")
        out.append("generated   : \(stamp.string(from: environment.generatedAt))")
        out.append("app         : \(environment.appVersion) (\(environment.appBuild))")
        out.append("macOS       : \(environment.systemVersion)")
        out.append("model       : \(environment.hardwareModel)")
        out.append("")

        out.append("== raw fields ==")
        out.append("(kind is the real CFNumber type; bitPattern reinterprets an integer "
                   + "as float32)")
        let paths = [
            "BatteryData.SystemPower",
            "PowerTelemetryData.SystemLoad",
            // 四档平均功率是这两个累加器的差分。缺了它们，四张卡写 collecting 时
            // 报告分不出「这台机器没有计数器」和「刚启动还没攒够两次观测」。
            SystemLoadAverage.accumulatedFieldPath,
            SystemLoadAverage.countFieldPath,
            "PowerTelemetryData.BatteryPower",
            "PowerTelemetryData.SystemPowerIn",
            // 采集端是 VoltageIn ?? SystemVoltageIn。只印主 key 会把「fallback 取到
            // 0」显示成 absent，看着像取不到，其实是没插电。两个都印才分得清。
            "PowerTelemetryData.VoltageIn",
            "PowerTelemetryData.SystemVoltageIn",
            "PowerTelemetryData.CurrentIn",
            "PowerTelemetryData.SystemCurrentIn",
            "Voltage",
            "Amperage",
            "InstantAmperage",
            "CurrentCapacity",
            "AppleRawCurrentCapacity",
            "AppleRawMaxCapacity",
            "MaxCapacity",
            // 健康度的两个分母。首选公式是逆推的，所以这三个输入必须在报告里，
            // 否则维护者拿不到能对照「设置 → 电池 → 最大容量」复算的数据。
            "DesignCapacity",
            "PackReserve",
            "Temperature",
            "CycleCount",
            "IsCharging",
            "ExternalConnected",
            "FullyCharged",
            "AdapterDetails.Watts",
        ]
        // 列宽按最长 key 算。写死宽度时 `padding(toLength:)` 会把更长的 key 截断，
        // 而累加器那两个名字就比原来的 34 长。
        let keyWidth = (paths.map(\.count).max() ?? 34) + 1
        for path in paths {
            let raw = rawValue(registry, path)
            var line = "  \(path.padding(toLength: keyWidth, withPad: " ", startingAt: 0))"
                + " \(kind(of: raw).padding(toLength: 8, withPad: " ", startingAt: 0))"
                + " \(describe(raw))"
            if let hint = float32BitPattern(raw), saneWatts.contains(hint) {
                line += String(format: "   bitPattern=%.4f", hint)
            }
            out.append(line)
        }
        out.append("")

        // 直接遍历总览页自己的分组和卡片枚举，而不是手写一串 append。报告的用途
        // 是证明界面上那个数从哪来，所以「界面有哪些卡」这件事只能有一个来源。
        out.append("== values the app is showing ==")
        out.append("(one line per overview card, in the five groups the page uses)")
        for group in DashboardOverviewMetricGroup.allCases {
            out.append("-- \(group.rawValue) --")
            for metric in group.defaultMetrics {
                out.append("  "
                           + metric.rawValue.padding(toLength: 20, withPad: " ", startingAt: 0)
                           + ": "
                           + cardLine(metric,
                                      snapshot: snapshot,
                                      loadAverages: loadAverages,
                                      dischargeRate: dischargeRate))
            }
        }
        out.append("")

        out.append("== verdict ==")
        if let a = snapshot.data.powerAssessment {
            out.append("  connection : \(a.connection.target.rawValue) / "
                       + "\(a.connection.phase.rawValue) / \(a.connection.confidence.rawValue)")
            out.append("  batteryFlow: \(a.batteryFlow.state.rawValue) / "
                       + "\(a.batteryFlow.phase.rawValue) / \(a.batteryFlow.confidence.rawValue)"
                       + "  observedmA=\(a.batteryFlow.observedCurrentMilliamps.map(String.init) ?? "nil")"
                       + "  fittedmA=\(a.batteryFlow.fittedCurrentMilliamps.map(String.init) ?? "nil")")
            out.append("  batteryPower: origin=\(a.batteryPower.origin?.rawValue ?? "nil")"
                       + "  quality=\(a.batteryPower.valueQuality?.rawValue ?? "nil")")
            out.append("  systemLoad  : origin=\(a.systemLoad.origin?.rawValue ?? "nil")"
                       + "  quality=\(a.systemLoad.valueQuality?.rawValue ?? "nil")")
            out.append("  stage      : \(a.measurementProgress.stage.rawValue)")
        } else {
            out.append("  (no power assessment yet)")
        }
        out.append("")

        out.append("== last \(min(20, samples.count)) samples ==")
        // `%s` takes a C string, not a Swift String, so every column here is
        // interpolated and padded rather than run through String(format:).
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        func column(_ text: String, _ width: Int) -> String {
            text.count >= width
                ? text
                : String(repeating: " ", count: width - text.count) + text
        }
        func left(_ text: String, _ width: Int) -> String {
            text.padding(toLength: max(width, text.count), withPad: " ", startingAt: 0)
        }
        // 表头和数据行走同一个 row()，否则两边各自漂移：上一版表头是手写的字符串，
        // 而 quality 列宽正好等于 `estimated` 的九个字符，于是它和 onAC 之间一个
        // 空格都不剩，输出成了 `estimatedyes`。
        func row(
            _ time: String, _ amp: String, _ volt: String, _ power: String,
            _ battPow: String, _ quality: String, _ onAC: String
        ) -> String {
            "  \(left(time, 8))  \(column(amp, 6))  \(column(volt, 7))"
                + "  \(column(power, 8))  \(column(battPow, 7))"
                + "  \(left(quality, 9))  \(onAC)"
        }
        out.append(row("time", "amp", "volt", "power", "battPow", "quality", "onAC"))
        for point in samples.suffix(20) {
            out.append(row(
                clock.string(from: point.timestamp),
                String(format: "%.0f", point.amperage),
                String(format: "%.3f", point.voltage),
                String(format: "%.3f", point.power),
                point.batteryPower.map { String(format: "%.2f", $0) } ?? "—",
                point.batteryPowerQuality?.rawValue ?? "nil",
                point.isOnAC ? "yes" : "no"
            ))
        }
        out.append("")

        out.append("== findings ==")
        for finding in findings(registry: registry, snapshot: snapshot) {
            let marker: String
            switch finding.level {
            case .none: marker = "note"
            case .attention: marker = "ATTN"
            case .warning: marker = "WARN"
            case .critical: marker = "CRIT"
            }
            out.append("  [\(marker)] \(finding.text)")
        }
        return out.joined(separator: "\n")
    }
}
