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

    // MARK: - 组装

    static func make(
        registry: [String: Any]?,
        snapshot: DashboardMetricSnapshot,
        samples: [RealtimeDataPoint],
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
            "PowerTelemetryData.BatteryPower",
            "PowerTelemetryData.SystemPowerIn",
            "PowerTelemetryData.VoltageIn",
            "PowerTelemetryData.CurrentIn",
            "Voltage",
            "Amperage",
            "InstantAmperage",
            "CurrentCapacity",
            "AppleRawCurrentCapacity",
            "AppleRawMaxCapacity",
            "Temperature",
            "CycleCount",
            "IsCharging",
            "ExternalConnected",
            "FullyCharged",
            "AdapterDetails.Watts",
        ]
        for path in paths {
            let raw = rawValue(registry, path)
            var line = "  \(path.padding(toLength: 34, withPad: " ", startingAt: 0))"
                + " \(kind(of: raw).padding(toLength: 8, withPad: " ", startingAt: 0))"
                + " \(describe(raw))"
            if let hint = float32BitPattern(raw), saneWatts.contains(hint) {
                line += String(format: "   bitPattern=%.4f", hint)
            }
            out.append(line)
        }
        out.append("")

        out.append("== values the app is showing ==")
        out.append("  currentPowerWatts        : "
                   + (snapshot.qualifiedCurrentPowerWatts.map { String(format: "%.3f", $0) } ?? "—")
                   + "  quality=\(snapshot.currentPowerQuality?.rawValue ?? "nil")")
        out.append("  adapterOutputPowerWatts  : "
                   + (snapshot.adapterOutputPowerWatts.map { String(format: "%.3f", $0) } ?? "—"))
        out.append("  batteryChargingPowerW    : "
                   + (snapshot.batteryChargingPowerWatts.map { String(format: "%.3f", $0) } ?? "—"))
        out.append("  batteryDischargingPowerW : "
                   + (snapshot.batteryDischargingPowerWatts.map { String(format: "%.3f", $0) } ?? "—")
                   + "  quality=\(snapshot.batteryDischargingPowerQuality?.rawValue ?? "nil")")
        out.append("  batteryDischargingmA     : "
                   + (snapshot.batteryDischargingCurrentMilliamps.map(String.init) ?? "—")
                   + "  fitted=\(snapshot.isBatteryDischargeFitted)")
        out.append("  batteryChargingmA        : "
                   + (snapshot.batteryChargingCurrentMilliamps.map(String.init) ?? "—"))
        out.append("  percent / voltage        : \(snapshot.data.percent)% / "
                   + String(format: "%.3f V", snapshot.voltageVolts))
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
        out.append("  time      amp     volt     power    battPow  quality   onAC")
        // `%s` takes a C string, not a Swift String, so every column here is
        // interpolated and padded rather than run through String(format:).
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        func column(_ text: String, _ width: Int) -> String {
            text.count >= width
                ? text
                : String(repeating: " ", count: width - text.count) + text
        }
        for point in samples.suffix(20) {
            let quality = (point.batteryPowerQuality?.rawValue ?? "nil")
                .padding(toLength: 9, withPad: " ", startingAt: 0)
            out.append(
                "  \(clock.string(from: point.timestamp))"
                + "  \(column(String(format: "%.0f", point.amperage), 6))"
                + "  \(column(String(format: "%.3f", point.voltage), 7))"
                + "  \(column(String(format: "%.3f", point.power), 8))"
                + "  \(column(point.batteryPower.map { String(format: "%.2f", $0) } ?? "—", 7))"
                + "  \(quality)\(point.isOnAC ? "yes" : "no")"
            )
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
