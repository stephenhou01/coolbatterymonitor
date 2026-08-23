import Foundation
import AppKit

// 主指标、InsightEngine、BatteryAgeEstimator 和硬件解析的边界测试。
// 由 QATests/TestKit/Scripts/run-test-app.sh mainmetrics 编译运行，不依赖 Xcode 也不依赖界面截图。

var failures = 0
func expect(_ cond: Bool, _ msg: String) {
    print((cond ? "  ✓ " : "  ✗ ") + msg)
    if !cond { failures += 1 }
}

let testEnvironment = ProcessInfo.processInfo.environment
guard let testResourceRootPath = testEnvironment["BATTERYMONITOR_TEST_RESOURCE_ROOT"],
      let testFixtureRootPath = testEnvironment["BATTERYMONITOR_TEST_FIXTURE_ROOT"] else {
    fatalError("BatteryMonitor-UserTest 自动化程序缺少显式测试资源路径")
}
let testResourceRoot = URL(fileURLWithPath: testResourceRootPath, isDirectory: true)
let testFixtureRoot = URL(fileURLWithPath: testFixtureRootPath, isDirectory: true)
precondition(FileManager.default.fileExists(
    atPath: testResourceRoot.appendingPathComponent("Languages", isDirectory: true).path
), "固定 BatteryMonitor-UserTest 资源目录不可用")

// 断言里出现的中文字面量必须来自固定 UserTest 的真实语言包。自动化程序在 App 外运行，
// 通过显式资源路径读取同一个固定 App 的 Resources；显式选简体中文，避免结果随系统语言漂移。
L10n.shared.select("zh-Hans")
precondition(L10n.shared.languages.count == 10,
             "固定 BatteryMonitor-UserTest 资源缺少完整语言包")
precondition(L10n.shared.effectiveCode == "zh-Hans",
             "未能选中 zh-Hans，实际 \(L10n.shared.effectiveCode)")

// MARK: - 构造样本

/// 一块健康电池：210 循环 / 88.7% 容量 / 压差 2mV / 无故障
func healthyDetail() -> BatteryHardwareDetail {
    var d = BatteryHardwareDetail()
    d.cycleCount = 210
    d.designCycleCount = 1000
    d.designCapacity = 4629
    d.appleRawMaxCapacity = 4107
    d.appleRawCurrentCapacity = 3977
    d.presentRawFields.formUnion(["AppleRawMaxCapacity", "AppleRawCurrentCapacity"])
    d.cellVoltages = [4387, 4384, 4382]
    d.weightedRa = [94, 105, 113]
    d.qmax = [4595, 4631, 4661]
    d.maximumTemperature = 39
    d.averageTemperature = 24.7
    d.systemPowerWatts = 12.5
    d.architecture = .appleSilicon
    return d
}

func data(from d: BatteryHardwareDetail, onAC: Bool = false) -> BatteryData {
    var b = BatteryData()
    b.hardwareDetail = d
    b.cycleCount = d.cycleCount
    b.maxCapacityPercent = Int(d.rawHealthPercent ?? 100)
    b.voltage = 12.9
    b.percent = 86
    b.isOnAC = onAC
    return b
}

func log(days: Int, cyclesFrom: Int, cyclesTo: Int,
         minSoc: Int = 24, maxSoc: Int = 92, fullHold: Int = 0) -> SOCHistory {
    var h = SOCHistory()
    guard days > 0 else { return h }
    for i in 0..<days {
        let day = SOCHistory.formatter.string(
            from: Date().addingTimeInterval(Double(-(days - 1) + i) * 86400))
        let c = cyclesFrom + (cyclesTo - cyclesFrom) * i / max(1, days - 1)
        h.records.append(DailyRecord(date: day, minSoc: minSoc, maxSoc: maxSoc,
                                     maxChargingTemp: 31, fullHoldSamples: fullHold,
                                     cycleCount: c))
    }
    return h
}

// MARK: - 1) 年龄估算

print("── 1) 电池年龄估算")
expect(BatteryAgeEstimator.estimate(cycleCount: 0, healthPercent: 94) == nil,
       "循环数为 0 时无法估算（返回 nil，不编造）")
expect(BatteryAgeEstimator.estimate(cycleCount: -5, healthPercent: 94) == nil,
       "负循环数也返回 nil")
if let e = BatteryAgeEstimator.estimate(cycleCount: 210, healthPercent: 94) {
    expect(e.totalMonths == 5 && !e.isDecodedFromHardware,
           "210 循环 ≈ 5 个月，且标记为非硬件解码 [\(e.totalMonths) 月]")
} else { expect(false, "210 循环应能估算") }
let fast = BatteryAgeEstimator.estimate(cycleCount: 700, healthPercent: 80)!
let slow = BatteryAgeEstimator.estimate(cycleCount: 700, healthPercent: 95)!
expect(fast.totalMonths < slow.totalMonths,
       "健康度低时估出的年龄更短（\(fast.totalMonths) < \(slow.totalMonths) 月）")

// Apple Silicon 的 ManufactureDate 是 ASCII 批号，必须走不到硬件解码分支
expect(BatteryAgeEstimator.decodeManufactureDate(58485394912051) == nil,
       "ASCII 批号（远超 0xFFFF）不被误当日期解码")
expect(BatteryAgeEstimator.decodeManufactureDate(0) == nil, "0 不被解码")
let sbs = ((2024 - 1980) << 9) | (3 << 5) | 15   // 2024-03-15
if let e = BatteryAgeEstimator.decodeManufactureDate(sbs) {
    expect(e.isDecodedFromHardware, "Intel SBS 打包日期能解码且标记为硬件解码")
} else { expect(false, "SBS 日期应能解码") }
expect(BatteryAgeEstimator.decodeManufactureDate((3000 - 1980) << 9) == nil,
       "未来日期被拒绝")
expect(BatteryAgeEstimator.resolve(manufactureDateRaw: 58485394912051,
                                   cycleCount: 210, healthPercent: 94) != nil,
       "resolve 在无法解码日期时退到经验估算")

// MARK: - 2) 温度单位兼容

print("── 2) 温度单位（Apple Silicon centi- vs Intel deci-）")
expect(abs(BatteryService.decodeTemperature(3079) - 30.79) < 0.01, "3079 → 30.79°C (centi)")
expect(abs(BatteryService.decodeTemperature(307) - 30.7) < 0.01, "307 → 30.7°C (deci)")
expect(abs(BatteryService.decodeTemperature(30) - 30.0) < 0.01, "30 → 30°C (直接值)")

// MARK: - 3) 派生指标

print("── 3) 派生指标")
let d = healthyDetail()
expect(d.cellVoltageDelta == 5, "压差 = max-min = 5 mV [\(d.cellVoltageDelta.map(String.init) ?? "nil")]")
expect(BatteryHardwareDetail().cellVoltageDelta == nil, "无电芯数据时压差为 nil 而非 0")
expect(abs((d.rawHealthPercent ?? 0) - 88.72) < 0.05, "容量保持率 4107/4629 ≈ 88.7%")
expect(d.adapterEfficiency == nil, "无输入功率时效率为 nil（不显示编造的效率）")
var noisy = d
noisy.systemPowerIn = 4160; noisy.adapterEfficiencyLoss = -104
expect(noisy.adapterEfficiency == nil, "损耗为负（实测噪声）时效率仍为 nil")
noisy.adapterEfficiencyLoss = 5000
expect(noisy.adapterEfficiency == nil, "损耗大于输入功率时也拒绝（物理不成立）")
noisy.adapterEfficiencyLoss = 40
expect(noisy.adapterEfficiency != nil, "损耗落在合理区间时才给结果")

// MARK: - 4) 诚实性守卫：数据不足时不编造

print("── 4) 数据不足时不编造（核心纪律）")
let fresh = InsightEngine.analyze(data: data(from: d), history: [], processes: [], socLog: SOCHistory())
expect(fresh.health.remainingLife.estimatedMonths == nil,
       "零观测时不给年份预估")
expect(fresh.health.remainingLife.remainingCycles != nil,
       "但给出剩余循环数（可由容量衰减推导）")
expect(fresh.habit.score == nil && !fresh.habit.isReady,
       "零观测时习惯评分为 nil，UI 显示「收集中」")
expect(!fresh.weekly.isReady, "零观测时周报未就绪")
expect(fresh.health.age != nil, "年龄估算不依赖观测历史，立即可用")

let observed = InsightEngine.analyze(data: data(from: d), history: [], processes: [],
                                     socLog: log(days: 20, cyclesFrom: 190, cyclesTo: 210))
expect(observed.health.remainingLife.estimatedMonths != nil,
       "观测满 \(InsightEngine.observationDaysNeeded) 天后才给年份")
expect(observed.habit.score != nil, "观测足够后习惯评分可用")
expect(observed.weekly.isReady, "观测足够后周报就绪")

let rate = log(days: 20, cyclesFrom: 190, cyclesTo: 210).observedCyclesPerDay
expect(rate != nil && abs(rate! - 1.0) < 0.1, "实测循环速率 ≈ 1.0 次/天 [\(rate ?? -1)]")
expect(log(days: 1, cyclesFrom: 200, cyclesTo: 200).observedCyclesPerDay == nil,
       "只有一天数据时不计算速率")
expect(log(days: 10, cyclesFrom: 200, cyclesTo: 200).observedCyclesPerDay == nil,
       "循环数没增长时不计算速率（避免除零/零速率外推出无限寿命）")

// MARK: - 5) 健康评分边界

print("── 5) 健康评分")
expect(fresh.health.score >= 80 && fresh.health.score <= 95,
       "健康电池得分落在 80–95 [\(fresh.health.score)]")
expect(fresh.health.level == .good || fresh.health.level == .excellent, "等级为 good/excellent")
expect(fresh.health.factors.count == 6, "六项诊断依据齐全 [\(fresh.health.factors.count)]")
expect(fresh.health.factors.allSatisfy { $0.status == .pass },
       "各项全绿（这块电池确实各项正常，不应有误报警告）")

var faulty = d
faulty.permanentFailureStatus = 1
let f1 = InsightEngine.analyze(data: data(from: faulty), history: [], processes: [], socLog: SOCHistory())
expect(f1.health.score <= 20, "有永久故障标志时评分压到 20 以下 [\(f1.health.score)]")
expect(f1.health.level == .critical, "等级为 critical")

var worn = d
worn.appleRawMaxCapacity = 3200      // 69%
worn.cycleCount = 950
worn.weightedRa = [260, 275, 290]
worn.maximumTemperature = 47
let f2 = InsightEngine.analyze(data: data(from: worn), history: [], processes: [], socLog: SOCHistory())
expect(f2.health.score < fresh.health.score, "老化电池得分低于健康电池 [\(f2.health.score) < \(fresh.health.score)]")
expect(f2.health.remainingLife.remainingCycles == nil || f2.health.remainingLife.remainingCycles! >= 0,
       "已低于退役阈值时剩余循环为 nil 或非负，不出现负数")

var noCells = BatteryHardwareDetail()
noCells.cycleCount = 300; noCells.designCapacity = 5000; noCells.appleRawMaxCapacity = 4500
let f3 = InsightEngine.analyze(data: data(from: noCells), history: [], processes: [], socLog: SOCHistory())
expect(f3.health.factors.count < 6, "拿不到电芯/温度数据时相应依据不显示，也不扣分")
expect(f3.health.score > 60, "缺字段不应导致评分被误压低 [\(f3.health.score)]")

// MARK: - 6) 配件诊断

print("── 6) 配件诊断")
let off = InsightEngine.accessory(data: data(from: d, onAC: false), d: d)
expect(!off.isConnected && off.checks.isEmpty, "未插电时不给检查项，整卡显示未连接")

var plugged = d
plugged.adapterWatts = 65
plugged.adapterVoltage = 20000
plugged.adapterCurrent = 3250
plugged.adapterDescription = "pd charger"
plugged.systemPowerIn = 16_200
plugged.usbHvcMenu = [.init(voltage: 5000, current: 3000), .init(voltage: 9000, current: 3000),
                      .init(voltage: 15000, current: 3000), .init(voltage: 20000, current: 3250)]
let on = InsightEngine.accessory(data: data(from: plugged, onAC: true), d: plugged)
expect(on.isConnected && on.checks.count >= 3, "插电后给出至少 3 项检查 [\(on.checks.count)]")
expect(on.checks.allSatisfy { $0.passed }, "65W 原装 PD 充电器应全部通过")
expect(!on.checks.contains { $0.labelKey.contains("efficiency") },
       "不含「充电效率」检查项（该数据不可信，已移除）")

var weak = plugged
weak.adapterWatts = 30
let low = InsightEngine.accessory(data: data(from: weak, onAC: true), d: weak)
expect(low.suggestion != nil, "充电器功率低于 PD 菜单上限时给出建议")

let adapterPointEnd = Date()
let adapterPoints = [12.4, 15.8, 16.2].enumerated().map { offset, inputPower in
    RealtimeDataPoint(
        timestamp: adapterPointEnd.addingTimeInterval(Double(-20 + offset * 10)),
        voltage: 12.9,
        amperage: 1_000,
        power: 8.4,
        temperature: 30.8,
        percent: 86,
        inputPower: inputPower,
        adapterVoltage: 20.0,
        adapterCurrent: 3.25,
        isOnAC: true,
        adapterRatedPower: 65,
        adapterDescription: "pd charger",
        powerEpochID: 7,
        appleRawBatteryVoltage: 12.89 + Double(offset) * 0.005,
        instantAmperage: 950 + Double(offset * 50),
        systemVoltageIn: 20,
        systemCurrentIn: 3.25
    )
}
let adapterHelp = DashboardHelp.adapterPower(
    DashboardMetricSnapshot(data: data(from: plugged, onAC: true), realtimeData: adapterPoints)
)
expect(adapterHelp.adapterUsage?.isConnected == true
       && adapterHelp.adapterUsage?.modelText.contains("PD") == true
       && adapterHelp.adapterUsage?.powerText == "65 W",
       "充电器弹窗突出当前类型与额定功率")
expect(adapterHelp.adapterUsage?.durationText != "—"
       && adapterHelp.adapterUsage?.durationNote.isEmpty == false,
       "充电器弹窗显示本次连接的已观测时长并说明起点")
expect(adapterHelp.adapterUsage?.trend.presentation == .stateChanges
       && adapterHelp.adapterUsage?.trend.points.count == 2
       && (adapterHelp.adapterUsage?.trend.points.allSatisfy { $0.value == 65 } ?? false),
       "充电器历史按 65W 离散状态画阶梯线，不再混入整机实时输入功率")
let acFreePoints = adapterPoints.map {
    RealtimeDataPoint(timestamp: $0.timestamp, voltage: $0.voltage, amperage: $0.amperage,
                      power: $0.power, temperature: $0.temperature, percent: $0.percent,
                      inputPower: $0.inputPower, isOnAC: false)
}
let reconnectedUsage = DashboardHelp.adapterPower(
    DashboardMetricSnapshot(data: data(from: plugged, onAC: true), realtimeData: acFreePoints)
).adapterUsage
expect(reconnectedUsage?.trend.points.contains(where: { $0.value == 0 }) == true
       && reconnectedUsage?.trend.points.last?.value == 65,
       "额定功率历史把拔电画成 0W，并在重新接入时回到当前 65W")
expect(adapterHelp.rawFields.contains { $0.name == "Derived.NegotiatedPower" && $0.value.contains("65") },
       "额定功率既保留系统 Watts，也提供电压×电流校验值")

let explainedPowerFields = DashboardHelp.power(
    DashboardMetricSnapshot(data: data(from: d, onAC: false), realtimeData: adapterPoints)
).rawFields
expect(explainedPowerFields.count == 6
       && explainedPowerFields.allSatisfy { !$0.localizedExplanation.isEmpty }
       && explainedPowerFields.first(where: { $0.name == "Voltage" })?.localizedExplanation.contains("电压") == true
       && explainedPowerFields.first(where: { $0.name == "Amperage" })?.localizedExplanation.contains("电流") == true
       && explainedPowerFields.first(where: { $0.name == "SystemLoadAccumulatorCount" })?.localizedExplanation.contains("采样") == true,
       "功率抽屉的每个底层字段都有易懂中文解释，同时保留系统字段名")
let uncommonRawField = MetricRawField(name: "VendorDiagnosticCode", value: "7")
expect(!uncommonRawField.localizedExplanation.isEmpty
       && uncommonRawField.localizedExplanation != uncommonRawField.name,
       "新增或冷门诊断字段也会显示本地化兜底说明")

var wholeMacInputData = data(from: plugged, onAC: true)
wholeMacInputData.hardwareDetail.presentRawFields.formUnion([
    "PowerTelemetryData.SystemPowerIn",
    "PowerTelemetryData.VoltageIn",
    "PowerTelemetryData.CurrentIn",
    "PowerTelemetryData.AdapterEfficiencyLoss",
    "Voltage",
    "AppleRawBatteryVoltage",
    "InstantAmperage",
    "Amperage",
])
wholeMacInputData.hardwareDetail.packVoltage = 12_466
wholeMacInputData.hardwareDetail.voltageRaw = 12_467
wholeMacInputData.hardwareDetail.appleRawBatteryVoltage = 12_466
wholeMacInputData.hardwareDetail.instantAmperage = 0
wholeMacInputData.hardwareDetail.smoothedAmperage = 0
wholeMacInputData.hardwareDetail.systemVoltageIn = 20_000
wholeMacInputData.hardwareDetail.systemCurrentIn = 3_250
wholeMacInputData.isCharging = false
wholeMacInputData.amperage = 0
wholeMacInputData.hardwareDetail.systemPowerWatts = 16.2
let powerFlowSnapshot = DashboardMetricSnapshot(data: wholeMacInputData, realtimeData: adapterPoints)
expect(powerFlowSnapshot.batteryVoltageMillivolts == 12_467
       && powerFlowSnapshot.rawBatteryVoltageMillivolts == 12_466
       && powerFlowSnapshot.smoothedBatteryCurrentMilliamps == 0
       && powerFlowSnapshot.instantBatteryCurrentMilliamps == 0
       && powerFlowSnapshot.inputVoltageMillivolts == 20_000
       && powerFlowSnapshot.inputCurrentMilliamps == 3_250,
       "六个概览电气访问器保持双电压、双电流与输入字段各自独立")

var overviewChargingData = wholeMacInputData
overviewChargingData.isCharging = true
overviewChargingData.amperage = 2_000
overviewChargingData.hardwareDetail.instantAmperage = 2_000
let overviewCharging = DashboardMetricSnapshot(data: overviewChargingData, realtimeData: [])
expect(overviewCharging.batteryChargingCurrentMilliamps == 2_000
       && overviewCharging.batteryDischargingCurrentMilliamps == 0
       && overviewCharging.batteryDischargingPowerWatts == 0,
       "充电时只有充电电流有数，放电电流和放电功率归零")

var overviewDischargingData = wholeMacInputData
overviewDischargingData.isCharging = false
overviewDischargingData.amperage = -1_102
overviewDischargingData.hardwareDetail.instantAmperage = -1_102
let overviewDischarging = DashboardMetricSnapshot(data: overviewDischargingData, realtimeData: [])
expect(overviewDischarging.batteryChargingCurrentMilliamps == 0
       && overviewDischarging.batteryChargingPowerWatts == 0
       && overviewDischarging.batteryDischargingCurrentMilliamps == 1_102
       && abs((overviewDischarging.batteryDischargingPowerWatts ?? -1) - 13.737532) < 0.001,
       "放电时只有放电电流和电压乘电流功率有数，充电指标归零")

var disconnectedElectricalData = wholeMacInputData
disconnectedElectricalData.isOnAC = false
let disconnectedElectrical = DashboardMetricSnapshot(data: disconnectedElectricalData, realtimeData: [])
expect(disconnectedElectrical.inputVoltageMillivolts == nil
       && disconnectedElectrical.inputCurrentMilliamps == nil,
       "产品连接断开时不显示残留输入电压电流")
var legacyInputData = wholeMacInputData
legacyInputData.hardwareDetail.presentRawFields.remove("PowerTelemetryData.VoltageIn")
legacyInputData.hardwareDetail.presentRawFields.remove("PowerTelemetryData.CurrentIn")
legacyInputData.hardwareDetail.presentRawFields.formUnion([
    "PowerTelemetryData.SystemVoltageIn", "PowerTelemetryData.SystemCurrentIn",
])
let legacyInputSnapshot = DashboardMetricSnapshot(data: legacyInputData, realtimeData: [])
expect(legacyInputSnapshot.inputVoltageFieldName == "PowerTelemetryData.SystemVoltageIn"
       && legacyInputSnapshot.inputCurrentFieldName == "PowerTelemetryData.SystemCurrentIn"
       && legacyInputSnapshot.inputVoltageMillivolts == 20_000
       && legacyInputSnapshot.inputCurrentMilliamps == 3_250,
       "真机新路径缺失时才回退旧 SystemVoltageIn/SystemCurrentIn 路径")
var zeroInputData = wholeMacInputData
zeroInputData.hardwareDetail.systemVoltageIn = 0
zeroInputData.hardwareDetail.systemCurrentIn = 0
let zeroInputSnapshot = DashboardMetricSnapshot(data: zeroInputData, realtimeData: [])
expect(zeroInputSnapshot.inputVoltageMillivolts == 0
       && zeroInputSnapshot.inputCurrentMilliamps == 0,
       "已连接且字段存在时保留原始 0，不把它改成缺失")
let adapterOutputHelp = DashboardHelp.adapterOutputPower(powerFlowSnapshot)
// 插电、不充电：适配器出的就是整机吃的，两条出边只剩一条
expect(abs((powerFlowSnapshot.adapterOutputPowerWatts ?? -1) - 16.2) < 0.001
       && adapterOutputHelp.result.contains("16.2 W"),
       "插电不充电时适配器输出 = 整机功率 16.2W")
expect(adapterOutputHelp.rawFields.contains { $0.name == "PowerTelemetryData.SystemPowerIn" },
       "适配器输出功率抽屉保留 SystemPowerIn 底层字段")
// 用户报的那个 bug 的回归：SystemPowerIn 归零时，卡片和曲线都不许消失
var zeroTelemetryData = wholeMacInputData
zeroTelemetryData.hardwareDetail.systemPowerIn = 0
zeroTelemetryData.isCharging = true
zeroTelemetryData.amperage = 1_000
zeroTelemetryData.hardwareDetail.instantAmperage = 1_000
let zeroTelemetrySnapshot = DashboardMetricSnapshot(data: zeroTelemetryData, realtimeData: adapterPoints)
// 16.2W 整机 + 12.466V × 1.0A = 12.466W 充入 → 28.666W
expect(abs((zeroTelemetrySnapshot.adapterOutputPowerWatts ?? -1) - 28.666) < 0.001,
       "SystemPowerIn 归零时适配器输出仍然算得出来 [\(String(describing: zeroTelemetrySnapshot.adapterOutputPowerWatts))]")
expect(DashboardHelp.adapterOutputPower(zeroTelemetrySnapshot).trend?.points.count == 3,
       "SystemPowerIn 归零不会把趋势图整张抹掉——这正是用户看到「折线图没有了」的成因")
expect(DashboardHelp.adapterOutputPower(zeroTelemetrySnapshot).formula.contains("SystemPowerIn")
       && DashboardHelp.adapterOutputPower(zeroTelemetrySnapshot).formula.contains("estimated"),
       "公式同时说明实测输入、交叉验证和守恒估算")

let idleChargingHelp = DashboardHelp.chargingPower(powerFlowSnapshot)
expect(powerFlowSnapshot.batteryChargingPowerWatts == 0
       && idleChargingHelp.result == "0.0 W",
       "12.466V × 0A = 0W；插电但未充电时明确显示零")
expect(!idleChargingHelp.rawFields.contains { $0.name == "PowerTelemetryData.SystemPowerIn" }
       && idleChargingHelp.rawFields.contains { $0.name == "AppleRawBatteryVoltage" }
       && idleChargingHelp.rawFields.contains { $0.name == "InstantAmperage" },
       "充电功率只使用电池侧电压和电流，不再混入 SystemPowerIn")

var chargingData = wholeMacInputData
chargingData.isCharging = true
chargingData.amperage = 2_000
chargingData.hardwareDetail.instantAmperage = 2_000
chargingData.hardwareDetail.smoothedAmperage = 1_950
let chargingSnapshot = DashboardMetricSnapshot(data: chargingData, realtimeData: adapterPoints)
expect(abs((chargingSnapshot.batteryChargingPowerWatts ?? -1) - 24.932) < 0.001,
       "正向充电时按 12.466V × 2.000A = 24.932W 计算电池侧功率")

let disconnectedAdapterHelp = DashboardHelp.adapterPower(
    DashboardMetricSnapshot(data: data(from: d, onAC: false), realtimeData: adapterPoints)
)
expect(disconnectedAdapterHelp.adapterUsage?.isConnected == false
       && disconnectedAdapterHelp.adapterUsage?.trend.latestText == "0 W"
       && disconnectedAdapterHelp.adapterUsage?.trend.points.last?.value == 0,
       "拔电时当前状态明确未连接，历史线在拔出时刻落到 0W")
expect(disconnectedAdapterHelp.rawFields.allSatisfy { $0.value == "—" },
       "拔电时消失的 AdapterDetails 字段显示不可用，不把默认0伪装成实测值")

let adapterHistoryNow = Date(timeIntervalSince1970: 1_785_900_000)
func adapterHistoryPoint(_ offset: TimeInterval, onAC: Bool, watts: Double? = nil,
                         description: String? = nil) -> RealtimeDataPoint {
    RealtimeDataPoint(
        timestamp: adapterHistoryNow.addingTimeInterval(offset),
        voltage: 12.8,
        amperage: onAC ? 800 : -800,
        power: 12,
        temperature: 31,
        percent: 75,
        isOnAC: onAC,
        adapterRatedPower: watts,
        adapterDescription: description
    )
}
let mixedAdapterHistory = [
    adapterHistoryPoint(-60, onAC: false),
    adapterHistoryPoint(-50, onAC: true, watts: 65, description: "pd charger"),
    adapterHistoryPoint(-40, onAC: true, watts: 65, description: "pd charger"),
    adapterHistoryPoint(-30, onAC: true, watts: 30, description: "pd charger"),
    adapterHistoryPoint(-20, onAC: false),
    adapterHistoryPoint(-10, onAC: true, watts: 96, description: "magsafe"),
    adapterHistoryPoint(0, onAC: true, watts: 96, description: "magsafe"),
]
let mixedSummary = AdapterUsageHistory.summarize(
    points: mixedAdapterHistory,
    currentIsConnected: true,
    currentRatedPower: 96,
    currentDescription: "magsafe",
    now: adapterHistoryNow
)
expect(mixedSummary.statePoints.map(\.ratedPower) == [0, 65, 30, 0, 96, 96],
       "规格历史保留拔电 0W 与 65→30→96W 阶梯，不生成中间瓦数 [\(mixedSummary.statePoints.map(\.ratedPower))]")
expect(mixedSummary.events.map(\.kind) == [.connected, .changed, .disconnected, .connected],
       "历史事件依次识别接入、规格变化、拔出和再次接入 [\(mixedSummary.events.map(\.kind))]")
expect(mixedSummary.connectedSince == adapterHistoryNow.addingTimeInterval(-10)
       && mixedSummary.connectedSinceIsKnown,
       "当前这只 96W 充电器从最近一次接入开始计时")
let changedEvent = mixedSummary.events.first { $0.kind == .changed }
expect(changedEvent?.previousRatedPower == 65 && changedEvent?.ratedPower == 30
       && changedEvent?.previousDuration == 20,
       "规格变化事件保留 65→30W 和上一规格已观测使用时长")
let mixedHelpData: BatteryData = {
    var value = data(from: plugged, onAC: true)
    value.lastUpdated = adapterHistoryNow
    value.chargerWattage = 96
    value.hardwareDetail.adapterWatts = 96
    value.hardwareDetail.adapterDescription = "magsafe"
    return value
}()
let mixedUsage = DashboardHelp.adapterPower(
    DashboardMetricSnapshot(data: mixedHelpData, realtimeData: mixedAdapterHistory)
).adapterUsage
expect(mixedUsage?.events.count == 4
       && mixedUsage?.events.first?.title.contains("接入") == true
       && mixedUsage?.trend.note.contains("更换充电头") == true,
       "问号面板列出最近事件，并说明规格变化主要来自更换充电头")

let gapSummary = AdapterUsageHistory.summarize(
    points: [
        adapterHistoryPoint(-3_600, onAC: true, watts: 65, description: "pd charger"),
        adapterHistoryPoint(0, onAC: true, watts: 30, description: "pd charger"),
    ],
    currentIsConnected: true,
    currentRatedPower: 30,
    currentDescription: "pd charger",
    now: adapterHistoryNow
)
expect(!gapSummary.events.contains(where: { $0.kind == .changed })
       && Set(gapSummary.statePoints.map(\.segmentID)).count == 2
       && !gapSummary.connectedSinceIsKnown,
       "长时间没有采样时断开曲线，不把离线前后两只充电器伪造成精确更换事件")

// MARK: - 7) 耗电分析

print("── 7) 耗电分析")
// 68% ≈ 占满 2/3 个核，超过 40% 阈值，走 note_top 分支。
// 阈值是按真实 CPU 读数定的；不要把它改回 32.4 这种「timebase 修复前的低估值」，
// 否则这条测试会退化成在验证 note_plain。
let procs = [ProcessPowerInfo(pid: 1, name: "/Applications/Google Chrome.app/Google Chrome",
                              cpuPercent: 68.0, memoryMB: 900)]
let pOnBattery = InsightEngine.power(data: data(from: d, onAC: false), d: d, processes: procs)
expect(pOnBattery.estimatedHoursRemaining != nil, "电池供电时给出续航预估")
expect(pOnBattery.currentWatts > 0, "功耗为真实读数 [\(pOnBattery.currentWatts)W]")
let pOnAC = InsightEngine.power(data: data(from: d, onAC: true), d: d, processes: procs)
expect(pOnAC.estimatedHoursRemaining == nil, "AC 供电时不给续航预估")
expect(pOnBattery.note?.contains("Google Chrome") == true,
       "有高占用进程时点名该进程 [\(pOnBattery.note ?? "nil")]")
// 提示里只能出现真实读数，不能出现编造的「省 X W」
if let n = pOnBattery.note {
    expect(!n.contains("1.8") , "提示不含编造的节省瓦特数")
}
// 低于阈值时只陈述总功耗，不点名任何进程、不建议关掉它
let lightProcs = [ProcessPowerInfo(pid: 1, name: "/Applications/Google Chrome.app/Google Chrome",
                                   cpuPercent: 3.2, memoryMB: 900)]
let pLight = InsightEngine.power(data: data(from: d, onAC: false), d: d, processes: lightProcs)
expect(pLight.note != nil && pLight.note?.contains("Google Chrome") != true,
       "低占用时只报总功耗，不点名进程 [\(pLight.note ?? "nil")]")
expect(InsightEngine.power(data: data(from: d), d: d, processes: []).topConsumers.isEmpty,
       "无进程数据时不崩，top 列表为空")

// MARK: - 8) 硬件表格隐藏规则

print("── 8) 硬件表格隐藏规则")
let gFull = HardwareDetailView.build(plugged)
let gBare = HardwareDetailView.build(BatteryHardwareDetail())
expect(gFull.contains { $0.titleKey == "hw.group.charger" }, "插电时显示充电器组")
expect(!gBare.contains { $0.titleKey == "hw.group.charger" }, "空数据时充电器组整组隐藏")
expect(!gBare.contains { $0.titleKey == "hw.group.cells" }, "无电芯数据时电芯组整组隐藏")
expect(gFull.reduce(0) { $0 + $1.rows.count } > 24, "完整 fixture 字段数 > 24（真机实测 51）[\(gFull.reduce(0){$0+$1.rows.count})]")
expect(gBare.allSatisfy { !$0.rows.isEmpty }, "不出现空分组")

// MARK: - 9) SOC 历史记录

print("── 9) SOC 历史")
var h = SOCHistory()
h.record(percent: 80, cycleCount: 210, temperature: 30, isCharging: true, isFullyCharged: false, isOnAC: true)
h.record(percent: 60, cycleCount: 210, temperature: 32, isCharging: true, isFullyCharged: false, isOnAC: true)
expect(h.records.count == 1, "同一天多次采样只保留一条记录")
expect(h.records[0].minSoc == 60 && h.records[0].maxSoc == 80, "同日记录取区间 min/max")
expect(h.records[0].maxChargingTemp == 32, "充电期间取最高温")
h.record(percent: 100, cycleCount: 211, temperature: 28, isCharging: false, isFullyCharged: true, isOnAC: true)
expect(h.records[0].fullHoldSamples == 1, "满充且插电时累计满充存放采样")
expect(h.records[0].cycleCount == 211, "循环数取当日最大值")

// MARK: - 10) 官方机型规格与续航派生

print("── 10) 官方规格与续航派生")
if let spec = BatteryModelSpecification.lookup(modelIdentifier: "Mac16,12") {
    expect(abs(spec.designEnergyWh - 53.8) < 0.001, "Mac16,12 设计能量为53.8Wh")
    expect(spec.officialWebHours == 15 && spec.officialVideoHours == 18,
           "Mac16,12 官方网页/视频续航为15h/18h")
    expect(spec.testCPUCoreCount == 10 && spec.testGPUCoreCount == 8
           && spec.testMemoryGB == 16 && spec.testStorageGB == 256,
           "官方测试配置完整")
} else { expect(false, "Mac16,12 必须能命中官方规格") }
expect(BatteryModelSpecification.lookup(modelIdentifier: "UnknownMac") == nil,
       "未知机型不伪造官方规格")

var runtimeData = BatteryData()
runtimeData.modelIdentifier = "Mac16,12"
runtimeData.hardwareDetail.designCapacity = 4629
runtimeData.hardwareDetail.appleRawMaxCapacity = 4082
runtimeData.hardwareDetail.appleRawCurrentCapacity = 3322
runtimeData.hardwareDetail.presentRawFields.insert("AppleRawCurrentCapacity")
runtimeData.hardwareDetail.accumulatedSystemLoad = 1_183_465_630
runtimeData.hardwareDetail.systemLoadAccumulatorCount = 134_998
runtimeData.currentPowerWatts = 15.67
expect(abs((runtimeData.currentFullEnergyWh ?? 0) - 47.44) < 0.05,
       "当前满充能量按官方Wh与FCC比例换算")
expect(runtimeData.systemHealth == runtimeData.systemHealthPercent,
       "主数据健康度只暴露系统统一口径")
expect(abs((runtimeData.remainingEnergyWh ?? 0) - 38.61) < 0.05,
       "当前剩余能量按官方Wh与当前mAh换算")
expect(runtimeData.unplugEstimateMinutes == 148,
       "拔电预计 = 剩余Wh ÷ 当前系统功耗 [\(runtimeData.unplugEstimateMinutes ?? -1)min]")
expect(abs((runtimeData.officialImpliedPowerWatts ?? 0) - 3.587) < 0.01,
       "官方网页测试隐含平均功耗约3.59W")
expect(abs((runtimeData.sameLoadRuntimeHours ?? 0) - 13.23) < 0.05,
       "当前电池在官方相同负载下约13.2小时")
expect(abs((runtimeData.averageTelemetryPowerWatts ?? 0) - 8.7665) < 0.01,
       "累计遥测平均功耗公式正确")
expect(runtimeData.officialImpliedPower == runtimeData.officialImpliedPowerWatts
       && runtimeData.sameLoadRuntime == runtimeData.sameLoadRuntimeHours
       && runtimeData.averageTelemetryPower == runtimeData.averageTelemetryPowerWatts,
       "产品指标API与带单位别名保持同一口径")

var exaggeratedDerivedData = runtimeData
exaggeratedDerivedData.currentPowerWatts = 0.6
expect(exaggeratedDerivedData.unplugEstimateMinutes == nil,
       "推导续航超过24小时也不展示夸张结果")

runtimeData.timeRemainingMinutes = 155
runtimeData.hardwareDetail.timeRemainingRaw = 155
runtimeData.hardwareDetail.avgTimeToEmpty = 160
let runtimeSampleEnd = Date()
let stablePowers = [10.0, 12.0, 13.0, 14.0, 40.0]
let stablePoints = [
    RealtimeDataPoint(timestamp: runtimeSampleEnd.addingTimeInterval(-700),
                      voltage: 12.3, amperage: -800, power: 1,
                      temperature: 30, percent: 72),
] + stablePowers.enumerated().map { offset, power in
    RealtimeDataPoint(timestamp: runtimeSampleEnd.addingTimeInterval(Double(-30 * offset)),
                      voltage: 12.3, amperage: -800, power: power,
                      temperature: 30, percent: 72)
}
let runtimeSnapshot = DashboardMetricSnapshot(data: runtimeData, realtimeData: stablePoints)
expect(runtimeSnapshot.recentStablePowerSamples.count == 5,
       "稳健估算只采用最近10分钟的有效功耗样本")
expect(abs((runtimeSnapshot.stablePowerWatts ?? 0) - 13) < 0.001,
       "稳健功耗使用中位数，瞬时高负载不会拉偏")
expect(runtimeSnapshot.stableRuntimeMinutes == 178,
       "稳健续航 = 剩余能量 ÷ 最近10分钟功耗中位数")
expect(runtimeSnapshot.currentLoadRuntimeMinutes == 148,
       "当前负载续航继续使用此刻SystemPower")
let runtimeHelp = DashboardHelp.runtime(runtimeSnapshot)
expect(runtimeHelp.comparisonResults.map(\.id) == [
    "runtime.system", "runtime.stable", "runtime.current-load",
], "续航问号同时展示系统时间、稳健估算和当前负载估算")
expect(runtimeHelp.comparisonResults.first?.value == "2 h 35 m",
       "macOS系统时间是三项里的主要结果")
// 三张卡各自先说清「它回答什么问题」，再说机制；机制里的频次必须报电量计的
// 60 秒实测节拍，不能再报我们自己的 10 秒轮询，否则同屏两个数字互相矛盾。
let systemNote = runtimeHelp.comparisonResults.first?.note ?? ""
expect(systemNote.contains("和菜单栏同一个数字")
       && systemNote.contains("TimeRemaining / AvgTimeToEmpty")
       && systemNote.contains("电量计约 60 秒刷新一次")
       && !systemNote.contains("每 10 秒"),
       "系统时间卡先说它是菜单栏同一个数字，频次报 60 秒节拍 [\(systemNote)]")
expect(runtimeSnapshot.latestStablePowerSampleTime == runtimeSampleEnd,
       "稳健估算的读取时间取窗口内最新的有效功耗样本")
let stableNote = runtimeHelp.comparisonResults.first { $0.id == "runtime.stable" }?.note ?? ""
expect(stableNote.contains("按最近这段时间的用法还能撑多久")
       && stableNote.contains("最新样本读取于")
       && stableNote.contains("5 个有效样本"),
       "稳健估算卡先说它回答什么问题，再给样本证据 [\(stableNote)]")
let currentNote = runtimeHelp.comparisonResults.first { $0.id == "runtime.current-load" }?.note ?? ""
expect(currentNote.contains("如果一直像现在这样用")
       && currentNote.contains("最敏感")
       && currentNote.contains("秒前"),
       "当前负载卡说明它最敏感也最容易偏，并给出样本年龄 [\(currentNote)]")

let insufficientSnapshot = DashboardMetricSnapshot(
    data: runtimeData,
    realtimeData: Array(stablePoints.suffix(4))
)
expect(insufficientSnapshot.stableRuntimeMinutes == nil,
       "不足5个样本时不把瞬时读数包装成稳健估算")

var staleRuntimeData = runtimeData
staleRuntimeData.lastUpdated = Date().addingTimeInterval(-121)
let staleRuntimeSnapshot = DashboardMetricSnapshot(
    data: staleRuntimeData,
    realtimeData: stablePoints
)
expect(staleRuntimeSnapshot.currentLoadRuntimeMinutes == nil,
       "当前功耗样本超过120秒时停止当前负载预测")
let runtimeFieldExplanations = runtimeHelp.rawFields.map(\.localizedExplanation)
expect(Set(runtimeFieldExplanations).count == runtimeHelp.rawFields.count,
       "续航卡的每个底层字段都有自己的说明，不共用一句通用话术")
func runtimeFieldExplanation(_ name: String) -> String {
    runtimeHelp.rawFields.first { $0.name == name }?.localizedExplanation ?? ""
}
expect(runtimeFieldExplanation("Derived.StableWindowMedianPower").contains("中位数")
       && !runtimeFieldExplanation("Derived.StableWindowMedianPower").contains("当前"),
       "窗口功耗中位数不能被描述成当前功率")
expect(runtimeFieldExplanation("Derived.StableWindowSamples").contains("样本数"),
       "有效样本数字段说明的是样本个数，不是派生中间值")
expect(runtimeFieldExplanation("Derived.CurrentPowerSampleAge").contains("秒"),
       "功率样本年龄字段说明的是距今秒数")
expect(runtimeFieldExplanation("AppleRawCurrentCapacity").contains("mAh")
       && runtimeFieldExplanation("DesignCapacity").contains("设计容量"),
       "剩余电量原始读数与出厂设计容量分开描述")

print("── 5b) 底层字段的读取时间与更新频次")
func runtimeField(_ name: String) -> MetricRawField? {
    runtimeHelp.rawFields.first { $0.name == name }
}
expect(runtimeHelp.readAt == .ourRead(runtimeData.lastUpdated),
       "没有电量计 UpdateTime 时卡片级读取时间退回本次轮询时刻，并标明出处")
expect(runtimeField("AppleRawCurrentCapacity")?.updateClass == .live
       && runtimeField("AppleRawCurrentCapacity")?.readAt == nil,
       "IOKit 实时字段默认走卡片级读取时间")
expect(runtimeField("DesignCapacity")?.effectiveUpdateClass == .constant,
       "出厂设计容量按名字识别为固定值，不再挂读取频次（ioreg 实测 24 秒内不变）")
expect(runtimeField("AppleRawCurrentCapacity")?.effectiveUpdateClass == .live,
       "剩余电量读数不能被误判成固定值")
expect(MetricFieldFreshness.text(for: runtimeField("DesignCapacity")!,
                                 cardReadAt: .ourRead(runtimeData.lastUpdated),
                                 now: Date()) == "出厂固定值，不随使用变化",
       "固定值显示自己不随使用变化，而不是读取时间")
expect(runtimeField("ModelDesignEnergy")?.updateClass == .modelSpec,
       "内置机型规格电量不能被标成每10秒读一次的实时值")
expect(runtimeField("Derived.CurrentPowerSampleAge")?.updateClass == MetricFieldUpdateClass.untimed,
       "值本身就是读数年龄的字段不再叠加一行秒数")
expect(runtimeField("Derived.StableWindowMedianPower")?.readAt == .ourRead(runtimeSampleEnd)
       && runtimeField("Derived.StableWindowSamples")?.readAt == .ourRead(runtimeSampleEnd),
       "稳健窗口的两行用窗口内最新样本时刻，不用本次轮询时刻")

// 时间说明的三条渲染分支
let liveCaption = MetricFieldFreshness.text(
    for: runtimeField("AppleRawCurrentCapacity")!,
    cardReadAt: .ourRead(runtimeData.lastUpdated),
    now: runtimeData.lastUpdated.addingTimeInterval(3)
) ?? ""
// 频次必须报电量计的实测节拍（60 秒），不能报我们自己的轮询间隔（10 秒）——
// 两轮 5 分钟 ioreg 采样共 300 个样本，所有字段变化间隔最小 58 秒。
expect(liveCaption.contains("读取") && !liveCaption.contains("更新（")
       && liveCaption.contains("3 秒前")
       && liveCaption.contains("电量计约 60 秒刷新一次")
       && !liveCaption.contains("10 秒"),
       "文案报电量计 60 秒节拍，不报 10 秒轮询间隔 [\(liveCaption)]")
expect(MetricFieldFreshness.gaugeRefreshSeconds == 60
       && Int(BatteryService.liveRefreshInterval) == 10,
       "电量计节拍与本地轮询间隔是两个独立常量，不能互相顶替")

print("── 5b2) 分钟原始值附带小时换算，和上方结果行呼应")
// 上方主结果显示 "2 h 30 m"，字段行的 150 min 必须用同一套渲染，否则两个数字
// 看起来像两回事。
expect(runtimeField("TimeRemaining")?.value == "155 min (2 h 35 m)",
       "分钟读数附上与上方结果同格式的小时换算 [\(runtimeField("TimeRemaining")?.value ?? "nil")]")
var shortRuntimeData = runtimeData
shortRuntimeData.hardwareDetail.timeRemainingRaw = 45
let shortHelp = DashboardHelp.runtime(DashboardMetricSnapshot(data: shortRuntimeData, realtimeData: stablePoints))
expect(shortHelp.rawFields.first { $0.name == "TimeRemaining" }?.value == "45 min",
       "不足一小时不加「0 h」的噪音")
var minuteSentinelData = runtimeData
minuteSentinelData.hardwareDetail.timeRemainingRaw = 65535
let minuteSentinelHelp = DashboardHelp.runtime(DashboardMetricSnapshot(data: minuteSentinelData, realtimeData: stablePoints))
expect(minuteSentinelHelp.rawFields.first { $0.name == "TimeRemaining" }?.value == "不可用",
       "哨兵值仍然只显示不可用，不做换算")

print("── 5c) 读取时间取自电量计自报的 UpdateTime")
// 合理性闸门：坏值一律当作没有，不能硬转成 1970 年让所有读数看着无限陈旧
expect(BatteryService.gaugeDate(0) == nil
       && BatteryService.gaugeDate(-1) == nil
       && BatteryService.gaugeDate(nil) == nil
       && BatteryService.gaugeDate(1_000) == nil,
       "UpdateTime 为 0/负数/过小时视为不可用")
expect(BatteryService.gaugeDate(Int(Date().timeIntervalSince1970) + 3_600) == nil,
       "UpdateTime 落在未来一小时视为不可用（时钟异常）")
let sane = Int(Date().timeIntervalSince1970) - 30
expect(BatteryService.gaugeDate(sane).map { Int($0.timeIntervalSince1970) } == sane,
       "合理的 UpdateTime 原样转成时刻")

// 实测场景回归：电量计 15:48:45 发布，我们 15:49:29 才读到 —— 数据真实年龄 44 秒。
// 换用电量计时刻前，这里会显示「0 秒前」，那是在拿我们的动作冒充数据新鲜度。
var gaugeData = runtimeData
let pollMoment = Date()
gaugeData.lastUpdated = pollMoment
gaugeData.hardwareDetail.gaugeUpdateTime = pollMoment.addingTimeInterval(-44)
let gaugeSnapshot = DashboardMetricSnapshot(data: gaugeData, realtimeData: stablePoints)
expect(gaugeSnapshot.rawFieldReadAt == .gauge(pollMoment.addingTimeInterval(-44)),
       "有 UpdateTime 时读取时间用电量计发布时刻，并标明它来自电量计")
let gaugeHelp = DashboardHelp.runtime(gaugeSnapshot)
let gaugeCaption = MetricFieldFreshness.text(
    for: gaugeHelp.rawFields.first { $0.name == "AppleRawCurrentCapacity" }!,
    cardReadAt: gaugeHelp.readAt,
    now: pollMoment
) ?? ""
// 知道电量计相位后，有用的数字是「下次什么时候来」。但报的必须是**你能看到**的时刻，
// 不是电量计发布的时刻：电量计在 60 − 44 = 16 秒后发布，而我们 10 秒轮询一次，
// 这个新值要到第 20 秒那次轮询才会进到界面上。报 16 等于承诺一次用户看不到的刷新。
// 这就是 secondsUntilVisibleRefresh 名字里 visible 的意思，别把它改回 16。
// 上次刷新时刻必须同时保留，否则用户无法判断这批数字有多旧。
expect(gaugeCaption.contains("还有约 16 秒刷新") && gaugeCaption.contains("上次"),
       "已知相位时倒计时到下次「能看到」的刷新，并保留上次刷新时刻 [\(gaugeCaption)]")
expect(!gaugeCaption.contains("0 秒前"),
       "不能再把我们轮询到现在的 0 秒当成数据新鲜度")
// 睡眠唤醒或节拍被事件重置后，倒计时不能数成负数
let overdueCaption = MetricFieldFreshness.text(
    for: gaugeHelp.rawFields.first { $0.name == "AppleRawCurrentCapacity" }!,
    cardReadAt: .gauge(pollMoment.addingTimeInterval(-90)),
    now: pollMoment
) ?? ""
expect(overdueCaption.contains("预计随时刷新") && !overdueCaption.contains("-"),
       "超过一个节拍仍未刷新时改说随时刷新，不出现负秒数 [\(overdueCaption)]")
expect(gaugeSnapshot.currentPowerAgeSeconds >= 44,
       "功率样本年龄同样从电量计时刻起算 [\(gaugeSnapshot.currentPowerAgeSeconds)]")
// 电量计满一个周期（60 秒）+ 轮询滞后仍要留在 120 秒门槛内，否则「当前负载估算」会消失
var worstCaseData = runtimeData
worstCaseData.lastUpdated = Date()
worstCaseData.hardwareDetail.gaugeUpdateTime = Date().addingTimeInterval(-70)
let worstCase = DashboardMetricSnapshot(data: worstCaseData, realtimeData: stablePoints)
expect(worstCase.currentPowerAgeSeconds <= 120 && worstCase.currentLoadRuntimeMinutes != nil,
       "电量计 60 秒节拍 + 10 秒轮询滞后仍在 120 秒门槛内 [\(worstCase.currentPowerAgeSeconds)s]")

// 适配器身份字段不走电量计节拍：实测拔电后 2 秒内就消失
var gaugeAdapterData = runtimeData
gaugeAdapterData.isOnAC = true
gaugeAdapterData.hardwareDetail.gaugeUpdateTime = Date().addingTimeInterval(-50)
gaugeAdapterData.hardwareDetail.adapterWatts = 65
gaugeAdapterData.hardwareDetail.adapterVoltage = 20_000
gaugeAdapterData.hardwareDetail.adapterCurrent = 3_250
gaugeAdapterData.hardwareDetail.presentRawFields.insert("AdapterDetails.Watts")
let gaugeAdapterHelp = DashboardHelp.adapterPower(DashboardMetricSnapshot(data: gaugeAdapterData, realtimeData: stablePoints))
let gaugeWattsField = gaugeAdapterHelp.rawFields.first { $0.name == "AdapterDetails.Watts" }
expect(gaugeWattsField?.updateClass == .eventDriven,
       "适配器额定瓦数标为事件驱动，不挂电量计节拍")
expect(gaugeWattsField?.readAt == .ourRead(gaugeAdapterData.lastUpdated),
       "事件驱动字段用我们自己的读取时刻，不用电量计发布时刻（否则会把它标早 50 秒）")
let gaugeWattsCaption = MetricFieldFreshness.text(for: gaugeWattsField!, cardReadAt: gaugeAdapterHelp.readAt,
                                             now: gaugeAdapterData.lastUpdated) ?? ""
expect(gaugeWattsCaption.contains("插拔时立即变化") && !gaugeWattsCaption.contains("电量计"),
       "适配器字段说明插拔即时生效，不提电量计 [\(gaugeWattsCaption)]")
expect(runtimeField("PackReserve") == nil, "PackReserve 不在续航卡，固定值判定改用直接构造验证")
expect(MetricRawField(name: "PackReserve", value: "127").effectiveUpdateClass == .constant,
       "PackReserve 按实测（两轮共 600 秒恒定）识别为出厂固定值")
expect(MetricRawField(name: "BatteryData.Qmax", value: "4595").effectiveUpdateClass == .live,
       "Qmax 是电量计学习值，长期会变，不能标成固定值")

// 插电时系统结构性不给值，要说明原因而不是让「不可用」看起来像读取失败
var acRuntimeData = runtimeData
acRuntimeData.isOnAC = true
acRuntimeData.hardwareDetail.timeRemainingRaw = 65535
let acHelp = DashboardHelp.runtime(DashboardMetricSnapshot(data: acRuntimeData, realtimeData: stablePoints))
let acTimeField = acHelp.rawFields.first { $0.name == "TimeRemaining" }
expect(acTimeField?.availability == .notProvidedOnAC, "插电时 TimeRemaining 标记为系统不提供")
let acCaption = MetricFieldFreshness.text(for: acTimeField!, cardReadAt: .ourRead(acRuntimeData.lastUpdated),
                                          now: acRuntimeData.lastUpdated) ?? ""
expect(acCaption.contains("插电时系统不提供此值") && !acCaption.contains("刷新一次"),
       "插电不可用时说明原因，且不再提刷新频次（没有值就谈不上频次）[\(acCaption)]")
let batteryTimeField = runtimeField("TimeRemaining")
expect(batteryTimeField?.availability == nil,
       "拔电时 TimeRemaining 不带不可用标记")
expect(MetricFieldFreshness.text(for: runtimeField("ModelDesignEnergy")!,
                                 cardReadAt: .ourRead(runtimeData.lastUpdated),
                                 now: Date()) == "内置机型规格，不随时间变化",
       "机型规格字段说明自己不随时间变化")
expect(MetricFieldFreshness.text(for: runtimeField("Derived.CurrentPowerSampleAge")!,
                                 cardReadAt: .ourRead(runtimeData.lastUpdated),
                                 now: Date()) == nil,
       "标记为 untimed 的字段不渲染时间行")
let noClockField = MetricRawField(name: "X", value: "1", readAt: nil)
expect(MetricFieldFreshness.text(for: noClockField, cardReadAt: nil, now: Date()) == nil,
       "拿不到任何读取时间时整行不显示，不编造时间")

// 秒数分档边界
expect(MetricFieldFreshness.ageText(seconds: 0) == "0 秒"
       && MetricFieldFreshness.ageText(seconds: 59) == "59 秒"
       && MetricFieldFreshness.ageText(seconds: 60) == "1 分钟"
       && MetricFieldFreshness.ageText(seconds: 3599) == "59 分钟"
       && MetricFieldFreshness.ageText(seconds: 3600) == "1 小时",
       "秒/分钟/小时分档在 60 与 3600 秒处切换")
expect(MetricFieldFreshness.seconds(from: runtimeData.lastUpdated,
                                    to: runtimeData.lastUpdated.addingTimeInterval(-5)) == 0,
       "时钟回拨时年龄取 0，不出现负秒数")
let staleCurrentNote = DashboardHelp.runtime(staleRuntimeSnapshot)
    .comparisonResults.first { $0.id == "runtime.current-load" }?.note ?? ""
expect(staleCurrentNote.contains("上次读取于") && staleCurrentNote.contains("已过"),
       "样本过期时备注改说上次读取时间和已过秒数 [\(staleCurrentNote)]")

var pluggedRuntimeData = runtimeData
pluggedRuntimeData.isOnAC = true
let pluggedHelp = DashboardHelp.runtime(
    DashboardMetricSnapshot(data: pluggedRuntimeData, realtimeData: stablePoints)
)
expect(pluggedHelp.comparisonResults.first?.value == "不可用"
       && pluggedHelp.comparisonResults.dropFirst().allSatisfy { $0.value != "—" },
       "插电时系统时间明确不可用，但两项拔电计算值仍可对照")
expect(pluggedHelp.comparisonResults.first?.note.contains("当前接电") == true
       && pluggedHelp.comparisonResults.first?.note.contains("不提供放电剩余时间") == true,
       "插电不可用时备注明确说明状态和原因")

var sentinelRuntimeData = pluggedRuntimeData
sentinelRuntimeData.hardwareDetail.timeRemainingRaw = 65_535
sentinelRuntimeData.hardwareDetail.avgTimeToEmpty = 65_535
let sentinelHelp = DashboardHelp.runtime(
    DashboardMetricSnapshot(data: sentinelRuntimeData, realtimeData: stablePoints)
)
expect(sentinelHelp.comparisonResults.first?.value == "不可用",
       "无效实时字段不再回填历史系统时间")
expect(sentinelHelp.rawFields.prefix(2).allSatisfy {
    $0.value == "不可用" && $0.unit.isEmpty
} && !sentinelHelp.substitution.contains("65535"),
"极限原始值只显示不可用，不再暴露65535")
expect(sentinelHelp.comparisonResults.first?.note.contains("2 h 28 m") == true
       && sentinelHelp.comparisonResults.first?.note.contains("仅作拔电参考") == true,
       "接电时系统时间不可用，并把实测功耗结果明确标成拔电参考")

var exaggeratedRuntimeData = runtimeData
exaggeratedRuntimeData.isOnAC = false
exaggeratedRuntimeData.timeRemainingMinutes = 62_840
exaggeratedRuntimeData.hardwareDetail.timeRemainingRaw = 62_840
exaggeratedRuntimeData.hardwareDetail.avgTimeToEmpty = 65_535
let exaggeratedHelp = DashboardHelp.runtime(
    DashboardMetricSnapshot(data: exaggeratedRuntimeData, realtimeData: stablePoints)
)
expect(exaggeratedHelp.comparisonResults.first?.value == "不可用",
       "超过24小时的实时系统值不显示成夸张时长")
expect(!exaggeratedHelp.substitution.contains("62840"),
       "公式代入区也不暴露超过24小时的极端原始数")

// MARK: - 10.1) 四层系统数据的类型与异常规则

print("── 10.1) 四层系统数据类型与异常规则")
let numericZero = SystemDataCollector.normalizedValueForTesting(NSNumber(value: 0))
expect(numericZero.display == "0" && numericZero.type == "Integer",
       "NSNumber(0) 保持整数，不能误桥成 false")
let boolFalse = SystemDataCollector.normalizedValueForTesting(kCFBooleanFalse as Any)
expect(boolFalse.display == "false" && boolFalse.type == "Boolean",
       "CFBoolean(false) 保持布尔类型")
expect(SystemDataCollector.anomalyLevelForTesting(
        path: "PermanentFailureStatus", value: NSNumber(value: 1)) == 3,
       "永久故障非零进入严重异常")
expect(SystemDataCollector.anomalyLevelForTesting(
        path: "BatteryData.CellVoltage", value: [4300, 4230, 4290]) == 2,
       "电芯压差超过50mV进入警告")
expect(SystemDataCollector.anomalyLevelForTesting(
        path: "Amperage", value: NSNumber(value: -1200)) == 0,
       "正常负放电电流不误报异常")
expect(BatteryService.liveRefreshInterval == 10
       && ProcessMonitorService.liveRefreshInterval == 10,
       "功率、字段与进程上下文统一每10秒刷新")
expect(ProcessMonitorService.refreshInterval(hasHighFrequencyConsumer: true) == 10
       && ProcessMonitorService.refreshInterval(hasHighFrequencyConsumer: false) == 60,
       "进程明细可见时10秒刷新，全部隐藏时降到60秒")
expect(!ProcessMonitorService.shouldResetBaseline(lastSamplingStartedAt: 100,
                                                  nextSamplingStartedAt: 250)
       && ProcessMonitorService.shouldResetBaseline(lastSamplingStartedAt: 100,
                                                    nextSamplingStartedAt: 251),
       "采样间隔超过150秒后重建CPU基线，不把暂停期平均值冒充当前值")

let idleApps = [
    ProcessPowerInfo(pid: 101, name: "Notes", cpuPercent: 0, memoryMB: 80),
    ProcessPowerInfo(pid: 102, name: "Safari", cpuPercent: 0, memoryMB: 420,
                     isForeground: true),
    ProcessPowerInfo(pid: 103, name: "Preview", cpuPercent: 0, memoryMB: 110),
]
let rankedIdleApps = ProcessPowerInfo.rankedForDisplay(idleApps, limit: 3)
expect(rankedIdleApps.count == 3,
       "空闲应用的真实0% CPU样本仍保留，不能被阈值清空")
expect(rankedIdleApps.first?.displayName == "Safari",
       "CPU相同时当前前台应用优先展示")
let mixedApps = idleApps + [
    ProcessPowerInfo(pid: 104, name: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                     cpuPercent: 8.4, memoryMB: 650)
]
expect(ProcessPowerInfo.rankedForDisplay(mixedApps, limit: 3).first?.displayName == "Google Chrome",
       "真实CPU较高的可识别应用排在首位")
expect(ProcessMonitorService.sanitizedCPUPercent(.nan) == 0
       && ProcessMonitorService.sanitizedCPUPercent(-12) == 0,
       "进程采样遇到非有限值或负CPU时归零")
expect(ProcessMonitorService.sanitizedCPUPercent(9_999, logicalCoreCount: 8) == 800,
       "进程CPU按逻辑核心数限制异常上界")

// pti_total_user/system 是 mach absolute time tick，不是纳秒。传固定 timebase 断言，
// 这样测试结果不依赖跑测试那台机器的架构。
// Apple Silicon: tbfrequency 24 MHz ⇒ numer/denom = 125/3 ⇒ 1 tick = 41.666… ns
let appleSiliconTicksToNs = 1_000.0 / 24.0
let oneCoreThreeSeconds = ProcessMonitorService.cpuPercent(
    ticksDelta: 72_000_000, seconds: 3, ticksToNanoseconds: appleSiliconTicksToNs)
expect(abs(oneCoreThreeSeconds - 100) < 0.01,
       "24MHz timebase 下单核满载3秒=100% [\(oneCoreThreeSeconds)]")
// 同一批 tick 若当成纳秒处理就是 2.4%，正是修复前的症状 —— 锁住这个回归
expect(abs(ProcessMonitorService.cpuPercent(ticksDelta: 72_000_000, seconds: 3,
                                            ticksToNanoseconds: 1) - 2.4) < 0.01,
       "把 tick 当纳秒会低估成 2.4%，这是修复前的错误行为")
let intelOneCore = ProcessMonitorService.cpuPercent(
    ticksDelta: 3_000_000_000, seconds: 3, ticksToNanoseconds: 1)
expect(abs(intelOneCore - 100) < 0.01,
       "Intel timebase(1:1) 下单核满载3秒=100% [\(intelOneCore)]")
expect(ProcessMonitorService.cpuPercent(ticksDelta: 100, seconds: 0) == 0
       && ProcessMonitorService.cpuPercent(ticksDelta: 100, seconds: -1) == 0,
       "采样间隔非正时不产生无穷大")
expect(ProcessMonitorService.machTicksToNanoseconds > 0,
       "本机 timebase 换算系数有效 [\(ProcessMonitorService.machTicksToNanoseconds)]")

// 显示名只剥尾部 .app，不做全局子串替换（否则 com.apple.* 会被打烂）
expect(ProcessPowerInfo(pid: 1, name: "com.apple.WebKit.WebContent",
                        cpuPercent: 1, memoryMB: 1).displayName == "com.apple.WebKit.WebContent",
       "反向域名式进程名不被 .app 替换打烂")
expect(ProcessPowerInfo(pid: 1, name: "/Applications/Safari.app",
                        cpuPercent: 1, memoryMB: 1).displayName == "Safari",
       "尾部 .app 后缀正常剥离")

// 进度条绝对刻度：满格 = 占满一个核，不再按列表最大值归一化
expect(ProcessRow.barFraction(cpuPercent: 1.7) < 0.02,
       "空闲进程画短条，不再因为是列表最大值就画满格")
expect(ProcessRow.barFraction(cpuPercent: 100) == 1
       && ProcessRow.barFraction(cpuPercent: 850) == 1,
       "达到或超过单核满载时封顶在满格")
expect(ProcessRow.barFraction(cpuPercent: .nan) == 0
       && ProcessRow.barFraction(cpuPercent: -5) == 0,
       "非有限值和负值不产生异常条宽")
expect(ProcessRow.cpuText(412.34).contains("412") && !ProcessRow.cpuText(412.34).contains(".3"),
       "三位数读数去掉小数位以免撑爆固定宽度 [\(ProcessRow.cpuText(412.34))]")

// 进程归组：把子进程折进最近的祖先 GUI app
func tableEntry(_ pid: Int32, _ ppid: Int32, _ comm: String) -> ProcessTable.Entry {
    ProcessTable.Entry(pid: pid, ppid: ppid, comm: comm, startTime: 1_785_776_700)
}
// Chromium 式 fork 树：Chrome 主进程(1527) → 三个 helper
// Terminal(55435) → zsh(75268) → claude(75285)，跨两层也要归到 Terminal
// com.apple.WebKit.WebContent(900) ppid 是 1，归不进任何 app —— 实测本机 458/547 都是这样
// 自己(4460) 和自己的子进程(4461) 整棵子树必须消失
let fixtureTable = [
    tableEntry(1527, 1, "Google Chrome"),
    tableEntry(1535, 1527, "Google Chrome He"),
    tableEntry(1536, 1527, "Google Chrome He"),
    tableEntry(1537, 1535, "Google Chrome He"),
    tableEntry(55435, 1, "Terminal"),
    tableEntry(75268, 55435, "zsh"),
    tableEntry(75285, 75268, "claude"),
    tableEntry(900, 1, "com.apple.WebKit.WebContent"),
    tableEntry(4460, 1, "BatteryMonitor"),
    tableEntry(4461, 4460, "xpcproxy"),
]
let fixtureRoots = ProcessTable.rollUp(entries: fixtureTable,
                                       appPids: [1527, 55435, 4460],
                                       excludingSubtreeOf: 4460)
expect(fixtureRoots[1535] == 1527 && fixtureRoots[1536] == 1527 && fixtureRoots[1537] == 1527,
       "Chromium 式 helper（含隔一层的孙进程）全部折进 Chrome 主进程")
expect(fixtureRoots[75285] == 55435 && fixtureRoots[75268] == 55435,
       "跨 zsh 两层的 claude 归到 Terminal [\(String(describing: fixtureRoots[75285]))]")
expect(fixtureRoots[900] == 900,
       "ppid==1 的 XPC helper 自己成组，不硬塞给某个 app")
expect(fixtureRoots[4460] == nil && fixtureRoots[4461] == nil,
       "本进程整棵子树被剪掉，不把自己的采样开销算进排行")
expect(fixtureRoots[1527] == 1527 && fixtureRoots[55435] == 55435,
       "app 主进程自己就是组根")

// ppid 成环和自环必须终止，不能挂死采样线程
let cyclicTable = [tableEntry(10, 11, "a"), tableEntry(11, 10, "b"), tableEntry(0, 0, "kernel_task")]
let cyclicRoots = ProcessTable.rollUp(entries: cyclicTable, appPids: [], excludingSubtreeOf: 99999)
expect(cyclicRoots.count == 3 && cyclicRoots[10] == 10 && cyclicRoots[0] == 0,
       "ppid 成环/自环时归组终止且每个进程自成一组")
expect(ProcessTable.rollUp(entries: [], appPids: [1], excludingSubtreeOf: 1).isEmpty,
       "空进程表不崩")

// groupKey 决定 SwiftUI 行身份，必须稳定且唯一
let sameNameA = ProcessPowerInfo(pid: 10, name: "claude", cpuPercent: 1, memoryMB: 1)
let sameNameB = ProcessPowerInfo(pid: 11, name: "claude", cpuPercent: 1, memoryMB: 1)
expect(sameNameA.id != sameNameB.id,
       "未指定 groupKey 时同名进程的行身份仍然唯一（默认走 pid，不走 name）")
let aggregated = ProcessPowerInfo(pid: 1527, name: "/Applications/Google Chrome.app",
                                  cpuPercent: 16.1, memoryMB: 2048,
                                  groupKey: "app:com.google.Chrome",
                                  processCount: 21, topChildName: "Google Chrome Helper (Renderer)")
expect(aggregated.id == "app:com.google.Chrome" && aggregated.processCount == 21
       && aggregated.topChildName == "Google Chrome Helper (Renderer)",
       "聚合行携带 groupKey / 进程数 / 最重子进程名")
expect(ProcessPowerInfo(pid: 1, name: "x", cpuPercent: 1, memoryMB: 1, processCount: 0).processCount == 1,
       "进程数下界为 1，不出现 0 个进程的行")

// 全机 CPU：整机口径 vs 每核口径。混算会让「未归因负载」恒为 0
let loadA = SystemCPULoad.Sample(user: 1000, system: 500, idle: 8500, nice: 0)
let loadB = SystemCPULoad.Sample(user: 1200, system: 600, idle: 8700, nice: 0)
let busy = SystemCPULoad.busyPercent(from: loadA, to: loadB)
// Δuser 200 + Δsys 100 = 300 忙，Δidle 200 ⇒ 300/500 = 60%
expect(busy != nil && abs(busy! - 60) < 0.01, "整机忙碌 = 非 idle tick / 总 tick [\(busy ?? -1)]")
expect(SystemCPULoad.busyPercent(from: loadA, to: loadA) == nil,
       "两次快照之间 tick 没动时返回 nil，不显示 0%")
// natural_t 是 UInt32，约 50 天 uptime 后回绕；差值必须用 &- 才不会算出天文数字
let nearMax = SystemCPULoad.Sample(user: UInt32.max - 100, system: 0, idle: 0, nice: 0)
let wrapped = SystemCPULoad.Sample(user: 99, system: 0, idle: 101, nice: 0)
let wrapBusy = SystemCPULoad.busyPercent(from: nearMax, to: wrapped)
expect(wrapBusy != nil && abs(wrapBusy! - 66.4) < 0.5,
       "UInt32 回绕时差值仍然正确（200 忙 / 301 总）[\(wrapBusy ?? -1)]")

// 这是原方案里的真错误：10 核机上「整机 30%」减「Chrome 300%」会得负数
expect(abs(SystemCPULoad.machinePercent(perCorePercent: 300, coreCount: 10) - 30) < 0.01,
       "每核 300%（占满 3 个核）在 10 核机上等于整机 30%")
expect(SystemCPULoad.machinePercent(perCorePercent: 300, coreCount: 0) <= 100,
       "核心数为 0 时不除零、不超过 100%")
let snapshot10 = SystemCPUSnapshot(machineBusy: 28.0, visiblePerCorePercent: 74.0, coreCount: 10)
expect(abs(snapshot10.visiblePercent - 7.4) < 0.01,
       "可读进程每核合计 74% → 整机 7.4% [\(snapshot10.visiblePercent)]")
expect(snapshot10.systemPercent != nil && abs(snapshot10.systemPercent! - 20.6) < 0.01,
       "未归因负载 = 整机 28.0 − 可读 7.4 = 20.6 [\(String(describing: snapshot10.systemPercent))]")
// 换算前后必须都不出现负数：可见合计可能因为采样窗口错位略超整机
let overshoot = SystemCPUSnapshot(machineBusy: 5.0, visiblePerCorePercent: 900.0, coreCount: 10)
expect(overshoot.systemPercent == 0, "可读合计超过整机时未归因负载夹到 0，不显示负数")
expect(SystemCPUSnapshot(machineBusy: nil, visiblePerCorePercent: 74, coreCount: 10).systemPercent == nil,
       "还没有整机读数时未归因负载也是 nil，UI 显示「—」")
expect(SystemCPUSnapshot.unavailable.machineBusyPercent == nil,
       "首次采样前整机读数不可用")

// 副标题：聚合行报「最重子进程 · 进程数」，单进程行只报内存
let grouped = ProcessPowerInfo(pid: 55435, name: "/Applications/Utilities/Terminal.app",
                               cpuPercent: 31.6, memoryMB: 512,
                               groupKey: "app:com.apple.Terminal",
                               processCount: 10, topChildName: "claude")
expect(ProcessRow.subtitle(for: grouped).contains("claude")
       && ProcessRow.subtitle(for: grouped).contains("10"),
       "聚合行副标题点名最重子进程和进程数 [\(ProcessRow.subtitle(for: grouped))]")
let groupedNoChild = ProcessPowerInfo(pid: 1, name: "/Applications/Foo.app", cpuPercent: 1,
                                      memoryMB: 100, processCount: 4)
expect(!ProcessRow.subtitle(for: groupedNoChild).contains("PID")
       && ProcessRow.subtitle(for: groupedNoChild).contains("4"),
       "无够重子进程时只报进程数，且不再显示无意义的 PID [\(ProcessRow.subtitle(for: groupedNoChild))]")
let single = ProcessPowerInfo(pid: 1, name: "/Applications/Foo.app", cpuPercent: 1, memoryMB: 100)
expect(!ProcessRow.subtitle(for: single).contains("1 "),
       "单进程行不硬凑「1 个进程」这种废话 [\(ProcessRow.subtitle(for: single))]")

print("── 10b) 外观与菜单栏配置持久化")
let preferenceSuiteName = "com.stephen.BatteryMonitor.tests.presentation"
let preferenceDefaults = UserDefaults(suiteName: preferenceSuiteName)!
preferenceDefaults.removePersistentDomain(forName: preferenceSuiteName)

let newInstallFieldPreferences = SystemFieldDisplaySettings(defaults: preferenceDefaults)
expect(!newInstallFieldPreferences.showSystemFieldNames,
       "新安装没有历史值时默认隐藏系统字段名称")
preferenceDefaults.set("legacy-install", forKey: "app.migration.fixture")
expect(!SystemFieldDisplaySettings(defaults: preferenceDefaults).showSystemFieldNames,
       "旧版本升级但没有该键时同样默认关闭")
newInstallFieldPreferences.setShowSystemFieldNames(true)
expect(SystemFieldDisplaySettings(defaults: preferenceDefaults).showSystemFieldNames,
       "开启系统字段名称后由新实例恢复")
newInstallFieldPreferences.setShowSystemFieldNames(false)
expect(!SystemFieldDisplaySettings(defaults: preferenceDefaults).showSystemFieldNames,
       "再次关闭系统字段名称后也持久化")

let rawSystemIdentifier = "AppleRawCurrentCapacity"
let friendlySystemIdentifier = "当前容量"
expect(SystemFieldPresentation.fieldLabel(
    rawName: rawSystemIdentifier,
    friendlyName: friendlySystemIdentifier,
    showRaw: false
) == friendlySystemIdentifier,
       "关闭时字段列只显示本地化含义")
expect(SystemFieldPresentation.fieldLabel(
    rawName: rawSystemIdentifier,
    friendlyName: friendlySystemIdentifier,
    showRaw: true
) == rawSystemIdentifier,
       "开启时恢复原始字段名称")
let hiddenSearch = SystemFieldPresentation.searchableText(
    rawName: "AppleSmartBattery AppleRawCurrentCapacity",
    visibleParts: [friendlySystemIdentifier, "4629", "mAh"],
    showRaw: false
)
let rawSearch = SystemFieldPresentation.searchableText(
    rawName: "AppleSmartBattery AppleRawCurrentCapacity",
    visibleParts: [friendlySystemIdentifier, "4629", "mAh"],
    showRaw: true
)
expect(!hiddenSearch.contains("applesmartbattery")
       && !hiddenSearch.contains("applerawcurrentcapacity"),
       "关闭时技术表搜索索引不包含隐藏字段和数据源")
expect(rawSearch.contains("applesmartbattery")
       && rawSearch.contains("applerawcurrentcapacity"),
       "开启时技术表恢复原始字段搜索")
expect(SystemFieldPresentation.detail(
    meaning: friendlySystemIdentifier,
    note: "IOPowerSources 中的 AppleRawCurrentCapacity 原始读数",
    rawFieldNames: [rawSystemIdentifier]
) == friendlySystemIdentifier,
       "关闭时说明包含底层标识会回退到友好含义")
expect(SystemFieldPresentation.formula(
    "AppleRawCurrentCapacity ÷ AppleRawMaxCapacity",
    showRaw: false
) == dashboardText("p.system_field_formula_alias"),
       "关闭时原始公式改为中性说明")
expect(SystemFieldPresentation.substitution(
    "AppleRawCurrentCapacity → 3977 mAh",
    showRaw: false
) == dashboardText("p.system_field_substitution_alias"),
       "关闭时代入过程改为当前系统读数说明")
let friendlyDischargeFormula = "discharge rate = (window-start capacity − current capacity) ÷ current full-charge capacity ÷ elapsed minutes × 100"
let friendlyDischargeSubstitution = "(1767 − 1672) ÷ 4072 ÷ 4.0 × 100 = 0.58 %/min"
expect(SystemFieldPresentation.formula(friendlyDischargeFormula, showRaw: false)
       == friendlyDischargeFormula
       && SystemFieldPresentation.substitution(friendlyDischargeSubstitution, showRaw: false)
       == friendlyDischargeSubstitution,
       "关闭底层字段名时仍展示不含实现标识的用户公式和数字代入")
expect(SystemFieldPresentation.source(
    "AppleSmartBattery IOKit live snapshot",
    rawFieldNames: [rawSystemIdentifier],
    showRaw: false
) == dashboardText("p.system_field_source_alias"),
       "关闭时来源说明不泄露结构化底层标识")
let ordinaryBrandProse = "Apple 对电池寿命的公开说明"
expect(SystemFieldPresentation.source(
    ordinaryBrandProse,
    rawFieldNames: [],
    showRaw: false
) == ordinaryBrandProse,
       "普通品牌说明不属于该开关范围，不被误改")
let technicalSummary = "BatteryData.SystemPower 优先；缺失时退回 SystemLoad。Apple 对电池寿命的说明保持原文。"
let hiddenTechnicalSummary = SystemFieldPresentation.explanatoryText(
    technicalSummary,
    rawFieldNames: ["BatteryData.SystemPower", "PowerTelemetryData.SystemLoad"],
    showRaw: false
)
expect(!hiddenTechnicalSummary.contains("BatteryData.SystemPower")
       && !hiddenTechnicalSummary.contains("SystemLoad")
       && hiddenTechnicalSummary.contains("Apple"),
       "关闭时帮助摘要只替换结构化底层标识，普通品牌词保留")
expect(SystemFieldPresentation.explanatoryText(
    technicalSummary,
    rawFieldNames: ["BatteryData.SystemPower", "PowerTelemetryData.SystemLoad"],
    showRaw: true
) == technicalSummary,
       "开启时帮助摘要完全恢复当前原文")
expect(SystemFieldPresentation.sourceName(
    rawName: "AppleSmartBattery",
    friendlyKey: "p.system_source_battery_controller",
    showRaw: false
) == dashboardText("p.system_source_battery_controller"),
       "关闭时数据源标签改为中性名称")
expect(SystemFieldPresentation.formula(
    "AppleRawCurrentCapacity ÷ AppleRawMaxCapacity",
    showRaw: true
) == "AppleRawCurrentCapacity ÷ AppleRawMaxCapacity"
       && SystemFieldPresentation.sourceName(
        rawName: "AppleSmartBattery",
        friendlyKey: "p.system_source_battery_controller",
        showRaw: true
       ) == "AppleSmartBattery",
       "开启时公式和来源标签保持原有技术样式")

let appearancePreferences = AppearanceSettings(defaults: preferenceDefaults, defaultMode: .light)
expect(appearancePreferences.mode == .light
       && preferenceDefaults.string(forKey: "app.appearance.mode") == AppearanceMode.light.rawValue,
       "首次启动把系统外观解析成可见的浅色或深色选项")
appearancePreferences.select(.dark)
expect(AppearanceSettings(defaults: preferenceDefaults).mode == .dark,
       "深色外观选择可持久化并由新实例恢复")
appearancePreferences.select(.light)
expect(AppearanceSettings(defaults: preferenceDefaults).mode == .light,
       "浅色外观选择可覆盖深色并持久化")
preferenceDefaults.set(AppearanceMode.system.rawValue, forKey: "app.appearance.mode")
let migratedAppearance = AppearanceSettings(defaults: preferenceDefaults, defaultMode: .dark)
expect(migratedAppearance.mode == .dark
       && preferenceDefaults.string(forKey: "app.appearance.mode") == AppearanceMode.dark.rawValue,
       "旧版跟随系统偏好会迁移成当前系统对应的具体颜色")

let menuPreferences = MenuBarSettings(defaults: preferenceDefaults)
expect(menuPreferences.secondaryMetric == .runtime,
       "顶部状态栏默认显示电量 + 剩余时间")
expect(menuPreferences.visibleMetrics == MenuBarSettings.defaultVisibleMetrics,
       "菜单栏弹层默认指标顺序稳定")
expect(menuPreferences.visibleTrendMetrics == MenuBarSettings.defaultVisibleTrendMetrics,
       "动态趋势默认显示功率、续航和电流")
menuPreferences.selectSecondaryMetric(.power)
menuPreferences.setVisible(.runtime, visible: false)
menuPreferences.move(.health, by: -2)
menuPreferences.move(.cycles, to: 0)
menuPreferences.setTrendVisible(.runtime, visible: false)
menuPreferences.moveTrend(.current, to: 0)
let restoredMenuPreferences = MenuBarSettings(defaults: preferenceDefaults)
expect(restoredMenuPreferences.secondaryMetric == .power,
       "顶部第二指标可切换为当前功率并持久化")
expect(!restoredMenuPreferences.visibleMetrics.contains(.runtime)
       && restoredMenuPreferences.visibleMetrics.first == .cycles
       && restoredMenuPreferences.visibleMetrics.firstIndex(of: .health) == 2,
       "弹层指标可隐藏、按钮移动与拖放移动，并保持用户顺序")
expect(restoredMenuPreferences.visibleTrendMetrics == [.current, .power],
       "动态趋势可删除、拖放调整顺序，并保持用户设置")
restoredMenuPreferences.setTrendVisible(.current, visible: false)
restoredMenuPreferences.setTrendVisible(.power, visible: false)
expect(MenuBarSettings(defaults: preferenceDefaults).visibleTrendMetrics.isEmpty,
       "删除全部动态趋势后仍保持空列表，不会在下次打开时意外恢复")
restoredMenuPreferences.resetTrends()
expect(MenuBarSettings(defaults: preferenceDefaults).visibleTrendMetrics == MenuBarSettings.defaultVisibleTrendMetrics,
       "动态趋势为空时可恢复默认列表")

DashboardNavigation.shared.destination = .settings
expect(DashboardNavigation.shared.destination == .settings,
       "添加更多指标可把完整看板直接导航到设置页")
DashboardNavigation.shared.destination = .overview
preferenceDefaults.removePersistentDomain(forName: preferenceSuiteName)

print("── 10c) 主指标图标语义与系统兼容")
let metricIcons = BatteryMetricIcon.allCases
expect(metricIcons.count == Set(metricIcons.map(\.symbol)).count,
       "主指标各自使用可辨识的独立 SF Symbol")
let unavailableMetricSymbols = metricIcons.filter {
    NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) == nil
}
expect(unavailableMetricSymbols.isEmpty,
       "所有主指标图标均能由当前 macOS 解析\(unavailableMetricSymbols.isEmpty ? "" : "：\(unavailableMetricSymbols.map(\.rawValue))")")
let unavailableFallbackSymbols = metricIcons.filter {
    NSImage(systemSymbolName: $0.fallbackSymbol, accessibilityDescription: nil) == nil
}
expect(unavailableFallbackSymbols.isEmpty,
       "macOS 14 兼容回退图标不会留下空白占位\(unavailableFallbackSymbols.isEmpty ? "" : "：\(unavailableFallbackSymbols.map(\.rawValue))")")
expect(MenuBarMetric.allCases.allSatisfy { $0.symbol == $0.icon.symbol },
       "菜单栏、总览与详情页共用同一套指标图标映射")

// MARK: - 11) 系统时间与功耗口径

print("── 11) 系统时间与功耗口径")
expect(BatteryService.preferredSystemTimeRemaining(isOnAC: false,
        timeRemaining: 148, avgTimeToEmpty: 150) == 148,
       "电池供电优先TimeRemaining")
expect(BatteryService.preferredSystemTimeRemaining(isOnAC: false,
        timeRemaining: 65_535, avgTimeToEmpty: 150) == 150,
       "TimeRemaining=65535时退到有效AvgTimeToEmpty")
expect(BatteryService.preferredSystemTimeRemaining(isOnAC: false,
        timeRemaining: 1_441, avgTimeToEmpty: 150) == 150,
       "超过24小时的TimeRemaining退到可信AvgTimeToEmpty")
expect(BatteryService.preferredSystemTimeRemaining(isOnAC: false,
        timeRemaining: 0, avgTimeToEmpty: 65_535) == nil,
       "0与65535都不是有效分钟")
expect(BatteryService.preferredSystemTimeRemaining(isOnAC: true,
        timeRemaining: 148, avgTimeToEmpty: 150) == nil,
       "插电时不把电量计值作为系统剩余续航")

let persistenceBase = Date(timeIntervalSince1970: 1_000)
expect(!BatteryService.shouldPersistRuntimeHistory(
    dirty: false, lastSaved: nil, now: persistenceBase),
       "没有新续航样本时不落盘")
expect(BatteryService.shouldPersistRuntimeHistory(
    dirty: true, lastSaved: nil, now: persistenceBase),
       "首次有效续航样本及时落盘")
expect(!BatteryService.shouldPersistRuntimeHistory(
    dirty: true, lastSaved: persistenceBase, now: persistenceBase.addingTimeInterval(299)),
       "五分钟内的新样本只留在内存，避免频繁写盘")
expect(BatteryService.shouldPersistRuntimeHistory(
    dirty: true, lastSaved: persistenceBase, now: persistenceBase.addingTimeInterval(300)),
       "累计五分钟后批量持久化续航历史")
expect(BatteryService.shouldPersistRuntimeHistory(
    dirty: true, lastSaved: persistenceBase, now: persistenceBase, force: true),
       "暂停或退出时强制冲刷未保存续航历史")

var powerDetail = BatteryHardwareDetail()
powerDetail.systemPowerWatts = 15.67
powerDetail.systemLoad = 22_568
expect(abs(BatteryService.preferredPowerWatts(hardwareDetail: powerDetail,
        amperage: -1307, voltage: 12.306) - 15.67) < 0.001,
       "功耗首选BatteryData.SystemPower")
powerDetail.systemPowerWatts = 0
expect(abs(BatteryService.preferredPowerWatts(hardwareDetail: powerDetail,
        amperage: -1307, voltage: 12.306) - 22.568) < 0.001,
       "SystemPower缺失时使用SystemLoad")
powerDetail.systemLoad = 0
expect(abs(BatteryService.preferredPowerWatts(hardwareDetail: powerDetail,
        amperage: -1307, voltage: 12.306) - 16.083) < 0.01,
       "两种系统功耗都缺失时才用I×V")

// MARK: - 12) 新增IOKit原始字段解析

print("── 12) 新增IOKit原始字段解析")
var batteryDictionary: [String: Any] = [
    "CellVoltage": [4113, 4106, 4101], "Qmax": [4595, 4631, 4661],
    "WeightedRa": [88, 101, 108], "PresentDOD": [22, 22, 22],
    "CellWom": [0, 0], "ChemicalWeightedRa": 0,
    "FccComp1": 4082, "FccComp2": 4082,
    "ChemID": 29961, "AlgoChemID": 29961,
    "ManufactureDate": 58_485_394_912_051, "DateOfFirstUse": 0,
    "QmaxDisqualificationReason": 0, "SystemPower": 15.67,
]
for i in 0..<15 { batteryDictionary[String(format: "Ra%02d", i)] = 70 + i }
let registry: [String: Any] = [
    "CycleCount": 211, "DesignCapacity": 4629, "DesignCycleCount9C": 1000,
    "NominalChargeCapacity": 4209, "AppleRawMaxCapacity": 4082,
    "AppleRawCurrentCapacity": 3322, "PackReserve": 127,
    "CurrentCapacity": 86, "MaxCapacity": 100,
    "TimeRemaining": 148, "AvgTimeToEmpty": 150, "AvgTimeToFull": 65_535,
    "BatteryInvalidWakeSeconds": 30,
    "Voltage": 12319, "AppleRawBatteryVoltage": 12318, "Temperature": 3089,
    "VirtualTemperature": 3124,
    "BatteryInstalled": true, "built-in": true,
    "BatteryData": batteryDictionary,
    "PowerTelemetryData": [
        "SystemLoad": 22_568, "BatteryPower": -22_568,
        "SystemPowerIn": 65_000, "VoltageIn": 20_000, "CurrentIn": 3_250,
        "AdapterEfficiencyLoss": 0,
        "AccumulatedSystemLoad": 1_183_465_630,
        "SystemPowerInAccumulatorCount": 343_798,
        "SystemLoadAccumulatorCount": 134_998,
        "AccumulatedWallEnergyEstimate": 274_276_329,
    ],
    "CarrierMode": [
        "CarrierModeHighVoltage": 4100,
        "CarrierModeLowVoltage": 3600,
        "CarrierModeStatus": 0,
    ],
    "PortControllerInfo": [[
        "PortControllerAttachCount": 12,
        "PortControllerDetachCount": 12,
        "PortControllerCapMismatch": 0,
        "PortControllerElectionFailReason": 0,
    ]],
]
let parsed = BatteryService.parseHardwareDetail(registry, fallbackCycleCount: 0)
expect(parsed.fccComp1 == 4082 && parsed.fccComp2 == 4082,
       "FccComp1/FccComp2完整解析")
expect(parsed.cellWom == [0, 0] && parsed.chemicalWeightedRa == 0,
       "有效0与字段缺失可以区分")
expect(parsed.raCurve?.count == 15 && parsed.raCurve?.first == 70 && parsed.raCurve?.last == 84,
       "Ra00–Ra14按顺序完整解析")
expect(parsed.timeRemainingRaw == 148 && parsed.avgTimeToEmpty == 150
       && parsed.avgTimeToFull == 65_535 && parsed.batteryInvalidWakeSeconds == 30,
       "三个续航字段与唤醒窗口保留原值")
expect(parsed.voltageRaw == 12319 && parsed.appleRawBatteryVoltage == 12318
       && parsed.temperatureRaw == 3089 && parsed.virtualTemperatureRaw == 3124,
       "电压双口径与两种原始温度没有被折叠")
expect(abs(parsed.virtualTemperature - 31.24) < 0.001,
       "VirtualTemperature原始值同时转换为摄氏度")
expect(parsed.systemVoltageIn == 20_000 && parsed.systemCurrentIn == 3_250,
       "VoltageIn/CurrentIn使用真机字段名")
expect(parsed.presentRawFields.contains("PowerTelemetryData.VoltageIn")
       && parsed.presentRawFields.contains("PowerTelemetryData.CurrentIn"),
       "输入电压电流保留真机字段路径，供概览页优先展示")
expect(parsed.accumulatedSystemLoad == 1_183_465_630
       && parsed.systemLoadAccumulatorCount == 134_998
       && parsed.systemPowerInAccumulatorCount == 343_798,
       "累计功耗分子与两个输入/负载采样计数器完整解析")
expect(parsed.carrierMode?.highVoltage == 4100 && parsed.carrierMode?.status == 0,
       "CarrierMode有效0状态被保留")
expect(parsed.portControllers.first?.attachCount == 12
       && parsed.portControllers.first?.capabilityMismatch == 0,
       "端口插拔与协商失败计数被保留")
expect(parsed.algorithmChemistryID == 29961 && parsed.manufactureDateRaw == 58_485_394_912_051
       && parsed.dateOfFirstUseRaw == 0 && parsed.qmaxDisqualificationReason == 0,
       "化学ID、批号、首次使用与Qmax校验码完整解析")
expect(parsed.batteryInstalled == true && parsed.isBuiltIn == true,
       "安装/内置布尔字段完整解析")
expect(parsed.presentRawFields.contains("BatteryData.SystemPower")
       && parsed.presentRawFields.contains("PowerTelemetryData.AdapterEfficiencyLoss")
       && parsed.presentRawFields.contains("CarrierMode.CarrierModeStatus"),
       "真实存在且值可为0的字段会记录存在性")
expect(!parsed.presentRawFields.contains("PermanentFailureStatus")
       && !parsed.presentRawFields.contains("ChargerData.NotChargingReason"),
       "缺失字段不会因模型默认0而伪装成实测0")
expect(parsed.usedSinceFullCapacity == 760,
       "本次已用 = FCC − 当前容量")
expect(parsed.unusableCharge == 513 && parsed.permanentChemicalLoss == 34,
       "长期差额可拆为 Qmax−FCC 与 Design−Qmax")

var invalidQmax = healthyDetail()
invalidQmax.qmax = [4_700, 4_710, 4_720]
expect(invalidQmax.unusableCharge == nil && invalidQmax.permanentChemicalLoss == nil,
       "Qmax 超出 Design 时不拆分长期容量差额")
invalidQmax.qmax = [4_000, 4_010, 4_020]
expect(invalidQmax.unusableCharge == nil && invalidQmax.permanentChemicalLoss == nil,
       "Qmax 低于 FCC 时不拆分长期容量差额")

var missingCurrentCapacity = healthyDetail()
missingCurrentCapacity.presentRawFields.remove("AppleRawCurrentCapacity")
expect(missingCurrentCapacity.usedSinceFullCapacity == nil,
       "当前容量字段缺失时不把默认0误判为全部用掉")

// MARK: - 13) 56秒系统续航历史

print("── 13) 56秒系统续航历史")
let t0 = Date(timeIntervalSince1970: 1_000)
let r0 = RuntimeSample(timestamp: t0, minutesRemaining: 148, percent: 86)
let r55 = RuntimeSample(timestamp: t0.addingTimeInterval(55), minutesRemaining: 147, percent: 85)
let r56 = RuntimeSample(timestamp: t0.addingTimeInterval(56), minutesRemaining: 147, percent: 85)
expect(RuntimeSample.isValid(minutes: 1) && RuntimeSample.isValid(minutes: 1_440)
       && !RuntimeSample.isValid(minutes: 0) && !RuntimeSample.isValid(minutes: 1_441)
       && !RuntimeSample.isValid(minutes: 65_535),
       "产品展示的系统剩余时间有效范围严格为1...1440分钟")
expect(RuntimeSample.shouldAppend(r0, after: nil), "首个有效样本可写入")
expect(!RuntimeSample.shouldAppend(r55, after: r0), "55秒不重复写入")
expect(RuntimeSample.shouldAppend(r56, after: r0), "满56秒才写入下一点")
let usageNow = t0.addingTimeInterval(70 * 60)
let usageSamples = [
    RuntimeSample(timestamp: usageNow.addingTimeInterval(-70 * 60), minutesRemaining: 180, percent: 80),
    RuntimeSample(timestamp: usageNow.addingTimeInterval(-69 * 60), minutesRemaining: 179, percent: 80),
    RuntimeSample(timestamp: usageNow.addingTimeInterval(-60 * 60), minutesRemaining: 170, percent: 76),
    RuntimeSample(timestamp: usageNow.addingTimeInterval(-59 * 60), minutesRemaining: 169, percent: 76),
    RuntimeSample(timestamp: usageNow.addingTimeInterval(-58 * 60), minutesRemaining: 168, percent: 75),
]
expect(RuntimeSample.observedUsageDuration(in: usageSamples, now: usageNow) == 3 * 60,
       "实际使用时长只累计连续采样区间，不把9分钟空档算作电池使用")
expect(RuntimeSample.observedUsageDuration(
    in: usageSamples,
    now: usageNow.addingTimeInterval(25 * 60 * 60)
) == 0, "近24小时之外的旧系统读数不计入近期实际使用")
expect(SOCHistory.fullHoldSamplesPerEvent == 32,
       "56秒采样下约32个满充样本对应30分钟")
if let encoded = try? JSONEncoder().encode([r0, r56]),
   let decoded = try? JSONDecoder().decode([RuntimeSample].self, from: encoded) {
    expect(decoded == [r0, r56], "RuntimeSample列表可JSON持久化往返")
} else { expect(false, "RuntimeSample JSON编解码不应失败") }

// MARK: - 14) 菜单栏剩余时间口径

print("── 14) 菜单栏剩余时间口径")
var menuBattery = data(from: healthyDetail(), onAC: false)
menuBattery.timeRemainingMinutes = 248
menuBattery.currentPowerWatts = 40
var menuPresentation = MenuBarPresentation(data: menuBattery)
expect(menuPresentation.runtimeMinutes == 248 && !menuPresentation.isForecast,
       "电池供电时菜单栏直接采用macOS的248分钟，不被当前功率二次改写")
expect(MenuBarPresentation.durationText(menuPresentation.runtimeMinutes) == "4h 08m",
       "菜单栏分钟数格式化为小时和分钟")
var textOnlyStatusBattery = menuBattery
textOnlyStatusBattery.percent = 60
textOnlyStatusBattery.timeRemainingMinutes = 246
let textOnlyStatus = MenuBarPresentation(data: textOnlyStatusBattery)
    .menuBarText(secondaryMetric: .runtime)
expect(textOnlyStatus == "60% (4h 06m)",
       "顶部状态项只展示电量与所选指标文字，不混入电池或充电图标")
let choicePreviews = MenuBarMetric.allCases.map {
    MenuBarPresentation(data: textOnlyStatusBattery).choicePreviewText(for: $0)
}
expect(zip(MenuBarMetric.allCases, choicePreviews).allSatisfy { pair in
    let (metric, preview) = pair
    return preview.contains(metric.title)
        && preview.contains(MenuBarPresentation(data: textOnlyStatusBattery)
            .menuBarText(secondaryMetric: metric))
}, "顶部指标下拉的每一项同时展示指标名称与对应状态栏预览")

var menuAC = menuBattery
menuAC.isOnAC = true
menuAC.modelIdentifier = "Mac16,12"
menuAC.timeRemainingMinutes = 999
menuAC.currentPowerWatts = 10
menuPresentation = MenuBarPresentation(data: menuAC)
expect(menuPresentation.isForecast
       && menuPresentation.runtimeMinutes == menuAC.unplugEstimateMinutes
       && menuPresentation.runtimeMinutes != 999,
       "插电时不沿用系统剩余时间，改用明确标注的拔电预计")
let chineseForecastStatus = menuPresentation.menuBarText(secondaryMetric: .runtime)
L10n.shared.select("en")
let englishForecastStatus = MenuBarPresentation(data: menuAC)
    .menuBarText(secondaryMetric: .runtime)
expect(chineseForecastStatus.contains("拔电约")
       && englishForecastStatus.contains("unplug ≈")
       && chineseForecastStatus != englishForecastStatus,
       "App 内切换语言后，菜单栏状态文字同步使用所选语言")
L10n.shared.select("zh-Hans")

var menuWaiting = menuBattery
menuWaiting.timeRemainingMinutes = nil
menuPresentation = MenuBarPresentation(data: menuWaiting)
expect(menuPresentation.runtimeMinutes == nil
       && MenuBarPresentation.durationText(menuPresentation.runtimeMinutes) == "—",
       "系统尚未给出剩余时间时显示等待态，不编造数字")

// MARK: - 15) 概览卡：四种电源状态与两项新读数

print("── 15) 概览卡电源状态与电流/充满时间")
var heroDetail = healthyDetail()
heroDetail.presentRawFields.insert("InstantAmperage")
heroDetail.instantAmperage = -2150

func heroState(_ d: BatteryData) -> BatteryPowerState {
    BatteryPowerState.resolve(DashboardMetricSnapshot(data: d, realtimeData: []))
}
// 电量计休息时的读数：不足半瓦，判定要落回标志位
var restingDetail = healthyDetail()
restingDetail.presentRawFields.insert("InstantAmperage")
restingDetail.instantAmperage = -12

var disheroCharging = data(from: heroDetail, onAC: false)
expect(heroState(disheroCharging) == .discharging, "未接电源判为放电中")

var heroCharging = data(from: heroDetail, onAC: true)
heroCharging.hardwareDetail.instantAmperage = 1800
expect(heroState(heroCharging) == .charging, "实测正电流即判为充电中")
heroCharging.isFullyCharged = true
expect(heroState(heroCharging) == .charging,
       "充电末端标志说已充满、电流仍在进，以电流为准判充电中")

var heroFull = data(from: restingDetail, onAC: true)
heroFull.isFullyCharged = true
expect(heroState(heroFull) == .full, "电流归零且报告充满判为已充满")

var heroTaperCharging = data(from: restingDetail, onAC: true)
heroTaperCharging.isCharging = true
expect(heroState(heroTaperCharging) == .charging,
       "电流已收尾但 IsCharging 仍为真时落回标志，判充电中")

var heroIdle = data(from: restingDetail, onAC: true)
expect(heroState(heroIdle) == .pluggedIdle,
       "接电、电流在静止带内、未充满判为插电未充电")

var heroPluggedDrain = data(from: heroDetail, onAC: true)
expect(heroState(heroPluggedDrain) == .pluggedDischarging,
       "接电但电池仍在放电时给出独立状态，不再和「未充电」混为一谈")

// 带符号电流：优化充电停在 80% 时实测为 −694 mA，符号必须保留
heroIdle.hardwareDetail.instantAmperage = -694
let idleSnapshot = DashboardMetricSnapshot(data: heroIdle, realtimeData: [])
expect(idleSnapshot.batteryCurrentMilliamps == -694,
       "插电未充电时电流保留负号，暴露电池仍在放电 [\(idleSnapshot.batteryCurrentMilliamps.map(String.init) ?? "nil")]")
expect(idleSnapshot.batteryChargingCurrentMilliamps == 0,
       "旧的充电电流访问器仍返回 0，两者语义不同不可互相替代")

var chargingCurrentData = heroCharging
chargingCurrentData.hardwareDetail.instantAmperage = 1820
expect(DashboardMetricSnapshot(data: chargingCurrentData, realtimeData: []).batteryCurrentMilliamps == 1820,
       "充电时为正值")

var heroSmoothedOnly = data(from: healthyDetail(), onAC: false)
heroSmoothedOnly.hardwareDetail.presentRawFields.insert("Amperage")
heroSmoothedOnly.hardwareDetail.smoothedAmperage = -1500
heroSmoothedOnly.hardwareDetail.instantAmperage = 9999    // 未标记 present，必须被忽略
expect(DashboardMetricSnapshot(data: heroSmoothedOnly, realtimeData: []).batteryCurrentMilliamps == -1500,
       "只有 Amperage 时用平滑值，不读未上报的 InstantAmperage")

var heroNoCurrent = data(from: BatteryHardwareDetail(), onAC: false)
heroNoCurrent.amperage = 0
expect(DashboardMetricSnapshot(data: heroNoCurrent, realtimeData: []).batteryCurrentMilliamps == nil,
       "字段全缺时返回 nil，不用 0 冒充读数")

// 充满时间：AvgTimeToFull 是未过滤原始值
var heroToFull = heroCharging
// 必须显式打开 isCharging。上面那批断言用的是 heroState()／BatteryPowerState，
// 它由实测电流推断充电；而 timeToFullMinutes 读的是系统给的 data.isCharging 原始
// 标志位（同 batteryChargingPowerWatts）。heroCharging 只设了 isOnAC 和
// instantAmperage，还在 1261 行被置成 isFullyCharged —— 拿它当「正在充电」的样本，
// 测的其实是「没在充电时返回 nil」，跟断言想说的事情正好相反。
heroToFull.isCharging = true
heroToFull.isFullyCharged = false
heroToFull.hardwareDetail.avgTimeToFull = 72
let chargeCapacityStart = Date(timeIntervalSince1970: 1_770_050_000)
let chargeCapacityPoints = [
    RealtimeDataPoint(timestamp: chargeCapacityStart, voltage: 12.3, amperage: -800,
                      power: 10, temperature: 30, percent: 71,
                      isOnAC: false, rawCurrentCapacity: 3_760),
    RealtimeDataPoint(timestamp: chargeCapacityStart.addingTimeInterval(60), voltage: 12.4,
                      amperage: 1_800, power: 12, temperature: 30, percent: 72,
                      isOnAC: true, rawCurrentCapacity: 3_780),
    RealtimeDataPoint(timestamp: chargeCapacityStart.addingTimeInterval(120), voltage: 12.4,
                      amperage: 1_700, power: 12, temperature: 30, percent: 72,
                      isOnAC: true, rawCurrentCapacity: 3_805),
]
let timeToFullSnapshot = DashboardMetricSnapshot(
    data: heroToFull,
    realtimeData: chargeCapacityPoints
)
expect(timeToFullSnapshot.timeToFullMinutes == 72,
       "充电中的合理充满时间透传")
let timeToFullHelp = DashboardHelp.timeToFull(timeToFullSnapshot)
expect(timeToFullHelp.result == "1 小时 12 分钟"
       && timeToFullHelp.rawFields.first(where: { $0.name == "AvgTimeToFull" })?.value.hasPrefix("72") == true,
       "充满还需卡直接展示系统 AvgTimeToFull，不重新估算")
expect(timeToFullHelp.trend?.unit == "mAh"
       && timeToFullHelp.trend?.points.map(\.value) == [3_780, 3_805],
       "充满还需卡的折线只展示接通电源期间的原始容量变化")
heroToFull.hardwareDetail.avgTimeToFull = 65535
expect(DashboardMetricSnapshot(data: heroToFull, realtimeData: []).timeToFullMinutes == nil,
       "65535 哨兵挡掉")
heroToFull.hardwareDetail.avgTimeToFull = 20000
expect(DashboardMetricSnapshot(data: heroToFull, realtimeData: []).timeToFullMinutes == nil,
       "超过 24 小时的荒谬值挡掉")
var heroNotCharging = heroFull
heroNotCharging.hardwareDetail.avgTimeToFull = 72
expect(DashboardMetricSnapshot(data: heroNotCharging, realtimeData: []).timeToFullMinutes == nil,
       "未充电时不给充满时间")

// 未知机型：两个派生口径必须同时为空，概览卡据此走通宽提示而不是两张「—」
var heroUnknownModel = data(from: healthyDetail(), onAC: false)
heroUnknownModel.modelIdentifier = "Mac99,99"   // 不在内置机型表里 → specification 为 nil
let unknownSnapshot = DashboardMetricSnapshot(data: heroUnknownModel, realtimeData: [])
expect(unknownSnapshot.designEnergyWh == nil
       && unknownSnapshot.stableRuntimeMinutes == nil
       && unknownSnapshot.currentLoadRuntimeMinutes == nil,
       "机型缺额定电量时两个派生口径同时为空")

print("── 14b) 能量流向：三条边的判定与守恒")
// 数字取自 QATests/Personal/Evidence/Telemetry/telemetry-plugged-*.log 的真实采样。
// 方向一律由 Amperage×Voltage 决定，不用 PowerTelemetryData —— 同一拍里那组字段
// 报过 1.5 W 的整机负载、插着电的 0 W 适配器输入，和库仑计差 3 倍的电池功率。
let connectionBase = Date(timeIntervalSince1970: 1_786_200_000)
func connectionInput(
    seconds: TimeInterval,
    external: Bool?,
    inputMilliwatts: Int?,
    inputCount: Int64?,
    batteryWatts: Double?,
    gaugeSeconds: TimeInterval?
) -> PowerConnectionInput {
    PowerConnectionInput(
        externalConnected: external,
        systemPowerInMilliwatts: inputMilliwatts,
        systemPowerInAccumulatorCount: inputCount,
        batteryPowerWatts: batteryWatts,
        gaugeUpdateTime: gaugeSeconds.map { connectionBase.addingTimeInterval($0) },
        polledAt: connectionBase.addingTimeInterval(seconds)
    )
}

var unknownConnectionResolver = PowerConnectionResolver()
let unknownConnection = unknownConnectionResolver.resolve(connectionInput(
    seconds: 0, external: nil, inputMilliwatts: nil, inputCount: nil,
    batteryWatts: nil, gaugeSeconds: nil
))
expect(unknownConnection.state == .unknown && unknownConnection.source == nil,
       "首帧没有任何有效证据时保持未知，不把默认 false 冒充已拔电")

var unplugWinsResolver = PowerConnectionResolver()
let initiallyConnected = unplugWinsResolver.resolve(connectionInput(
    seconds: 0, external: true, inputMilliwatts: 20_000, inputCount: 1,
    batteryWatts: 8, gaugeSeconds: -1
))
let freshlyUnplugged = unplugWinsResolver.resolve(connectionInput(
    seconds: 10, external: false, inputMilliwatts: 20_000, inputCount: 1,
    batteryWatts: 8, gaugeSeconds: -1
))
expect(initiallyConnected.state == .connected
       && freshlyUnplugged.state == .disconnected
       && freshlyUnplugged.source == .externalConnected
       && freshlyUnplugged.hasConflict,
       "最新拔电事件压过未推进计数器/时间戳的旧功率和旧正电流")

var freshPowerWinsResolver = PowerConnectionResolver()
_ = freshPowerWinsResolver.resolve(connectionInput(
    seconds: 0, external: false, inputMilliwatts: 0, inputCount: 1,
    batteryWatts: -4, gaugeSeconds: 0
))
let powerRecovered = freshPowerWinsResolver.resolve(connectionInput(
    seconds: 10, external: false, inputMilliwatts: 12_000, inputCount: 2,
    batteryWatts: -4, gaugeSeconds: 0
))
expect(powerRecovered.state == .connected
       && powerRecovered.source == .inputPower
       && powerRecovered.hasConflict,
       "旧断开标志未变化、输入功率计数器后来推进时采用更新的输入功率")

var negativeCurrentResolver = PowerConnectionResolver()
let pluggedWithNegativeCurrent = negativeCurrentResolver.resolve(connectionInput(
    seconds: 0, external: true, inputMilliwatts: 0, inputCount: 1,
    batteryWatts: -7, gaugeSeconds: 0
))
expect(pluggedWithNegativeCurrent.state == .connected
       && !pluggedWithNegativeCurrent.hasConflict,
       "接电时负电流不能反推已拔电")

var tieResolver = PowerConnectionResolver()
let explicitFlagWinsTie = tieResolver.resolve(connectionInput(
    seconds: 0, external: false, inputMilliwatts: 12_000, inputCount: 1,
    batteryWatts: 8, gaugeSeconds: 0
))
expect(explicitFlagWinsTie.state == .disconnected
       && explicitFlagWinsTie.source == .externalConnected
       && explicitFlagWinsTie.hasConflict,
       "三种信号同一时刻冲突时连接标志拥有固定最高优先级")

func flowSnapshot(milliamps: Int?, millivolts: Int, loadWatts: Double,
                  onAC: Bool, watts: Int = 65) -> DashboardMetricSnapshot {
    var detail = healthyDetail()
    if let milliamps {
        detail.presentRawFields.insert("InstantAmperage")
        detail.instantAmperage = milliamps
    } else {
        detail.presentRawFields.remove("InstantAmperage")
        detail.presentRawFields.remove("Amperage")
        detail.instantAmperage = 0
        detail.smoothedAmperage = 0
    }
    detail.packVoltage = millivolts
    detail.systemPowerWatts = loadWatts
    var flowData = data(from: detail, onAC: onAC)
    flowData.amperage = 0            // 让 batteryCurrentMilliamps 只能走 detail 字段
    flowData.chargerWattage = onAC ? watts : 0
    return DashboardMetricSnapshot(data: flowData, realtimeData: [])
}
func flowFor(milliamps: Int?, millivolts: Int, loadWatts: Double,
             onAC: Bool, watts: Int = 65) -> PowerFlow {
    PowerFlow.resolve(flowSnapshot(milliamps: milliamps, millivolts: millivolts,
                                   loadWatts: loadWatts, onAC: onAC, watts: watts))
}
func near(_ a: Double?, _ b: Double, _ label: String) -> Bool {
    guard let a else { return false }
    return abs(a - b) < 0.02
}

var connectedWithoutRatingData = flowSnapshot(
    milliamps: 1_850, millivolts: 13_100, loadWatts: 15, onAC: true, watts: 0
).data
connectedWithoutRatingData.powerConnectionResolution = initiallyConnected
let connectedWithoutRating = PowerFlow.resolve(DashboardMetricSnapshot(
    data: connectedWithoutRatingData, realtimeData: []
))
expect(connectedWithoutRating.adapterConnectionState == .connected
       && connectedWithoutRating.adapterRatedWatts == nil
       && near(connectedWithoutRating.adapterToMac, 15, "")
       && connectedWithoutRating.adapterToBattery != nil,
       "已接电但额定瓦数暂缺时保持连接和两条适配器出边")

var disconnectedWithOldRatingData = flowSnapshot(
    milliamps: -700, millivolts: 12_900, loadWatts: 10, onAC: false
).data
disconnectedWithOldRatingData.chargerWattage = 65
disconnectedWithOldRatingData.powerConnectionResolution = freshlyUnplugged
let disconnectedWithOldRating = PowerFlow.resolve(DashboardMetricSnapshot(
    data: disconnectedWithOldRatingData, realtimeData: []
))
expect(disconnectedWithOldRating.adapterConnectionState == .disconnected
       && disconnectedWithOldRating.adapterRatedWatts == nil,
       "明确断开后不沿用上一只充电器的额定功率")

// ① 拔电：电池是唯一可能的来源，那条边恒等于整机功率，不去问电流
let flowBattery = flowFor(milliamps: -993, millivolts: 11778, loadWatts: 9.20, onAC: false)
expect(near(flowBattery.batteryToMac, 9.20, "")
       && flowBattery.adapterToMac == nil && flowBattery.adapterToBattery == nil
       && flowBattery.adapterRatedWatts == nil
       && flowBattery.adapterConnectionState == .disconnected,
       "拔电：只有电池→电脑一条边，适配器两条边不存在")
// −993 mA × 11.778 V = −11.70 W，而整机是 9.20 W：两个读数在不同电轨上，差 2.5 W。
// 拔电时按整机功率画，箭头和「这台 Mac」那个数才对得上。
expect(near(flowBattery.batteryToMac, flowBattery.macConsumption ?? -1, ""),
       "拔电：电池边与整机功率完全相等，不受 V×I 与系统侧读数的电轨差影响")
// 拔电瞬间电量计还攥着拔电前的充电电流：ExternalConnected 立刻翻，Amperage 要等下一拍。
// 实测出现过「未连接电源 + 2.88 A 充入」，旧实现会把三条边全灭掉。
let flowStalePositive = flowFor(milliamps: 2880, millivolts: 11700, loadWatts: 13.5, onAC: false)
expect(near(flowStalePositive.batteryToMac, 13.5, "")
       && flowStalePositive.adapterToBattery == nil && !flowStalePositive.isIdle,
       "拔电后电流字段仍是陈旧正值时，电池边照常画出整机功率 [\(flowStalePositive)]")
expect(flowSnapshot(milliamps: 2880, millivolts: 11700,
                    loadWatts: 13.5, onAC: false).batteryCurrentMilliamps == nil,
       "拔电却读到正电流只可能是陈旧值，电流行显示「—」而不是显示一个不可能的读数")
expect(flowSnapshot(milliamps: -707, millivolts: 12190,
                    loadWatts: 11.08, onAC: false).batteryCurrentMilliamps == -707,
       "拔电时正常的负电流照常显示")
expect(flowSnapshot(milliamps: 2880, millivolts: 11700,
                    loadWatts: 13.5, onAC: true).batteryCurrentMilliamps == 2880,
       "接着电源时正电流是真的充电，不能被当成陈旧值抹掉")

// ② 插电、电池休息：只有充电器→电脑
let flowIdlePlugged = flowFor(milliamps: 2, millivolts: 11751, loadWatts: 13.114, onAC: true)
expect(near(flowIdlePlugged.adapterToMac, 13.114, "")
       && flowIdlePlugged.adapterToBattery == nil && flowIdlePlugged.batteryToMac == nil,
       "插电不充电：只有充电器→电脑，电池两条边都不亮")

// ③ 充电（实测 t=39：+3905 mA @ 11.779 V = 46.0 W 进电池）
let flowCharging = flowFor(milliamps: 3905, millivolts: 11779, loadWatts: 11.58, onAC: true)
expect(near(flowCharging.adapterToBattery, 46.0, "") && near(flowCharging.adapterToMac, 11.58, ""),
       "充电：充电器分出 46.0W 给电池、11.58W 给电脑 [\(flowCharging)]")
expect(abs((flowCharging.adapterToMac ?? 0) + (flowCharging.adapterToBattery ?? 0) - 57.6) < 0.05,
       "两条出边之和 57.6W 未超过 65W 额定（守恒且物理可信）")
expect(flowCharging.batteryToMac == nil, "充电时电池不同时对外放电")

// ④ 插电但电池仍放电：两条入边之和必须精确等于整机消耗
let flowMixed = flowFor(milliamps: -100, millivolts: 12000, loadWatts: 14.314, onAC: true)
expect(near(flowMixed.batteryToMac, 1.2, "") && near(flowMixed.adapterToMac, 13.114, ""),
       "适配器带不动时，充电器与电池同时向电脑供电 [\(flowMixed)]")
expect(abs((flowMixed.adapterToMac ?? 0) + (flowMixed.batteryToMac ?? 0)
           - (flowMixed.macConsumption ?? 0)) < 0.001,
       "两条入边之和等于整机消耗（守恒）")

// ⑤ 静止：极小读数不画成 0.0W 的箭头
let flowQuiet = flowFor(milliamps: -3, millivolts: 12000, loadWatts: 0.03, onAC: false)
expect(flowQuiet.isIdle, "毫瓦级噪声不渲染成一条边 [\(flowQuiet)]")

// ⑥ 完全没有电流字段：整机功率还在，但方向不可知 → 不编一条电池边
let flowPartial = flowFor(milliamps: nil, millivolts: 12000, loadWatts: 14.0, onAC: true)
expect(flowPartial.origin == .partial
       && flowPartial.batteryToMac == nil && flowPartial.adapterToBattery == nil
       && near(flowPartial.adapterToMac, 14.0, ""),
       "无电流字段：只画充电器→电脑，电池边留空而不是假设为零 [\(flowPartial)]")

print("── 14c) 状态文字与流向图必须同源")
// 旧实现的状态取 IOPowerSources 的 IsCharging、电流取 IORegistry 的 Amperage，
// 两套 API 不同步时会并排显示「未充电」和「+3.95 A」。
expect(BatteryPowerState.resolve(flowSnapshot(milliamps: 3905, millivolts: 11779,
                                              loadWatts: 11.58, onAC: true)) == .charging,
       "实测正电流即判为充电中，不依赖 IsCharging 标志")
expect(BatteryPowerState.resolve(flowSnapshot(milliamps: -993, millivolts: 11778,
                                              loadWatts: 9.20, onAC: true)) == .pluggedDischarging,
       "插着电但电池在放电时给出独立状态，不再笼统显示「未充电」")
expect(BatteryPowerState.resolve(flowSnapshot(milliamps: -20, millivolts: 12000,
                                              loadWatts: 9.20, onAC: true)) == .pluggedIdle,
       "半瓦以内的漂移算休息，不误报成放电")
expect(BatteryPowerState.resolve(flowSnapshot(milliamps: -993, millivolts: 11778,
                                              loadWatts: 9.20, onAC: false)) == .discharging,
       "拔电时仍是「正在使用电池」")
// 同一快照喂给两边，状态和图不可能互相打架
let contradictionCheck = flowSnapshot(milliamps: 3905, millivolts: 11779,
                                      loadWatts: 11.58, onAC: true)
expect(BatteryPowerState.resolve(contradictionCheck) == .charging
       && PowerFlow.resolve(contradictionCheck).adapterToBattery != nil
       && PowerFlow.resolve(contradictionCheck).batteryToMac == nil,
       "判为充电中时，图上必然是充电器→电池亮、电池→电脑灭")

print("── 14d) 刷新倒计时：锚在数据更新时刻，落在我们的轮询格上")
// 0.5 秒粒度实测（QATests/Personal/Evidence/Telemetry/gauge-beat-*.log）：连续五次发布的间隔是
// 59、60、4、60、10 秒，两次短的都伴随 CurrentCapacity 跳变。节拍是 60，事件只让它提前。
let beatBase = Date(timeIntervalSince1970: 1_785_776_703)
// 电量计在 base+60 发布，我们在 base+4 轮询过，所以下一次能看到是 base+64
let gridStamp = MetricReadStamp.gauge(beatBase, polledAt: beatBase.addingTimeInterval(4),
                                      interval: 60)
expect(MetricFieldFreshness.secondsUntilVisibleRefresh(gridStamp,
                                                       now: beatBase.addingTimeInterval(30)) == 30,
       "倒计时算到一秒探针发现下一帧的时刻 [\(MetricFieldFreshness.secondsUntilVisibleRefresh(gridStamp, now: beatBase.addingTimeInterval(30)))]")
expect(MetricFieldFreshness.secondsUntilVisibleRefresh(gridStamp,
                                                       now: beatBase.addingTimeInterval(60)) == 0,
       "一秒探针使发布时刻与屏幕刷新时刻落在同一秒")
// 新调度不再把十秒历史节拍误算成硬件发现延迟。
expect(MetricFieldFreshness.secondsUntilVisibleRefresh(gridStamp,
                                                       now: beatBase.addingTimeInterval(60)) == 0,
       "一秒探针不保留旧十秒轮询滞后")
// 没有轮询时刻的旧调用点退回原行为
let plainStamp = MetricReadStamp.gauge(beatBase, interval: 60)
expect(MetricFieldFreshness.secondsUntilVisibleRefresh(plainStamp,
                                                       now: beatBase.addingTimeInterval(60)) == 0,
       "缺轮询时刻时退回「发布即归零」，不臆造滞后")
// 时钟跳变时投影不能失控
let skewed = MetricReadStamp.gauge(beatBase, polledAt: beatBase.addingTimeInterval(-9_000),
                                   interval: 60)
expect(MetricFieldFreshness.secondsUntilVisibleRefresh(skewed, now: beatBase) <= 70,
       "轮询时刻离谱时投影被钳在发布后一个轮询周期内 [\(MetricFieldFreshness.secondsUntilVisibleRefresh(skewed, now: beatBase))]")

// 学到的是节拍，不是上一次间隔
func detailWithGauge(_ epoch: TimeInterval, interval: TimeInterval? = nil) -> BatteryHardwareDetail {
    var d = BatteryHardwareDetail()
    d.gaugeUpdateTime = Date(timeIntervalSince1970: epoch)
    d.gaugePublishInterval = interval
    return d
}
let beat59 = BatteryService.learnedGaugeInterval(current: Date(timeIntervalSince1970: 1_785_776_703),
                                                 previous: detailWithGauge(1_785_776_644))
expect(beat59 == 59, "首次观测到 59 秒间隔即采纳为节拍 [\(String(describing: beat59))]")
let eventPublish = BatteryService.learnedGaugeInterval(
    current: Date(timeIntervalSince1970: 1_785_776_767),
    previous: detailWithGauge(1_785_776_763, interval: 60))
expect(eventPublish == 60,
       "电量变化触发的 4 秒提前发布不能当成节拍，沿用 60 [\(String(describing: eventPublish))]")
let samePoll = BatteryService.learnedGaugeInterval(
    current: Date(timeIntervalSince1970: 1_785_776_763),
    previous: detailWithGauge(1_785_776_763, interval: 60))
expect(samePoll == 60, "同一拍的重复轮询沿用已学到的节拍")
let afterSleep = BatteryService.learnedGaugeInterval(
    current: Date(timeIntervalSince1970: 1_785_780_000),
    previous: detailWithGauge(1_785_776_763, interval: 60))
expect(afterSleep == 60, "休眠唤醒后的超长间隔不采纳")

print("── 14d2) 问号面板趋势图的悬浮读数")
let hoverBase = Date(timeIntervalSince1970: 1_785_776_700)
let hoverPoints = (0..<6).map {
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(Double($0) * 10), value: 9.0 + Double($0))
}
// 吸附到真实采样点，不在两点之间插值——读数上的每个数字都必须是测到的
let snapped = MetricHelpDrawer.nearestTrendPoint(hoverPoints, to: hoverBase.addingTimeInterval(23))
expect(snapped?.timestamp == hoverBase.addingTimeInterval(20) && snapped?.value == 11.0,
       "指针落在 23 秒处吸附到 20 秒那个采样点 [\(String(describing: snapped))]")
let snappedLeft = MetricHelpDrawer.nearestTrendPoint(hoverPoints, to: hoverBase.addingTimeInterval(-999))
expect(snappedLeft?.timestamp == hoverBase, "指针在序列左侧时吸附到第一个点")
let snappedRight = MetricHelpDrawer.nearestTrendPoint(hoverPoints, to: hoverBase.addingTimeInterval(999))
expect(snappedRight?.timestamp == hoverBase.addingTimeInterval(50), "指针在序列右侧时吸附到最后一个点")
expect(MetricHelpDrawer.nearestTrendPoint([], to: hoverBase) == nil, "空序列不返回读数")
expect(MetricHelpDrawer.nearestTrendPoint(hoverPoints, to: nil) == nil,
       "没有选中位置时不画悬浮十字线，具体值由每个点自己的数据标签常驻展示")
let stepHoverPoints = [
    MetricHelpTrendPoint(timestamp: hoverBase, value: 65),
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(60), value: 0),
]
expect(MetricHelpDrawer.stateTrendPoint(stepHoverPoints,
                                       at: hoverBase.addingTimeInterval(45))?.value == 65,
       "阶梯状态在下一事件前沿用上一规格，不会提前读成下一分钟的拔电 0W")
let segmentedStepHover = [
    MetricHelpTrendPoint(timestamp: hoverBase, value: 65, segmentID: 0),
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(10), value: 65, segmentID: 0),
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(60), value: 30, segmentID: 1),
]
expect(MetricHelpDrawer.stateTrendPoint(segmentedStepHover,
                                       at: hoverBase.addingTimeInterval(30)) == nil,
       "指针落在未观测缺口时不沿用旧充电器读数")
let hoverText = MetricHelpDrawer.trendHoverText(hoverPoints[2])
expect(!hoverText.contains(":") || hoverText.filter { $0 == ":" }.count == 1,
       "时间到分钟为止，不显示秒 [\(hoverText)]")
expect(hoverText.contains("11.0"), "读数带上该点的功率值 [\(hoverText)]")
expect(hoverText.hasSuffix("W"), "默认单位是瓦 [\(hoverText)]")
expect(MetricHelpDrawer.trendHoverText(hoverPoints[2], unit: "℃").hasSuffix("℃"),
       "温度曲线的读数带摄氏度，不硬写成瓦")
expect(MetricHelpDrawer.trendDataLabelText(hoverPoints[2], unit: "V", fractionDigits: 2) == "11.00 V",
       "每个折线点的数据标签按指标精度显示具体数值和单位")
expect(MetricHelpDrawer.trendDataLabelText(hoverPoints[2], unit: "", fractionDigits: 0) == "11",
       "无单位指标的数据标签不追加多余空格")
let estimatedLabelPoint = MetricHelpTrendPoint(
    timestamp: hoverBase,
    value: 15.4,
    quality: .estimated
)
let fittedLabelPoint = MetricHelpTrendPoint(
    timestamp: hoverBase,
    value: 15.4,
    quality: .fitted
)
expect(MetricHelpDrawer.trendDataLabelText(estimatedLabelPoint, unit: "W", fractionDigits: 1) == "15.4 W E"
       && MetricHelpDrawer.trendDataLabelText(fittedLabelPoint, unit: "W", fractionDigits: 1) == "15.4 W E",
       "预估与缺口拟合点统一追加 E，稳定点不追加质量后缀")
expect(MetricHelpDrawer.trendHoverText(estimatedLabelPoint).hasSuffix("15.4 W E"),
       "悬停读数沿用 E 后缀，不再展开第二套质量文案")
expect(DashboardHelp.helpQualifiedPowerText(watts: 15.4, quality: .stable) == "15.4 W"
       && DashboardHelp.helpQualifiedPowerText(watts: 15.4, quality: .estimated) == "15.4 W E",
       "帮助抽屉稳定功率只显示数值，预估功率追加 E")
expect(dashboardText("p.trend_estimated_marker_note") == "E 表示预估值。",
       "图表备注解释 E 是预估值")
let oneHourAxisFixture = (0..<20).map {
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(Double($0) * 180), value: Double($0))
}
let oneHourAxisTicks = MetricHelpDrawer.trendXAxisTickDates(oneHourAxisFixture)
expect(oneHourAxisTicks == oneHourAxisFixture.map(\.timestamp),
       "1 小时横向滚动图给每个真实三分钟桶都标一个 X 轴时间，顺序与桶一致")
let dayAxisFixture = (0..<40).map {
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(Double($0) * 2_160), value: Double($0))
}
let dayAxisTicks = MetricHelpDrawer.trendXAxisTickDates(dayAxisFixture)
expect(dayAxisTicks == dayAxisFixture.map(\.timestamp),
       "24 小时横向滚动图给每个真实三十六分钟桶都标一个 X 轴时间，顺序与桶一致")
let tenMinuteAxisFixture = (0..<10).map {
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval(Double($0) * 60), value: Double($0))
}
expect(MetricHelpDrawer.trendXAxisTickDates(tenMinuteAxisFixture)
        == tenMinuteAxisFixture.map(\.timestamp),
       "默认 10 分钟档十个一分钟桶逐点标时间，用户可逐点对齐")
// 事件时间轴不是等距网格：挤在一起的两个事件只能留一个标签，末尾事件必须保留。
let crowdedEventFixture = [0.0, 12.0, 3_600.0, 7_200.0].map {
    MetricHelpTrendPoint(timestamp: hoverBase.addingTimeInterval($0), value: 1)
}
let crowdedEventTicks = MetricHelpDrawer.trendXAxisTickDates(crowdedEventFixture)
expect(crowdedEventTicks.count == 3
       && crowdedEventTicks.first == crowdedEventFixture.first?.timestamp
       && crowdedEventTicks.last == crowdedEventFixture.last?.timestamp,
       "状态事件轴丢弃间距不足的刻度以免标签重叠，仍保留首尾时间")

// 三档范围共用同一份 24 小时原始序列；默认档必须始终是 10 分钟。
// 图表展示的是已封闭分桶，不是后台 10 秒轮询点。
expect(MetricHelpTrendRange.allCases.first == .tenMinutes,
       "问号面板趋势默认仍是最近 10 分钟")
expect(BatteryService.maxRealtimePoints == 8_641,
       "十秒采样缓存完整覆盖 24 小时（含首尾点）")
let trendBase = Date(timeIntervalSince1970: 0)
let dayTrendPoints = (0...8_640).map { offset in
    MetricHelpTrendPoint(
        timestamp: trendBase.addingTimeInterval(Double(offset) * BatteryService.liveRefreshInterval),
        value: offset == 4_321 ? 999 : Double(offset % 37)
    )
}
let tenMinuteTrend = MetricHelpTrendRange.tenMinutes.chartPoints(from: dayTrendPoints, maximumCount: 10_000)
expect(tenMinuteTrend.count == 10,
       "最近 10 分钟固定显示 10 个一分钟均值点 [\(tenMinuteTrend.count)]")
let oneHourTrend = MetricHelpTrendRange.oneHour.chartPoints(from: dayTrendPoints, maximumCount: 10_000)
expect(oneHourTrend.count == 20,
       "最近 1 小时固定显示 20 个三分钟均值点 [\(oneHourTrend.count)]")
let downsampledDayTrend = MetricHelpTrendRange.twentyFourHours.chartPoints(from: dayTrendPoints)
expect(downsampledDayTrend.count == 40,
       "最近 24 小时自动按 36 分钟间隔显示 40 点 [\(downsampledDayTrend.count)]")
// 16:40 实测：卡片顶部 1,835mA，折线末点 918mA。分桶口径没有错——开放桶按
// 设计排除，最后一个已关闭桶是均值，(1835+0)/2 = 917.5。这条锁住该行为不被
// 改动，最新读数改由独立的 currentValue 标记点承载。
let dilutedBucketFixture =
    (0...9).map { minute in
        MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(Double(minute) * 60), value: 0)
    }
    + [
        MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(550), value: 1_835),
        MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(610), value: 1_835),
    ]
let dilutedTrend = MetricHelpTrendRange.tenMinutes.chartPoints(from: dilutedBucketFixture)
expect(dilutedTrend.last.map { abs($0.value - 917.5) < 0.001 } == true
       && !dilutedTrend.contains(where: { $0.value == 1_835 }),
       "开放桶仍按设计排除，末桶仍是均值，最新读数不靠折线承载"
        + " [末点=\(dilutedTrend.last.map { String($0.value) } ?? "nil")]")

let dischargeCurrentTrendHelp = DashboardHelp.dischargingCurrent(overviewDischarging)
expect(dischargeCurrentTrendHelp.trend?.currentValue
        == overviewDischarging.batteryDischargingCurrentMilliamps.map(Double.init)
       && dischargeCurrentTrendHelp.trend?.currentValue == 1_102,
       "折线的当前值标记与卡片数字同源，不各自取数"
        + " [标记=\(dischargeCurrentTrendHelp.trend?.currentValue.map { String($0) } ?? "nil")]")

let adapterStateFixture = [
    MetricHelpTrendPoint(timestamp: trendBase, value: 65),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(5 * 60), value: 0),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(7 * 60), value: 30),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(10 * 60), value: 30),
]
let adapterStateTrend = MetricHelpTrendRange.tenMinutes.chartPoints(
    from: adapterStateFixture,
    presentation: .stateChanges
)
expect(adapterStateTrend.map(\.value) == [65, 0, 30, 30],
       "充电器状态范围保留真实阶梯，不把 65W、0W、30W 分桶平均成不存在的规格")
expect(abs(oneHourTrend[1].timestamp.timeIntervalSince(oneHourTrend[0].timestamp) - 180) < 0.001,
       "1 小时相邻展示点严格间隔 3 分钟")
expect(abs(tenMinuteTrend[1].timestamp.timeIntervalSince(tenMinuteTrend[0].timestamp) - 60) < 0.001,
       "10 分钟相邻展示点严格间隔 1 分钟")
expect(abs(downsampledDayTrend[1].timestamp.timeIntervalSince(downsampledDayTrend[0].timestamp) - 2_160) < 0.001,
       "24 小时相邻展示点自动间隔 36 分钟")
for range in MetricHelpTrendRange.allCases {
    let boundary = range.duration
    let before = dayTrendPoints.filter { $0.timestamp <= trendBase.addingTimeInterval(boundary + 10) }
    let after = dayTrendPoints.filter { $0.timestamp <= trendBase.addingTimeInterval(boundary + 20) }
    expect(range.chartPoints(from: before) == range.chartPoints(from: after),
           "\(range.rawValue) 的未封闭桶内新增 10 秒轮询点不应让图表提前更新")
}
let fittedFixture = [
    MetricHelpTrendPoint(timestamp: trendBase, value: 10),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(9 * 60), value: 16),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(12 * 60), value: 16),
]
let fittedTrend = MetricHelpTrendRange.oneHour.chartPoints(from: fittedFixture)
expect(fittedTrend.contains(where: { $0.quality == .fitted }),
       "一个短缺口会拟合，并明确标记为拟合点")
let longGapFixture = [
    MetricHelpTrendPoint(timestamp: trendBase, value: 10),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(30 * 60), value: 16),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(33 * 60), value: 16),
]
let segmentedTrend = MetricHelpTrendRange.oneHour.chartPoints(from: longGapFixture)
expect(Set(segmentedTrend.map(\.segmentID)).count == 2,
       "长时间没有采样时折线断开，不把离线时段伪造成连续数据")
let realtimeRoundTripData = try! JSONEncoder().encode(adapterPoints)
let realtimeRoundTrip = try! JSONDecoder().decode([RealtimeDataPoint].self, from: realtimeRoundTripData)
expect(realtimeRoundTrip.count == adapterPoints.count
       && realtimeRoundTrip.last?.power == adapterPoints.last?.power,
       "24 小时实时采样可编码并在重启后恢复")
let qualityPoint = RealtimeDataPoint(
    timestamp: trendBase, voltage: 13, amperage: 1_000, power: 13,
    temperature: 30, percent: 50, inputPower: 26, isOnAC: true,
    adapterOutputPower: 26, batteryPower: 13, chargingPower: 13,
    systemPowerQuality: .stable, adapterInputQuality: .estimated,
    batteryPowerQuality: .estimated, chargingPowerQuality: .estimated,
    systemPowerOrigin: .batteryDataSystemPower,
    adapterInputOrigin: .systemPowerIn,
    batteryPowerOrigin: .batteryVoltageTimesCurrent,
    chargingPowerOrigin: .batteryVoltageTimesCurrent
)
let qualityRoundTrip = try! JSONDecoder().decode(
    RealtimeDataPoint.self,
    from: JSONEncoder().encode(qualityPoint)
)
expect(qualityRoundTrip.systemPowerQuality == .stable
       && qualityRoundTrip.adapterInputQuality == .estimated
       && qualityRoundTrip.batteryPowerOrigin == .batteryVoltageTimesCurrent,
       "十秒历史样本持久化每个功率值的估算/稳定质量与来源")
var legacyRealtimeJSONObject = try! JSONSerialization.jsonObject(with: realtimeRoundTripData) as! [[String: Any]]
for index in legacyRealtimeJSONObject.indices {
    legacyRealtimeJSONObject[index].removeValue(forKey: "sampleCount")
    legacyRealtimeJSONObject[index].removeValue(forKey: "adapterRatedPower")
    legacyRealtimeJSONObject[index].removeValue(forKey: "adapterDescription")
    legacyRealtimeJSONObject[index].removeValue(forKey: "adapterOutputPower")
    legacyRealtimeJSONObject[index].removeValue(forKey: "chargingPower")
    legacyRealtimeJSONObject[index].removeValue(forKey: "cycleCount")
    legacyRealtimeJSONObject[index].removeValue(forKey: "healthPercent")
    legacyRealtimeJSONObject[index].removeValue(forKey: "appleRawBatteryVoltage")
    legacyRealtimeJSONObject[index].removeValue(forKey: "instantAmperage")
}
let legacyRealtimeData = try! JSONSerialization.data(withJSONObject: legacyRealtimeJSONObject)
let legacyRealtimeDecoded = try? JSONDecoder().decode([RealtimeDataPoint].self, from: legacyRealtimeData)
expect(legacyRealtimeDecoded?.first?.sampleCount == 1,
       "升级后仍能读取旧版实时历史，新增字段缺失时按一个真实样本处理")
expect(legacyRealtimeDecoded?.first?.appleRawBatteryVoltage == nil
       && legacyRealtimeDecoded?.first?.instantAmperage == nil,
       "旧版历史缺少新增电气字段时解码为 nil，不把 0 伪装成读数")
let oldQualityJSON = """
{"timestamp":0,"voltage":13,"amperage":0,"power":10,"temperature":30,"percent":50,"isOnAC":false}
""".data(using: .utf8)!
let oldQualityPoint = try? JSONDecoder().decode(RealtimeDataPoint.self, from: oldQualityJSON)
expect(oldQualityPoint?.systemPowerQuality == nil
       && oldQualityPoint?.adapterInputQuality == nil
       && oldQualityPoint?.batteryPowerQuality == nil
       && oldQualityPoint?.chargingPowerQuality == nil,
       "旧历史缺少质量字段时保持未知，不能自动升级为稳定值")
let archiveBase = RealtimeDataPoint(timestamp: hoverBase, voltage: 13, amperage: 100,
                                    power: 10, temperature: 30, percent: 80,
                                    isOnAC: true, adapterRatedPower: 65,
                                    adapterDescription: "pd charger",
                                    cycleCount: 200, healthPercent: 95,
                                    appleRawBatteryVoltage: 12.8,
                                    instantAmperage: 200,
                                    systemVoltageIn: 20,
                                    systemCurrentIn: 3.0)
let archiveNext = RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(10), voltage: 13.2,
                                    amperage: 300, power: 14, temperature: 32, percent: 80,
                                    isOnAC: true, adapterRatedPower: 30,
                                    adapterDescription: "compact pd charger",
                                    cycleCount: 200, healthPercent: 95,
                                    appleRawBatteryVoltage: 13.0,
                                    instantAmperage: 400,
                                    systemVoltageIn: 20,
                                    systemCurrentIn: 3.2)
let archiveBucket = TelemetryHistoryArchive.appending(
    archiveNext,
    to: TelemetryHistoryArchive.appending(archiveBase, to: [])
)
expect(archiveBucket.count == 1 && archiveBucket[0].sampleCount == 2
       && abs(archiveBucket[0].power - 12) < 0.001
       && abs((archiveBucket[0].appleRawBatteryVoltage ?? 0) - 12.9) < 0.001
       && abs((archiveBucket[0].instantAmperage ?? 0) - 300) < 0.001,
       "永久档案把同一三分钟桶压成带真实样本数的均值")
expect(archiveBucket[0].adapterRatedPower == 30
       && archiveBucket[0].adapterDescription == "compact pd charger",
       "适配器身份在归档桶中取最新状态，不把 65W 与 30W 平均成虚构规格")
let archiveInvalidPower = TelemetryHistoryArchive.appending(
    RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(15), voltage: 13.1,
                      amperage: 50, power: 11, temperature: 31, percent: 80,
                      isOnAC: true, adapterRatedPower: 30,
                      adapterDescription: "compact pd charger"),
    to: archiveBucket
)
expect(archiveInvalidPower[0].inputPower == nil
       && archiveInvalidPower[0].adapterOutputPower == nil
       && archiveInvalidPower[0].chargingPower == nil,
       "三分钟归档遇到确认中的 nil 功率会清空旧值，不跨样本伪造稳定输入")
let archiveUnplugged = TelemetryHistoryArchive.appending(
    RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(20), voltage: 13,
                      amperage: -300, power: 12, temperature: 31, percent: 80,
                      isOnAC: false),
    to: archiveBucket
)
expect(archiveUnplugged[0].isOnAC == false
       && archiveUnplugged[0].adapterRatedPower == nil
       && archiveUnplugged[0].adapterDescription == nil
       && archiveUnplugged[0].systemVoltageIn == nil
       && archiveUnplugged[0].systemCurrentIn == nil,
       "同一归档桶内拔出电源会清空充电器身份，并保留 0W 状态所需的断开标志")
let retentionNow = hoverBase.addingTimeInterval(24 * 60 * 60)
let retentionFixture = [
    RealtimeDataPoint(timestamp: retentionNow.addingTimeInterval(-24 * 60 * 60 - 1),
                      voltage: 13, amperage: 0, power: 8, temperature: 30, percent: 100),
    RealtimeDataPoint(timestamp: retentionNow.addingTimeInterval(-24 * 60 * 60),
                      voltage: 13, amperage: 0, power: 9, temperature: 30, percent: 100),
    RealtimeDataPoint(timestamp: retentionNow,
                      voltage: 13, amperage: 0, power: 10, temperature: 30, percent: 100),
]
let retainedFixture = BatteryService.retainedRealtimeSamples(retentionFixture, now: retentionNow)
expect(retainedFixture.map(\.power) == [9, 10],
       "重启恢复时只保留最近 24 小时，边界点保留、过期点丢弃")

// 每个「有真实序列」的问号面板都必须带图；没有序列的不许硬画
let trendSnapshot = DashboardMetricSnapshot(data: wholeMacInputData, realtimeData: adapterPoints)
let panelsWithTrend: [(String, MetricHelpContent)] = [
    ("当前功率", DashboardHelp.power(trendSnapshot)),
    ("充电功率", DashboardHelp.chargingPower(trendSnapshot)),
    ("适配器输出功率", DashboardHelp.adapterOutputPower(trendSnapshot)),
    ("电池温度", DashboardHelp.temperature(trendSnapshot)),
    ("电池组电压", DashboardHelp.batteryVoltage(trendSnapshot)),
    ("原始电池组电压", DashboardHelp.rawBatteryVoltage(trendSnapshot)),
    ("输入电压", DashboardHelp.inputVoltage(trendSnapshot)),
    ("平滑电池电流", DashboardHelp.smoothedBatteryCurrent(trendSnapshot)),
    ("瞬时电池电流", DashboardHelp.instantBatteryCurrent(trendSnapshot)),
    ("输入电流", DashboardHelp.inputCurrent(trendSnapshot)),
]
for (name, panel) in panelsWithTrend {
    expect(panel.trend?.isPlottable == true,
           "\(name) 的问号面板带得出趋势图 [\(panel.trend?.points.count ?? -1) 点]")
}
// 折线只画封闭桶，最新读数一律靠 currentValue 标记点承载。漏传一张卡，
// 那张卡的顶部数字就会和折线末点长期打架（实测 11.51W 对 5.4W、1835mA 对
// 918mA）。这里逐张兜住，不靠改动的人记得。
// 温度单独一组：0℃ 是解析失败的哨兵值，折线本身也用 `> 0` 滤掉，
// 所以只有拿到真实温度时才该出现标记点。
var warmTrendData = wholeMacInputData
warmTrendData.temperatureCelsius = 30.4
let warmTrendSnapshot = DashboardMetricSnapshot(data: warmTrendData, realtimeData: adapterPoints)
expect(DashboardHelp.temperature(warmTrendSnapshot).trend?.currentValue == 30.4
       && DashboardHelp.temperature(trendSnapshot).trend?.currentValue == nil,
       "温度有真实读数时才带当前值标记点，0℃ 哨兵值不画点")

let panelsNeedingCurrentMark: [(String, MetricHelpContent)] = panelsWithTrend.filter {
    $0.0 != "电池温度"
} + [
    ("电池电量", DashboardHelp.stateOfCharge(trendSnapshot)),
    ("放电功率", DashboardHelp.dischargingPower(trendSnapshot)),
    ("充电电流", DashboardHelp.chargingCurrent(trendSnapshot)),
    ("放电电流", DashboardHelp.dischargingCurrent(trendSnapshot)),
    ("系统充满时间", DashboardHelp.timeToFull(trendSnapshot)),
]
for (name, panel) in panelsNeedingCurrentMark {
    expect(panel.trend?.currentValue != nil,
           "\(name) 的折线带当前值标记点，最新读数不会只停在卡片顶部")
}
for (name, panel) in panelsNeedingCurrentMark {
    expect(panel.trend?.currentTimestamp != nil,
           "\(name) 的当前值标记点带真实读取时刻，不复用桶中心时间")
}
expect(DashboardHelp.stateOfCharge(trendSnapshot).additionalTrends
        .allSatisfy { $0.currentValue != nil },
       "电量帮助的两张 mAh 子图同样带当前值标记点")
expect(DashboardHelp.adapterPower(trendSnapshot).adapterUsage?.trend.isPlottable == true,
       "适配器功率问号面板用独立的规格阶梯历史")
expect(DashboardHelp.temperature(trendSnapshot).trend?.unit == "℃"
       && DashboardHelp.temperature(trendSnapshot).trend?.baselineAtZero == false,
       "温度曲线用摄氏度且不从 0 起，否则几度的波动会被压平")
expect(DashboardHelp.power(trendSnapshot).trend?.baselineAtZero == true,
       "功率曲线从 0 起，「一半的瓦数」就该看起来是一半")
expect(DashboardHelp.batteryVoltage(trendSnapshot).trend?.baselineAtZero == false
       && DashboardHelp.rawBatteryVoltage(trendSnapshot).trend?.valueFractionDigits == 2,
       "两种电池电压用 V、两位小数和非零基线显示细小变化")
expect(DashboardHelp.smoothedBatteryCurrent(trendSnapshot).trend?.baselineAtZero == false
       && DashboardHelp.instantBatteryCurrent(trendSnapshot).trend?.points.contains(where: { $0.value > 0 }) == true,
       "带符号电池电流使用可容纳负值的纵轴，并保留独立瞬时序列")
let signedCurrentPoints = [-600.0, 0, 700].enumerated().map { offset, current in
    RealtimeDataPoint(
        timestamp: hoverBase.addingTimeInterval(Double(offset * 10)),
        voltage: 12.8,
        amperage: current,
        power: 10,
        temperature: 30,
        percent: 70,
        instantAmperage: current
    )
}
let signedCurrentSnapshot = DashboardMetricSnapshot(
    data: wholeMacInputData,
    realtimeData: signedCurrentPoints
)
expect(DashboardHelp.smoothedBatteryCurrent(signedCurrentSnapshot).trend?.points.map(\.value) == [-600, 0, 700]
       && DashboardHelp.instantBatteryCurrent(signedCurrentSnapshot).trend?.points.map(\.value) == [-600, 0, 700],
       "平滑和瞬时电流趋势都保留负值、零和正值")
let inputEpochPoints = [
    RealtimeDataPoint(timestamp: hoverBase, voltage: 12.8, amperage: 0, power: 10,
                      temperature: 30, percent: 70, isOnAC: true,
                      powerEpochID: 1, systemVoltageIn: 20, systemCurrentIn: 3),
    RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(10), voltage: 12.8, amperage: 0,
                      power: 10, temperature: 30, percent: 70, isOnAC: true,
                      powerEpochID: 1, systemVoltageIn: 20, systemCurrentIn: 3),
    RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(20), voltage: 12.8, amperage: 0,
                      power: 10, temperature: 30, percent: 70, isOnAC: false),
    RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(30), voltage: 12.8, amperage: 0,
                      power: 10, temperature: 30, percent: 70, isOnAC: true,
                      powerEpochID: 2, systemVoltageIn: 15, systemCurrentIn: 2),
    RealtimeDataPoint(timestamp: hoverBase.addingTimeInterval(40), voltage: 12.8, amperage: 0,
                      power: 10, temperature: 30, percent: 70, isOnAC: true,
                      powerEpochID: 2, systemVoltageIn: 15, systemCurrentIn: 2),
]
let inputEpochSnapshot = DashboardMetricSnapshot(data: wholeMacInputData, realtimeData: inputEpochPoints)
let inputEpochTrend = DashboardHelp.inputVoltage(inputEpochSnapshot).trend
expect(Set(inputEpochTrend?.points.map(\.segmentID) ?? []).count == 2
       && inputEpochTrend?.preservesSourceSegments == true,
       "输入电压趋势在拔插与新 epoch 边界断线，不连接两个适配器会话")
// 十分钟缓冲区里它们是一条纹丝不动的直线，画出来等于假装有分辨率
expect(DashboardHelp.cycleCount(trendSnapshot).trend == nil
       && DashboardHelp.health(trendSnapshot).trend == nil,
       "循环次数和健康度不配趋势图")
// 缓冲区还没攒够两点时退回提示，不画一条只有一个点的线
expect(DashboardHelp.power(
    DashboardMetricSnapshot(data: wholeMacInputData, realtimeData: Array(adapterPoints.prefix(1)))
).trend?.isPlottable == false, "只有一个采样点时不画线，显示正在积累")

print("── 14e) 指标卡趋势线")
expect(MetricSparkline.normalised([]).isEmpty && MetricSparkline.normalised([7.0]).isEmpty,
       "少于两个点不画线")
expect(MetricSparkline.normalised([10, 20, 30]) == [0, 0.5, 1], "三点线性归一化到 0…1")
expect(MetricSparkline.normalised([11.00, 11.02, 10.99]) == [0.5, 0.5, 0.5],
       "极窄区间按平线画在中间高度，不把 0.03W 的抖动放大成山脉")
expect(MetricSparkline.normalised([1, Double.nan, 3, 5]).count == 3, "非有限值被剔除")

print("── 15a) 帮助面板改成按需构造后的两个身份约束")
// 诊断页那一行用 helpID 判断「开着的是不是我」，它必须和 help.id 完全相同，
// 否则实时刷新会静默失效（面板卡在打开那一刻的数字）。
let anomalyReading = SystemFieldReading(
    metadata: SystemFieldMetadata(layer: 2, source: "AppleSmartBattery / IORegistry",
                                  group: "电气", path: "InstantAmperage", declaredType: "Int",
                                  unit: "mA", meaning: "", reliability: "", recommendation: "",
                                  valueStars: 2, note: ""),
    value: "-1400", runtimeType: "Int", isAvailable: true,
    anomalyLevel: .attention, anomalyReason: ""
)
expect(anomalyReading.helpID == anomalyReading.help.id,
       "行的 helpID 与它构造出的面板 id 一致，实时刷新才认得出自己")
expect(anomalyReading.help(showSystemFieldNames: false).title == anomalyReading.metadata.localizedMeaning
       && anomalyReading.help(showSystemFieldNames: true).title == anomalyReading.metadata.path,
       "系统字段帮助标题会随开关在友好名称与原始路径间切换")
expect(anomalyReading.value == "-1400"
       && anomalyReading.help(showSystemFieldNames: false).result == anomalyReading.help(showSystemFieldNames: true).result,
       "切换只改变展示内容，不改变采集值或帮助面板结果")
// ReferenceMetric 的 id 曾经取自 help.id，等于为了认行而构造整个面板；改用标题后
// 仍必须唯一，否则 ForEach 会错乱。
let referenceTitles = [
    L("insight.factor.balance"), L("insight.factor.resistance"),
    L("insight.factor.cycles"), L("p.design_capacity"),
]
expect(Set(referenceTitles).count == referenceTitles.count,
       "参考指标表的标题互不重复，可以充当行标识 [\(referenceTitles)]")

print("── 15b) 有意义字段的预计算集合与逐行判定一致")
// 把每帧重算改成集合查表后，两条路径必须给出完全相同的结果，否则「有意义」标签页会静默漏字段
let mismatched = SystemFieldCatalog.fields.filter {
    SystemFieldCatalog.meaningfulIDs.contains($0.id) != $0.isMeaningfulByDefault
}
expect(mismatched.isEmpty,
       "预计算集合与 isMeaningfulByDefault 对全部 \(SystemFieldCatalog.fields.count) 个字段结果一致"
       + (mismatched.isEmpty ? "" : "，不一致 \(mismatched.map(\.path))"))

print("── 16) 工作台 464 行的换算值")
// 原始值永远在前，换算只是辅助——这是证据表，不能用换算替换实测值
expect(SystemFieldValueConversion.suffix(for: "207", unit: "分钟") == "3 h 27 m",
       "分钟换算成小时分钟，与结果卡同格式")
expect(SystemFieldValueConversion.suffix(for: "65535", unit: "分钟") == nil,
       "分钟字段的 65535 哨兵不换算")
expect(SystemFieldValueConversion.suffix(for: "-1", unit: "分钟") == nil,
       "IOPowerSources 的 -1「计算中」不换算成负小时")
expect(SystemFieldValueConversion.suffix(for: "-1400", unit: "mA") == "-1.40 A",
       "mA 换算保留负号 [\(SystemFieldValueConversion.suffix(for: "-1400", unit: "mA") ?? "nil")]")
expect(SystemFieldValueConversion.suffix(for: "12461", unit: "mV") == "12.46 V", "mV 换算成 V")
expect(SystemFieldValueConversion.suffix(for: "3046", unit: "原始温标")?.contains("30.5") == true,
       "原始温标走与全局一致的温度解码 [\(SystemFieldValueConversion.suffix(for: "3046", unit: "原始温标") ?? "nil")]")
expect(SystemFieldValueConversion.suffix(for: "true", unit: "布尔") == nil
       && SystemFieldValueConversion.suffix(for: "4629", unit: "mAh") == nil
       && SystemFieldValueConversion.suffix(for: "80", unit: "%") == nil,
       "没有换算价值的单位不硬凑")
expect(SystemFieldValueConversion.suffix(for: "—", unit: "mA") == nil,
       "无值时不换算")

let conversionField = SystemFieldReading(
    metadata: SystemFieldMetadata(layer: 2, source: "AppleSmartBattery / IORegistry",
                                  group: "续航", path: "TimeRemaining", declaredType: "Int",
                                  unit: "分钟", meaning: "", reliability: "", recommendation: "",
                                  valueStars: 3, note: ""),
    value: "207", runtimeType: "Int", isAvailable: true,
    anomalyLevel: .none, anomalyReason: ""
)
expect(conversionField.convertedValue == "207 (3 h 27 m)",
       "工作台单元格是原始值在前、换算在括号里 [\(conversionField.convertedValue)]")

// 同一个数字在概览卡和问号面板里必须同名
let labelHelp = DashboardHelp.runtime(runtimeSnapshot)
expect(labelHelp.comparisonResults.map(\.title) == [
    L("p.runtime_system_label"), L("p.runtime_stable_label"), L("p.runtime_current_label"),
], "概览卡与问号面板共用同一组口径标题")

// MARK: - 容量放电速度

print("── 容量放电速度：五分钟实测、断段与趋势口径")

expect(DashboardOverviewMetric.allCases == [
    .currentPower, .adapterPower, .adapterOutputPower,
    .chargingPower, .dischargePower, .chargingCurrent, .timeToFull, .dischargeCurrent,
    .batteryLevel, .dischargeRate, .temperature, .cycles, .health,
    .batteryVoltage, .inputVoltage, .inputCurrent,
    .averagePower1m, .averagePower5m, .averagePower10m, .averagePower30m,
], "总览二十个指标身份保持稳定")

expect(DashboardOverviewMetricGroup.allCases == [
    .batteryBasic, .batteryDischarge, .batteryCharging, .charger, .computer,
], "总览按电池基本参数、放电、充电、充电器、电脑主机顺序分组")
expect(DashboardOverviewMetricGroup.batteryBasic.defaultMetrics == [
    .batteryLevel, .batteryVoltage, .health, .cycles, .temperature,
] && DashboardOverviewMetricGroup.batteryDischarge.defaultMetrics == [
    .dischargePower, .dischargeCurrent, .dischargeRate,
] && DashboardOverviewMetricGroup.batteryCharging.defaultMetrics == [
    .chargingPower, .chargingCurrent, .timeToFull,
] && DashboardOverviewMetricGroup.charger.defaultMetrics == [
    .adapterPower, .adapterOutputPower, .inputVoltage, .inputCurrent,
  ] && DashboardOverviewMetricGroup.computer.defaultMetrics == [
    .currentPower, .averagePower1m, .averagePower5m, .averagePower10m, .averagePower30m,
  ],
       "二十卡按数据关系排成电池三小组、充电器组和电脑主机组")
expect(Set(DashboardOverviewMetricGroup.allCases.flatMap(\.defaultMetrics))
        == Set(DashboardOverviewMetric.allCases),
       "分组必须无遗漏覆盖全部二十项指标")

let overviewOrderSuite = "BatteryMonitorTests.OverviewMetricOrder.\(UUID().uuidString)"
let overviewOrderDefaults = UserDefaults(suiteName: overviewOrderSuite)!
overviewOrderDefaults.removePersistentDomain(forName: overviewOrderSuite)
let overviewOrder = DashboardOverviewSettings(defaults: overviewOrderDefaults)
expect(overviewOrder.metrics(in: .batteryBasic)
       == DashboardOverviewMetricGroup.batteryBasic.defaultMetrics,
       "首次启动使用每组 canonical 默认顺序")
let firstHoverOrder = DashboardOverviewSettings.orderByMoving(
    .batteryLevel,
    onto: .health,
    in: DashboardOverviewMetricGroup.batteryBasic.defaultMetrics,
    allowed: DashboardOverviewMetricGroup.batteryBasic.defaultMetrics
)
let returnHoverOrder = firstHoverOrder.flatMap {
    DashboardOverviewSettings.orderByMoving(
        .batteryLevel,
        onto: .batteryVoltage,
        in: $0,
        allowed: DashboardOverviewMetricGroup.batteryBasic.defaultMetrics
    )
}
expect(firstHoverOrder == [
    .batteryVoltage, .health, .batteryLevel, .cycles, .temperature,
] && returnHoverOrder == DashboardOverviewMetricGroup.batteryBasic.defaultMetrics,
       "拖动预览会移动空位，向前或向后经过卡片时两侧顺序连续让位")
expect(
    DashboardOverviewSettings.destinationIndex(
        forDraggedCenterX: 299.9,
        comparedWith: [300, 500, 700, 900]
    ) == 0
    && DashboardOverviewSettings.destinationIndex(
        forDraggedCenterX: 300,
        comparedWith: [300, 500, 700, 900]
    ) == 0
    && DashboardOverviewSettings.destinationIndex(
        forDraggedCenterX: 300.1,
        comparedWith: [300, 500, 700, 900]
    ) == 1
    && DashboardOverviewSettings.destinationIndex(
        forDraggedCenterX: 900.1,
        comparedWith: [300, 500, 700, 900]
    ) == 4,
    "拖动卡与其他卡中轴线的左右顺序真正反转后才换位"
)
expect(
    DashboardOverviewSettings.orderByMoving(
        .batteryLevel,
        to: 3,
        in: DashboardOverviewMetricGroup.batteryBasic.defaultMetrics,
        allowed: DashboardOverviewMetricGroup.batteryBasic.defaultMetrics
    ) == [.batteryVoltage, .health, .cycles, .batteryLevel, .temperature],
    "中轴线跨过多个卡片时直接落到对应槽位"
)
expect(!overviewOrder.commit(
    [.batteryLevel, .batteryVoltage],
    in: .batteryBasic
) && overviewOrder.metrics(in: .batteryBasic)
        == DashboardOverviewMetricGroup.batteryBasic.defaultMetrics,
       "预览提交必须是完整同组排列，部分或跨组成员不能持久化")
expect(overviewOrder.move(.temperature, onto: .batteryVoltage, in: .batteryBasic)
       && overviewOrder.metrics(in: .batteryBasic) == [
            .batteryLevel, .temperature, .batteryVoltage, .health, .cycles,
       ], "同组拖拽把卡片移动到目标卡片位置")
expect(!overviewOrder.move(.adapterPower, onto: .batteryLevel, in: .batteryBasic)
       && overviewOrder.metrics(in: .charger)
            == DashboardOverviewMetricGroup.charger.defaultMetrics,
       "跨组拖拽被拒绝且两个组顺序都不受影响")
let restoredOverviewOrder = DashboardOverviewSettings(defaults: overviewOrderDefaults)
expect(restoredOverviewOrder.metrics(in: .batteryBasic)
       == overviewOrder.metrics(in: .batteryBasic),
       "同组自定义顺序在重启后恢复")
overviewOrderDefaults.set(
    ["temperature", "unknown.future.metric", "temperature"],
    forKey: "dashboard.overview.metricOrder.batteryBasic"
)
let migratedOverviewOrder = DashboardOverviewSettings(defaults: overviewOrderDefaults)
expect(migratedOverviewOrder.metrics(in: .batteryBasic) == [
    .temperature, .batteryLevel, .batteryVoltage, .health, .cycles,
], "旧设置过滤未知和重复项，并把新增指标按默认顺序补到末尾")
overviewOrderDefaults.set(
    ["chargingPower", "chargingCurrent"],
    forKey: "dashboard.overview.metricOrder.batteryCharging"
)
let migratedChargingOrder = DashboardOverviewSettings(defaults: overviewOrderDefaults)
expect(migratedChargingOrder.metrics(in: .batteryCharging) == [
    .chargingPower, .chargingCurrent, .timeToFull,
], "旧版充电组顺序会自动追加系统充满时间卡")
overviewOrderDefaults.removePersistentDomain(forName: overviewOrderSuite)

func dischargeSamples(
    count: Int,
    endingAt end: Date,
    step: TimeInterval = 10,
    onAC: Bool = false,
    amperage: Double = -1_000,
    maxCapacity: (Int) -> Int? = { _ in nil },
    capacity: (Int) -> Int?
) -> [RealtimeDataPoint] {
    (0..<count).map { index in
        RealtimeDataPoint(
            timestamp: end.addingTimeInterval(-Double(count - 1 - index) * step),
            voltage: 12.9,
            amperage: amperage,
            power: 12,
            temperature: 31,
            percent: 70,
            isOnAC: onAC,
            rawCurrentCapacity: capacity(index),
            rawMaxCapacity: maxCapacity(index)
        )
    }
}

let dischargeNow = Date(timeIntervalSince1970: 1_770_100_000)
expect(!BatteryDischargeRate.observationWasInterrupted(
    previous: dischargeNow.addingTimeInterval(-10), current: dischargeNow
) && BatteryDischargeRate.observationWasInterrupted(
    previous: dischargeNow.addingTimeInterval(-26), current: dischargeNow
), "十秒正常轮询保持当前值，超过 25 秒的休眠/中断立即触发重算")
var dischargeBattery = data(from: healthyDetail(), onAC: false)
dischargeBattery.lastUpdated = dischargeNow
dischargeBattery.amperage = -1_000

// 十秒轮询里容量计约一分钟才跳一次；31 点覆盖完整 300 秒。
let standardDischarge = dischargeSamples(count: 31, endingAt: dischargeNow) { index in
    4_000 - (index / 6) * 6
}
let standardState = BatteryDischargeRate.resolve(
    data: dischargeBattery,
    samples: standardDischarge,
    now: dischargeNow
)
if case let .measured(point) = standardState {
    let expected = 30.0 / 4_107.0 * 100 / 5
    expect(abs(point.percentPerMinute - expected) < 0.0001,
           "300 秒下降 30mAh：Δ容量÷当前 FCC÷分钟数 [\(point.percentPerMinute)]")
    expect(point.windowSeconds == 300
           && point.olderCapacityMilliampHours == 4_000
           && point.newerCapacityMilliampHours == 3_970,
           "实测结果保留实际窗口与两端容量")
} else {
    expect(false, "完整五分钟放电窗口应产生实测值 [\(standardState)]")
}

// 真机上电量计几乎每帧都在微调 FCC：实测 Mac16,12 三分钟内 4081 → 4082 → 4080，
// 约 110 秒一次，比 240 秒的最小窗口更快。旧口径「变了就断段」让这张卡在真机上
// 空了 13 分钟而电池明明在掉电。夹具此前一律把 rawMaxCapacity 写死，漏掉了这条路径。
let wobblingMaxCapacity = dischargeSamples(
    count: 31,
    endingAt: dischargeNow,
    maxCapacity: { index in 4_107 + [0, 1, -1][index % 3] }
) { index in
    4_000 - (index / 6) * 6
}
if case let .measured(point) = BatteryDischargeRate.resolve(
    data: dischargeBattery, samples: wobblingMaxCapacity, now: dischargeNow
) {
    // 分母取传入的 FCC 标量，不是逐点值，所以抖动一点都不进计算结果。
    let expected = 30.0 / 4_107.0 * 100 / 5
    expect(abs(point.percentPerMinute - expected) < 0.0001
           && point.windowSeconds == 300,
           "FCC 每帧 ±2mAh 抖动不断段，速度与恒定 FCC 时逐位一致 [\(point.percentPerMinute)]")
} else {
    expect(false, "FCC 抖动幅度远小于校准阈值时必须仍出实测值")
}

// 校准是跳变。阈值是 FCC 的 0.5%（4_107 上约 20.5mAh），+60 必须照旧断段：
// 断点后只剩 150 秒，不足 minimumWindowSeconds。
let calibratedMaxCapacity = dischargeSamples(
    count: 31,
    endingAt: dischargeNow,
    maxCapacity: { index in index < 15 ? 4_107 : 4_167 }
) { index in
    4_000 - (index / 6) * 6
}
expect(BatteryDischargeRate.resolve(data: dischargeBattery,
                                    samples: calibratedMaxCapacity,
                                    now: dischargeNow) == .collecting,
       "FCC 跳变超过 0.5% 判为校准，照旧断段而不是把跳变算进速度")

let flatDischarge = dischargeSamples(count: 31, endingAt: dischargeNow) { _ in 4_000 }
expect(BatteryDischargeRate.resolve(data: dischargeBattery,
                                    samples: flatDischarge,
                                    now: dischargeNow).measuredPoint?.percentPerMinute == 0,
       "完整窗口容量未下降时显示 0.00 %/min")
let shortDischarge = dischargeSamples(count: 24, endingAt: dischargeNow) { index in 4_000 - index }
expect(BatteryDischargeRate.resolve(data: dischargeBattery,
                                    samples: shortDischarge,
                                    now: dischargeNow) == .collecting,
       "不足 240 秒时显示正在收集，不使用瞬时电流兜底")

var missingCapacityBattery = dischargeBattery
missingCapacityBattery.hardwareDetail.presentRawFields.remove("AppleRawCurrentCapacity")
expect(BatteryDischargeRate.resolve(data: missingCapacityBattery,
                                    samples: standardDischarge,
                                    now: dischargeNow) == .unavailable,
       "AppleRawCurrentCapacity 缺失时显示不可用")
var missingFCCBattery = dischargeBattery
missingFCCBattery.hardwareDetail.presentRawFields.remove("AppleRawMaxCapacity")
expect(BatteryDischargeRate.resolve(data: missingFCCBattery,
                                    samples: standardDischarge,
                                    now: dischargeNow) == .unavailable,
       "当前 FCC 缺失时显示不可用，不拿其他容量字段冒充")

var chargingNowBattery = dischargeBattery
chargingNowBattery.isOnAC = true
chargingNowBattery.isCharging = true
chargingNowBattery.amperage = 1_000
chargingNowBattery.hardwareDetail.instantAmperage = 1_000
chargingNowBattery.hardwareDetail.presentRawFields.insert("InstantAmperage")
expect(BatteryDischargeRate.resolve(data: chargingNowBattery,
                                    samples: standardDischarge,
                                    now: dischargeNow) == .notDischarging,
       "当前充电时立即停止放电计算")

var pluggedDischargeBattery = dischargeBattery
pluggedDischargeBattery.isOnAC = true
pluggedDischargeBattery.amperage = -1_000
pluggedDischargeBattery.hardwareDetail.instantAmperage = -1_000
pluggedDischargeBattery.hardwareDetail.presentRawFields.insert("InstantAmperage")
let pluggedDischarge = dischargeSamples(count: 31, endingAt: dischargeNow,
                                         onAC: true, amperage: -1_000) { index in
    4_000 - index
}
expect(BatteryDischargeRate.resolve(data: pluggedDischargeBattery,
                                    samples: pluggedDischarge,
                                    now: dischargeNow).measuredPoint != nil,
       "接电但电池侧低于 −0.5W 时仍按真实放电计算")

let chargingBreak = dischargeSamples(count: 31, endingAt: dischargeNow) { index in
    index < 20 ? 4_000 - index : 3_980 - (index - 20)
}.enumerated().map { index, point in
    guard index == 20 else { return point }
    return RealtimeDataPoint(timestamp: point.timestamp, voltage: point.voltage,
                             amperage: 1_000, power: point.power,
                             temperature: point.temperature, percent: point.percent,
                             isOnAC: true, rawCurrentCapacity: point.rawCurrentCapacity)
}
expect(BatteryDischargeRate.resolve(data: dischargeBattery,
                                    samples: chargingBreak,
                                    now: dischargeNow) == .collecting,
       "充电切换会断段，不能把切换前后的容量拼成五分钟")

let recalibrationBreak = dischargeSamples(count: 31, endingAt: dischargeNow) { index in
    index < 20 ? 4_000 - index : 4_020 - (index - 20)
}
expect(BatteryDischargeRate.resolve(data: dischargeBattery,
                                    samples: recalibrationBreak,
                                    now: dischargeNow) == .collecting,
       "容量反向校准会立即断段重算")
let sleepBreak = dischargeSamples(count: 20,
                                  endingAt: dischargeNow.addingTimeInterval(-600)) { index in
    4_000 - index
} + dischargeSamples(count: 11, endingAt: dischargeNow) { index in 3_970 - index }
expect(BatteryDischargeRate.resolve(data: dischargeBattery,
                                    samples: sleepBreak,
                                    now: dischargeNow) == .collecting,
       "休眠或采样中断后的短新段不会跨缺口计算")

let archiveDischarge = dischargeSamples(count: 481, endingAt: dischargeNow,
                                        step: 180) { index in 4_500 - index }.map {
    RealtimeDataPoint(timestamp: $0.timestamp, voltage: $0.voltage,
                      amperage: $0.amperage, power: $0.power,
                      temperature: $0.temperature, percent: $0.percent,
                      isOnAC: false, rawCurrentCapacity: $0.rawCurrentCapacity,
                      sampleCount: 18)
}
let archiveRates = BatteryDischargeRate.history(samples: archiveDischarge,
                                                fullChargeCapacity: 4_107)
expect(!archiveRates.isEmpty
       && archiveRates.first?.windowSeconds == 360
       && archiveRates.last?.timestamp == dischargeNow,
       "三分钟历史档案在 240–420 秒内选最接近五分钟的 6 分钟窗口，并覆盖 24 小时")
let oldHistoryWithoutCapacity = archiveDischarge.map {
    RealtimeDataPoint(timestamp: $0.timestamp, voltage: $0.voltage,
                      amperage: $0.amperage, power: $0.power,
                      temperature: $0.temperature, percent: $0.percent,
                      isOnAC: $0.isOnAC, rawCurrentCapacity: nil,
                      sampleCount: $0.sampleCount)
}
expect(BatteryDischargeRate.history(samples: oldHistoryWithoutCapacity,
                                    fullChargeCapacity: 4_107).isEmpty,
       "旧历史缺容量字段时安全留空，不改写用户数据或编造趋势")

let levelHelp = DashboardHelp.stateOfCharge(
    DashboardMetricSnapshot(data: dischargeBattery, realtimeData: standardDischarge)
)
expect(levelHelp.trend?.unit == "%"
       && levelHelp.trend?.valueFractionDigits == 1
       && levelHelp.trend?.baselineAtZero == false,
       "电池电量抽屉使用一位小数且纵轴不从零起")
expect(levelHelp.title == dashboardText("shell.battery_level")
       && levelHelp.result.hasSuffix("%"),
       "电池电量卡/抽屉标题与百分比单位文案正确")
let rawCapacityTrendPoints = (0..<3).map { index in
    RealtimeDataPoint(
        timestamp: dischargeNow.addingTimeInterval(Double(index) * 60),
        voltage: 12.9,
        amperage: -1_000,
        power: 12,
        temperature: 31,
        percent: 70 - index,
        rawCurrentCapacity: 4_000 - index * 12,
        rawMaxCapacity: 4_107 - index
    )
}
let rawCapacityHelp = DashboardHelp.stateOfCharge(
    DashboardMetricSnapshot(data: dischargeBattery, realtimeData: rawCapacityTrendPoints)
)
expect(rawCapacityHelp.additionalTrends.count == 2
       && rawCapacityHelp.additionalTrends.map(\.unit) == ["mAh", "mAh"]
       && rawCapacityHelp.additionalTrends.allSatisfy {
           $0.valueFractionDigits == 0 && !$0.baselineAtZero
       },
       "原始剩余容量与当前满充容量各自使用独立 mAh 趋势图")
expect(rawCapacityHelp.additionalTrends[0].points.map(\.value) == [4_000, 3_988, 3_976]
       && rawCapacityHelp.additionalTrends[1].points.map(\.value) == [4_107, 4_106, 4_105],
       "两个容量趋势分别读取 AppleRawCurrentCapacity 与 AppleRawMaxCapacity 历史")
let measuredDischarge = standardState.measuredPoint!
let dischargeHelp = DashboardHelp.dischargeRate(
    DashboardMetricSnapshot(data: dischargeBattery, realtimeData: standardDischarge),
    state: standardState,
    history: [measuredDischarge,
              BatteryDischargeRatePoint(timestamp: dischargeNow.addingTimeInterval(10),
                                        percentPerMinute: measuredDischarge.percentPerMinute + 0.01,
                                        olderCapacityMilliampHours: 3_999,
                                        newerCapacityMilliampHours: 3_969,
                                        fullChargeCapacityMilliampHours: 4_107,
                                        windowSeconds: 300, segmentID: 1, sampleCount: 1)]
)
expect(dischargeHelp.trend?.unit == "%/min"
       && dischargeHelp.trend?.valueFractionDigits == 2
       && dischargeHelp.trend?.baselineAtZero == true
       && dischargeHelp.trend?.preservesSourceSegments == true,
       "放电速度抽屉使用两位小数、零基线并保留采样分段")
expect(dischargeHelp.title == dashboardText("shell.discharge_rate")
       && dischargeHelp.result.hasSuffix("%/min"),
       "容量放电速度卡/抽屉标题与固定 %/min 单位正确")
let dischargeStatusTexts = [
    DashboardHelp.dischargeStateText(.measured(measuredDischarge)),
    DashboardHelp.dischargeStateText(.collecting),
    DashboardHelp.dischargeStateText(.notDischarging),
    DashboardHelp.dischargeStateText(.unavailable),
]
expect(dischargeStatusTexts.allSatisfy { !$0.isEmpty && !$0.hasPrefix("p.") }
       && Set(dischargeStatusTexts).count == 4,
       "实测、正在收集、未放电和不可用四种状态都有独立本地化文案")
expect(dischargeHelp.rawFields.contains { $0.name == "Derived.DischargeWindowStartCapacity" }
       && dischargeHelp.rawFields.contains { $0.name == "Derived.DischargeWindowEndCapacity" }
       && dischargeHelp.rawFields.contains { $0.name == "Derived.DischargeWindow" },
       "放电抽屉列出窗口两端容量和实际窗口长度")
expect(MetricHelpDrawer.trendHoverText(
    MetricHelpTrendPoint(timestamp: dischargeNow, value: 0.1234),
    unit: "%/min", fractionDigits: 2
).contains("0.12 %/min"), "悬停读数按放电速度的两位小数显示")
let dischargeSparkline = MetricSparkline.normalised([0.10, 0.12, 0.14], minimumRange: 0.01)
expect(dischargeSparkline.count == 3
       && abs(dischargeSparkline[0]) < 0.0001
       && abs(dischargeSparkline[1] - 0.5) < 0.0001
       && abs(dischargeSparkline[2] - 1) < 0.0001,
       "放电迷你折线使用 0.01 最小量程，能看见正常小数变化")

let segmentedRateFixture = [
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(60), value: 0.10, segmentID: 0),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(120), value: 0.11, segmentID: 0),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(180), value: 0.08, segmentID: 1),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(240), value: 0.09, segmentID: 1),
    MetricHelpTrendPoint(timestamp: trendBase.addingTimeInterval(600), value: 0.09, segmentID: 1),
]
let segmentedRateTrend = MetricHelpTrendRange.tenMinutes.chartPoints(
    from: segmentedRateFixture,
    preservesSourceSegments: true
)
expect(Set(segmentedRateTrend.map(\.segmentID)) == Set([0, 1])
       && segmentedRateTrend.allSatisfy { $0.quality == .measured },
       "放电三档趋势保留休眠/充电/校准分段且不跨缺口插值")

// MARK: - 充电速度预测

print("── 充电速度预测：实测优先、功率兜底、两道钳位")

/// 构造一串充电中的实时样本。`capacities` 从旧到新，间隔 `step` 秒。
func chargingSamples(_ capacities: [Int?], step: TimeInterval = 10,
                     endingAt end: Date, onAC: Bool = true) -> [RealtimeDataPoint] {
    let count = capacities.count
    return capacities.enumerated().map { index, capacity in
        RealtimeDataPoint(
            timestamp: end.addingTimeInterval(-Double(count - 1 - index) * step),
            voltage: 12.9, amperage: 2500, power: 12, temperature: 31, percent: 60,
            isOnAC: onAC, rawCurrentCapacity: capacity
        )
    }
}

let speedNow = Date(timeIntervalSince1970: 1_770_000_000)
var chargingBattery = data(from: healthyDetail(), onAC: true)
chargingBattery.isCharging = true
chargingBattery.percent = 60
chargingBattery.hardwareDetail.instantAmperage = 2500
chargingBattery.hardwareDetail.presentRawFields.insert("InstantAmperage")

// FCC 4107 mAh。120 秒内涨 100 mAh = 2.435% → 1.2175 %/min
let measuredSamples = chargingSamples([3900, 3900, 4000], step: 60, endingAt: speedNow)
let measured = ChargeSpeedEstimate.resolve(data: chargingBattery,
                                           samples: measuredSamples, now: speedNow)
expect(measured?.source == .measured,
       "有 120 秒且电量计确实变化的窗口时走实测口径 [\(String(describing: measured?.source))]")
if let measured {
    let expectedRate = 100.0 / 4107.0 * 100 / 2
    expect(abs(measured.percentPerMinute - expectedRate) < 0.001,
           "实测速率 = Δ容量÷FCC÷分钟数 [\(measured.percentPerMinute) vs \(expectedRate)]")
    expect(abs(measured.gainPercent(overMinutes: 10)
               - measured.gainPercent(overMinutes: 5) * 2) < 0.001,
           "未触发钳位时线性外推，10 分钟正好是 5 分钟的两倍")
}

// 电量计约 56 秒才发布一次，10 秒轮询会把同一个值重复十几遍。端点必须按
// 「值变过」来取，否则会把明明在充电的机器算成 0。
let stalledSamples = chargingSamples([3900, 3900, 3900, 3900, 3900, 3900, 3900, 4000, 4000,
                                      4000, 4000, 4000, 4000], step: 10, endingAt: speedNow)
let stalled = ChargeSpeedEstimate.resolve(data: chargingBattery,
                                          samples: stalledSamples, now: speedNow)
expect(stalled?.source == .measured && (stalled?.percentPerMinute ?? 0) > 0,
       "重复值不清零：跳过未刷新的样本，用真正变化过的那一对做端点")

// 窗口不够长 → 退回功率推算，而不是拿 20 秒的抖动当速率
let shortWindow = chargingSamples([3900, 4000], step: 20, endingAt: speedNow)
let shortResult = ChargeSpeedEstimate.resolve(data: chargingBattery,
                                              samples: shortWindow, now: speedNow)
expect(shortResult?.source == .estimated,
       "窗口短于 110 秒时退回功率推算 [\(String(describing: shortResult?.source))]")
if let shortResult {
    let expectedDerived = 2500.0 / 4107.0 * 100 / 60
    expect(abs(shortResult.percentPerMinute - expectedDerived) < 0.001,
           "功率推算速率 = 充电电流÷FCC÷60 [\(shortResult.percentPerMinute)]")
}

expect(ChargeSpeedEstimate.resolve(data: chargingBattery, samples: [], now: speedNow)?.source
       == .estimated, "刚插电没有历史样本时仍能给出功率推算值")

// 拔插过一次：跨越会话边界的样本不能拿来算
let brokenSession = [
    RealtimeDataPoint(timestamp: speedNow.addingTimeInterval(-120), voltage: 12.9,
                      amperage: 0, power: 12, temperature: 31, percent: 58,
                      isOnAC: false, rawCurrentCapacity: 3900),
    RealtimeDataPoint(timestamp: speedNow, voltage: 12.9, amperage: 2500, power: 12,
                      temperature: 31, percent: 60, isOnAC: true, rawCurrentCapacity: 4000),
]
expect(ChargeSpeedEstimate.resolve(data: chargingBattery,
                                   samples: brokenSession, now: speedNow)?.source == .estimated,
       "样本跨越拔电边界时不做差分，退回功率推算")

// 用户截图那一幕：96%、大功率进电，剩余空间只有 4%
var nearFull = chargingBattery
nearFull.percent = 96
let nearFullEstimate = ChargeSpeedEstimate.resolve(data: nearFull, samples: [], now: speedNow)
expect(nearFullEstimate?.headroomPercent == 4, "剩余空间 = 100 − 当前电量")
expect(nearFullEstimate.map { $0.gainPercent(overMinutes: 10) == 4 } == true,
       "满电附近按剩余空间封顶，不会预测出超过 4% 的进电量")
expect(nearFullEstimate.map { $0.percentPerMinute * 10 > 4 } == true,
       "这一幕的线性外推本来会超出剩余空间——确认钳位真的起了作用，不是恰好没超")

// 系统说这段时间内会充满，就按剩余空间给满，不再线性外推
var quickFinish = nearFull
quickFinish.hardwareDetail.avgTimeToFull = 3
if let q = ChargeSpeedEstimate.resolve(data: quickFinish, samples: [], now: speedNow) {
    expect(q.timeToFullMinutes == 3 && q.gainPercent(overMinutes: 5) == 4,
           "AvgTimeToFull ≤ 预测区间时直接给出全部剩余空间")
} else {
    expect(false, "充满还需 3 分钟时仍应给出充电速度预测")
}

var notCharging = chargingBattery
notCharging.isCharging = false
notCharging.amperage = 0
notCharging.hardwareDetail.instantAmperage = 0
notCharging.hardwareDetail.smoothedAmperage = 0
expect(ChargeSpeedEstimate.resolve(data: notCharging, samples: measuredSamples,
                                   now: speedNow) == nil,
       "没在充电时不给速度，交由界面退回裸电量")

var fullBattery = chargingBattery
fullBattery.percent = 100
expect(ChargeSpeedEstimate.resolve(data: fullBattery, samples: measuredSamples,
                                   now: speedNow) == nil,
       "已满电时不显示 +0%，返回 nil")

let decimalDemo = ChargeSpeedEstimate(
    percentPerMinute: 0.8,
    headroomPercent: 13,
    timeToFullMinutes: 20,
    source: .estimated,
    estimationBasis: .historicalProfile,
    evidenceAt: speedNow
)
expect(ChargingMomentumHero.projectionUpdatesPerSecond == 10
       && abs(ChargingMomentumHero.projectionRefreshInterval - 0.1) < 0.000001,
       "充电速度演示每 0.1 秒刷新一次，一秒显示十个连续拟合帧")
expect(abs(decimalDemo.percentPerSecond - 0.0133333333) < 0.000001,
       "87→91/5分钟折算为每秒约0.01333个百分点")
expect(abs(decimalDemo.simulatedPercent(startingAt: 87, afterSeconds: 37.5) - 87.5) < 0.000001,
       "系统没有88整数状态时，小数轨迹仍可连续拟合到87.50")
expect(decimalDemo.simulatedPercent(startingAt: 87, afterSeconds: 300) == 91,
       "速度演示可把87.00连续走到91.00，但不改真实电量")

let profileFrames = [
    RealtimeDataPoint(
        timestamp: speedNow.addingTimeInterval(-180), voltage: 13, amperage: 2_000,
        power: 12, temperature: 31, percent: 86, isOnAC: true,
        rawCurrentCapacity: 4_000, adapterRatedPower: 65, powerEpochID: 7,
        batteryFlowState: .charging, gaugeFrameAt: speedNow.addingTimeInterval(-180),
        rawMaxCapacity: 4_100
    ),
    RealtimeDataPoint(
        timestamp: speedNow.addingTimeInterval(-120), voltage: 13, amperage: 2_000,
        power: 12, temperature: 31, percent: 87, isOnAC: true,
        rawCurrentCapacity: 4_020, adapterRatedPower: 65, powerEpochID: 7,
        batteryFlowState: .charging, gaugeFrameAt: speedNow.addingTimeInterval(-120),
        rawMaxCapacity: 4_100
    ),
    RealtimeDataPoint(
        timestamp: speedNow.addingTimeInterval(-60), voltage: 13, amperage: 2_000,
        power: 12, temperature: 31, percent: 88, isOnAC: true,
        rawCurrentCapacity: 4_040, adapterRatedPower: 65, powerEpochID: 7,
        batteryFlowState: .charging, gaugeFrameAt: speedNow.addingTimeInterval(-60),
        rawMaxCapacity: 4_100
    ),
]
let historicalProfile = HistoricalChargeSpeedProfile.resolve(
    samples: profileFrames,
    adapterRatedWatts: 65,
    currentPercent: 87,
    now: speedNow
)
expect(historicalProfile?.segmentCount == 2
       && abs((historicalProfile?.percentPerMinute ?? 0) - (20.0 / 4_100 * 100)) < 0.000001,
       "冷启动历史只取同适配器功率、相近SOC的Gauge容量段中位速率")
expect(HistoricalChargeSpeedProfile.resolve(
    samples: profileFrames, adapterRatedWatts: 30, currentPercent: 87, now: speedNow
) == nil, "不同适配器功率的历史不能用于冷启动拟合")
expect(HistoricalChargeSpeedProfile.resolve(
    samples: profileFrames, adapterRatedWatts: 65, currentPercent: 50, now: speedNow
) == nil, "不同SOC阶段的历史不能用于冷启动拟合")

// MARK: - 离线充电 Benchmark

print("── 离线充电 Benchmark：严格 cohort、实测解锁与 95% 上限")

let benchmarkURL = testFixtureRoot.appendingPathComponent("charging-benchmark-test.json")
if let benchmarkData = try? Data(contentsOf: benchmarkURL),
   let benchmarkCatalog = try? JSONDecoder().decode(ChargingBenchmarkCatalog.self,
                                                    from: benchmarkData),
   let benchmarkCohort = benchmarkCatalog.cohorts.first {
    func benchmarkEstimate(_ rate: Double,
                           source: ChargeSpeedEstimate.Source = .measured) -> ChargeSpeedEstimate {
        ChargeSpeedEstimate(
            percentPerMinute: rate,
            headroomPercent: 50,
            timeToFullMinutes: 60,
            source: source,
            measuredWindowSeconds: source == .measured ? 120 : nil,
            evidenceAt: speedNow
        )
    }

    let estimatedLocked = benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.8, source: .estimated),
        modelIdentifier: "Mac16,12", currentPercent: 50, systemLoadWatts: 10
    )
    expect(estimatedLocked.state == .estimatedLocked,
           "推断速度禁止排名，等实测窗口完成后再解锁")

    expect(benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.8), modelIdentifier: "Mac99,1",
        currentPercent: 50, systemLoadWatts: 10
    ).state == .insufficientSample, "错误机型不能匹配参考 cohort")
    expect(benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.8), modelIdentifier: "Mac16,12",
        currentPercent: 70, systemLoadWatts: 10
    ).state == .insufficientSample, "错误 SOC 区间不能匹配参考 cohort")
    expect(benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.8), modelIdentifier: "Mac16,12",
        currentPercent: 50, systemLoadWatts: 20
    ).state == .insufficientSample, "错误负载档不能匹配参考 cohort")

    let smallCohort = ChargingBenchmarkCohort(
        id: benchmarkCohort.id, dataVersion: benchmarkCohort.dataVersion,
        methodVersion: benchmarkCohort.methodVersion,
        participantAggregation: benchmarkCohort.participantAggregation,
        source: benchmarkCohort.source,
        collectedAt: benchmarkCohort.collectedAt,
        modelIdentifier: benchmarkCohort.modelIdentifier,
        socRange: benchmarkCohort.socRange,
        systemLoadRangeWatts: benchmarkCohort.systemLoadRangeWatts,
        independentParticipants: 29,
        percentiles: benchmarkCohort.percentiles
    )
    expect(ChargingBenchmarkCatalog(schemaVersion: 1, cohorts: [smallCohort]).evaluate(
        estimate: benchmarkEstimate(0.8), modelIdentifier: "Mac16,12",
        currentPercent: 50, systemLoadWatts: 10
    ).state == .insufficientSample, "少于 30 位独立参与者不解锁排名")

    var nonMonotonic = benchmarkCohort.percentiles
    nonMonotonic[1] = ChargingBenchmarkPercentile(percentile: 10, percentPerMinute: 0.10)
    let invalidCohort = ChargingBenchmarkCohort(
        id: benchmarkCohort.id, dataVersion: benchmarkCohort.dataVersion,
        methodVersion: benchmarkCohort.methodVersion,
        participantAggregation: benchmarkCohort.participantAggregation,
        source: benchmarkCohort.source,
        collectedAt: benchmarkCohort.collectedAt,
        modelIdentifier: benchmarkCohort.modelIdentifier,
        socRange: benchmarkCohort.socRange,
        systemLoadRangeWatts: benchmarkCohort.systemLoadRangeWatts,
        independentParticipants: benchmarkCohort.independentParticipants,
        percentiles: nonMonotonic
    )
    expect(!invalidCohort.hasValidPercentiles
           && ChargingBenchmarkCatalog(schemaVersion: 1, cohorts: [invalidCohort]).evaluate(
                estimate: benchmarkEstimate(0.8), modelIdentifier: "Mac16,12",
                currentPercent: 50, systemLoadWatts: 10
           ).state == .insufficientSample,
           "分位点不严格单调时整个 cohort 作废")

    let below = benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.20), modelIdentifier: "Mac16,12",
        currentPercent: 50, systemLoadWatts: 10
    )
    let common = benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.45), modelIdentifier: "Mac16,12",
        currentPercent: 50, systemLoadWatts: 10
    )
    let exceeded = benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(0.80), modelIdentifier: "Mac16,12",
        currentPercent: 50, systemLoadWatts: 10
    )
    let topFive = benchmarkCatalog.evaluate(
        estimate: benchmarkEstimate(1.10), modelIdentifier: "Mac16,12",
        currentPercent: 50, systemLoadWatts: 10
    )
    expect(below.state == .belowCommon, "P25 以下提示阶段或负载限制，不包装成胜利")
    expect(common.state == .commonRange, "P25–P50 显示同机型常见区间")
    expect(exceeded.state == .exceeded(75) && exceeded.percentile == 75,
           "高于中位数按 5% 档显示超过约 75% 的参考用户")
    expect(topFive.state == .topFive && topFive.percentile == 95,
           "P95 以上只显示同组前 5%，内部上限仍为 95")
    expect([below, common, exceeded, topFive].allSatisfy { ($0.percentile ?? 0) < 100 },
           "Benchmark 永不生成 100% 排名")
} else {
    expect(false, "离线 Benchmark TestKit fixture 应可从显式测试资源目录读取")
}

// MARK: - 充电会话历史

print("── 充电会话历史：暂停合并、缺口恢复与真实容量")

func chargeObservation(_ seconds: TimeInterval,
                       charging: Bool = true,
                       onAC: Bool = true,
                       percent: Int,
                       capacity: Int?) -> ChargingObservation {
    ChargingObservation(
        timestamp: speedNow.addingTimeInterval(seconds),
        isOnAC: onAC,
        isEffectivelyCharging: charging,
        percent: percent,
        rawCapacityMah: capacity
    )
}

var normalTracker = ChargingSessionTracker()
_ = normalTracker.record(chargeObservation(0, percent: 40, capacity: 2_000))
_ = normalTracker.record(chargeObservation(60, percent: 41, capacity: 2_040))
_ = normalTracker.record(chargeObservation(120, percent: 42, capacity: 2_080))
let normalSession = normalTracker.record(
    chargeObservation(130, charging: false, onAC: false, percent: 42, capacity: 2_080)
)
expect(normalSession?.activeDurationSeconds == 120
       && normalSession?.recoveredPercent == 2
       && normalSession?.capacityGainMah == 80
       && normalSession?.endReason == .disconnected,
       "拔电结束会话：实际充电 2 分钟、恢复 2 个百分点、净增 80 mAh")
expect(normalSession.map { abs($0.averageGainPercent(overMinutes: 10) - 10) < 0.001 } == true
       && normalSession.map { abs($0.averageGainPercent(overMinutes: 5) - 5) < 0.001 } == true,
       "完成会话的 5/10 分钟平均速度按实际充电时长线性换算")

var pauseTracker = ChargingSessionTracker()
_ = pauseTracker.record(chargeObservation(0, percent: 50, capacity: 2_500))
_ = pauseTracker.record(chargeObservation(60, percent: 51, capacity: 2_540))
_ = pauseTracker.record(chargeObservation(120, percent: 52, capacity: 2_580))
_ = pauseTracker.record(chargeObservation(130, charging: false, percent: 52, capacity: 2_580))
_ = pauseTracker.record(chargeObservation(310, percent: 53, capacity: 2_620))
_ = pauseTracker.record(chargeObservation(370, percent: 54, capacity: 2_660))
let mergedPause = pauseTracker.record(
    chargeObservation(380, charging: false, onAC: false, percent: 54, capacity: 2_660)
)
expect(mergedPause?.activeDurationSeconds == 180
       && mergedPause?.endPercent == 54,
       "恰好 3 分钟的短暂停顿合并，暂停时间不计入实际充电时长")

var splitTracker = ChargingSessionTracker()
_ = splitTracker.record(chargeObservation(0, percent: 60, capacity: 3_000))
_ = splitTracker.record(chargeObservation(60, percent: 61, capacity: 3_040))
_ = splitTracker.record(chargeObservation(120, percent: 62, capacity: 3_080))
_ = splitTracker.record(chargeObservation(130, charging: false, percent: 62, capacity: 3_080))
let splitFirst = splitTracker.record(chargeObservation(311, percent: 63, capacity: 3_120))
expect(splitFirst?.endPercent == 62 && splitTracker.progress?.startPercent == 63,
       "暂停超过 3 分钟会结束旧会话，并以当前样本开始新会话")

var noiseTracker = ChargingSessionTracker()
_ = noiseTracker.record(chargeObservation(0, percent: 70, capacity: 3_500))
_ = noiseTracker.record(chargeObservation(60, percent: 71, capacity: 3_530))
let shortConfirmed = noiseTracker.record(
    chargeObservation(70, charging: false, onAC: false, percent: 71, capacity: 3_530)
)
expect(shortConfirmed?.evidence == .retrospectivelyConfirmed,
       "不足 2 分钟但有两帧和净容量增长时后验补记")

var noGrowthTracker = ChargingSessionTracker()
_ = noGrowthTracker.record(chargeObservation(0, percent: 80, capacity: 3_800))
_ = noGrowthTracker.record(chargeObservation(60, percent: 80, capacity: 3_800))
_ = noGrowthTracker.record(chargeObservation(120, percent: 80, capacity: 3_800))
expect(noGrowthTracker.record(
    chargeObservation(130, charging: false, onAC: false, percent: 80, capacity: 3_800)
) == nil, "达到 2 分钟但电量没有增长的片段仍不会写入历史")

var restoredTracker = ChargingSessionTracker()
_ = restoredTracker.record(chargeObservation(0, percent: 30, capacity: 1_500))
_ = restoredTracker.record(chargeObservation(60, percent: 31, capacity: 1_540))
_ = restoredTracker.record(chargeObservation(120, percent: 32, capacity: 1_580))
if let encoded = try? JSONEncoder().encode(restoredTracker),
   var decoded = try? JSONDecoder().decode(ChargingSessionTracker.self, from: encoded) {
    _ = decoded.record(chargeObservation(300, percent: 33, capacity: 1_620))
    expect(decoded.progress?.activeDurationSeconds == 300,
           "重启间隔不超过 3 分钟时续接运行中会话")
} else {
    expect(false, "运行中会话应可编码并恢复")
}

var gapTracker = ChargingSessionTracker()
_ = gapTracker.record(chargeObservation(0, percent: 20, capacity: nil))
_ = gapTracker.record(chargeObservation(60, percent: 21, capacity: nil))
_ = gapTracker.record(chargeObservation(120, percent: 22, capacity: nil))
let partialSession = gapTracker.record(chargeObservation(301, percent: 23, capacity: 1_200))
expect(partialSession?.coverage == .partial
       && partialSession?.endReason == .observationGap
       && partialSession?.capacityGainMah == nil,
       "观测中断超过 3 分钟会保存不完整记录，缺失起点容量时不反推 mAh")

let legacyJSON = Data("""
[{"date":"2026-08-10","startTime":"08:00:00","endTime":"08:30:00","startPercent":20,"endPercent":50,"durationMinutes":30,"ratePerHour":60,"note":"moderate"}]
""".utf8)
if let decodedLegacy = try? JSONDecoder().decode([ChargingSession].self, from: legacyJSON).first {
    expect(decodedLegacy.durationMinutes == 30
           && decodedLegacy.recoveredPercent == 30
           && decodedLegacy.capacityGainMah == nil
           && decodedLegacy.endReason == .legacy,
           "旧 history_cache.json 兼容解码，容量字段保持不可用")
} else {
    expect(false, "旧 history_cache.json 应能兼容解码")
}

// MARK: - 两个新菜单栏指标

print("── 菜单栏新增：电池充电功率与电池充电速度")

let chargePresentation = MenuBarPresentation(data: chargingBattery, chargeSpeed: measured)
expect(chargePresentation.statusValue(for: .chargingPower)?.hasSuffix("W") == true,
       "充电功率状态项以 W 结尾 [\(String(describing: chargePresentation.statusValue(for: .chargingPower)))]")
let speedStatus = chargePresentation.statusValue(for: .chargeSpeed)
expect(speedStatus?.contains("/5m") == true && speedStatus?.contains("/10m") == true,
       "充电速度状态项同时给出 5 分钟与 10 分钟 [\(String(describing: speedStatus))]")

// 未充电态：功率按产品决策显示 0W，速度退回裸电量
let idlePresentation = MenuBarPresentation(data: notCharging, chargeSpeed: nil)
expect(idlePresentation.statusValue(for: .chargingPower) == "0W",
       "没充电时充电功率是 0W，宽度稳定不跳变 [\(String(describing: idlePresentation.statusValue(for: .chargingPower)))]")
expect(idlePresentation.statusValue(for: .chargeSpeed) == nil
       && idlePresentation.menuBarText(secondaryMetric: .chargeSpeed)
       == idlePresentation.percentText,
       "没充电时充电速度不占位，菜单栏只剩电量")

// 菜单栏和主看板卡片必须共用同一个充电功率格式化
let sharedSnapshot = DashboardMetricSnapshot(data: chargingBattery, realtimeData: [])
expect(chargePresentation.value(for: .chargingPower) == sharedSnapshot.chargingPowerText,
       "面板行与概览卡的充电功率文本同源，不会漂移")

// MARK: - 20 分钟充电方向回放

print("── 20 分钟充电方向回放：观测、确认、稳定")

struct PowerReplayPort: Decodable {
    let attachCount: Int?
    let detachCount: Int?
    let hardResetCount: Int?
    let capabilityMismatch: Int?
    let electionFailReason: Int?
    let maxPowerMilliwatts: Int?
    let pdState: Int?
    let fetStatus: Int?
}

struct PowerReplaySample: Decodable {
    let elapsedSeconds: Double
    let observedAt: String
    let externalConnected: Bool?
    let rawExternalConnected: Bool?
    let adapterPresent: Bool
    let adapterRatedWatts: Int?
    let isCharging: Bool
    let fullyCharged: Bool
    let gaugeUpdateTime: Int
    let currentMilliamps: Int?
    let batteryVoltageMillivolts: Int?
    let rawCurrentCapacity: Int?
    let rawMaxCapacity: Int?
    let systemPowerInMilliwatts: Int?
    let systemVoltageInMillivolts: Int?
    let systemCurrentInMilliamps: Int?
    let systemPowerInAccumulatorCount: Int64?
    let systemLoadWatts: Double?
    let ports: [PowerReplayPort]
}

let directionFixtureURL = testFixtureRoot.appendingPathComponent("charging-direction-20m.json")
if let fixtureData = try? Data(contentsOf: directionFixtureURL),
   let replay = try? JSONDecoder().decode([PowerReplaySample].self, from: fixtureData) {
    expect(replay.count == 121, "回放 fixture 保留 121 个十秒采样")
    expect(Set(replay.map(\.gaugeUpdateTime)).count == 35, "重复轮询不会被伪装成新 Gauge 帧")
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var resolver = PowerAssessmentResolver()
    var outputs: [Int: PowerAssessment] = [:]
    var replayTopology: Bool?
    var replayTopologyChangedAt: Date?
    for (index, sample) in replay.enumerated() {
        guard let observed = formatter.date(from: sample.observedAt) else { continue }
        if replayTopology == nil {
            replayTopology = sample.externalConnected
        } else if replayTopology != sample.externalConnected {
            replayTopology = sample.externalConnected
            replayTopologyChangedAt = observed
        }
        let transitionEstimateReady = replayTopologyChangedAt.map {
            observed.timeIntervalSince($0) >= BatteryService.connectionEstimateDelay
        } ?? true
        let ports = sample.ports.enumerated().map { portIndex, port in
            BatteryPortControllerDetail(
                index: portIndex, attachCount: port.attachCount,
                detachCount: port.detachCount,
                capabilityMismatch: port.capabilityMismatch,
                electionFailReason: port.electionFailReason,
                hardResetCount: port.hardResetCount,
                maxPowerMilliwatts: port.maxPowerMilliwatts,
                pdState: port.pdState, fetStatus: port.fetStatus
            )
        }
        outputs[index] = resolver.resolve(PowerAssessmentInput(
            externalConnected: sample.externalConnected,
            rawExternalConnected: sample.rawExternalConnected,
            adapterDetailsPresent: sample.adapterPresent,
            adapterRatedWatts: sample.adapterRatedWatts,
            isCharging: sample.isCharging,
            isFullyCharged: sample.fullyCharged,
            gaugeUpdateTime: Date(timeIntervalSince1970: TimeInterval(sample.gaugeUpdateTime)),
            learnedGaugeInterval: 60,
            currentPercent: 87,
            fullChargeCapacity: sample.rawMaxCapacity,
            avgTimeToFullMinutes: 40,
            rawCurrentCapacity: sample.rawCurrentCapacity,
            rawMaxCapacity: sample.rawMaxCapacity,
            batteryCurrentMilliamps: sample.currentMilliamps,
            batteryVoltageVolts: sample.batteryVoltageMillivolts.map { Double($0) / 1000 },
            systemPowerInWatts: sample.systemPowerInMilliwatts.map { Double($0) / 1000 },
            systemVoltageInVolts: sample.systemVoltageInMillivolts.map { Double($0) / 1000 },
            systemCurrentInAmps: sample.systemCurrentInMilliamps.map { Double($0) / 1000 },
            systemPowerInAccumulatorCount: sample.systemPowerInAccumulatorCount,
            systemPowerWatts: sample.systemLoadWatts,
            systemLoadWatts: sample.systemLoadWatts,
            portControllers: ports,
            transitionEstimateReady: transitionEstimateReady,
            polledAt: observed
        ))
    }
    expect(outputs[6]?.connection.phase == .conflict,
           "21:38:16 Raw/顶层/端口冲突时进入连接确认态")
    expect(outputs[7]?.connection.target == .disconnected
           && outputs[7]?.connection.confidence == .confirmed
           && outputs[7]?.chargingPower.acceptedValue == 0,
           "21:38:26 在一个轮询内确认断开并清零充电功率")
    expect(outputs[8]?.batteryFlow.state == .confirming
           && outputs[8]?.batteryFlow.confidence == .observed
           && outputs[8]?.batteryFlow.observedCurrentMilliamps == -1094,
           "21:38:36 保留负电流观测但不提前定案")
    expect(outputs[13]?.measurementProgress.stage != .stable
           && outputs[13]?.chargingPower.acceptedValue == nil,
           "倒计时到期但没有新 Gauge 帧时继续等待，不能自动升档")
    expect(outputs[14]?.batteryFlow.state == .confirming
           && outputs[14]?.batteryFlow.confidence == .corroborated,
           "21:39:36 首个正向新帧升至80%但继续等待")
    expect(outputs[20]?.batteryFlow.state == .charging
           && outputs[20]?.batteryFlow.confidence == .confirmed,
           "21:40:36 第二个同方向新帧确认稳定充电")
    expect(outputs[37]?.connection.target == .disconnected
           && outputs[37]?.batteryFlow.phase == .stale
           && outputs[37]?.chargingPower.acceptedValue == 0,
           "21:43:26 拔电立即生效，残留正电流只作为陈旧观测")
    expect(outputs[49]?.supply.state == .unstable
           && outputs[49]?.adapterInput.acceptedValue == nil,
           "21:45:26 HardReset/ElectionFail 让供电进入不稳定态")
    expect((49...58).allSatisfy { outputs[$0]?.adapterInput.phase != .stable },
           "15W 反复复位区间不产生稳定适配器输入")
    expect(outputs[50]?.batteryFlow.state == .confirming
           && outputs[50]?.chargingPower.acceptedValue == nil,
           "PD异常建立新epoch，旧方向帧不能参与接电放电确认")
    expect(outputs[58]?.adapterInput.acceptedValue == nil,
           "21:46:56 额定65W不能回填成实时输入")
    expect(outputs[60]?.connection.target == .disconnected
           && outputs[60]?.adapterInput.acceptedValue == 0
           && outputs[60]?.adapterInput.valueQuality == .stable,
           "21:47:16 断开后残留输入电压电流不能推翻稳定 0W")

    // Sanitized replay of samples 214...227 from the one-hour capture
    // Run-2026-08-13-014229. At 02:19:22 the port counter records a complete
    // detach/attach inside one poll while the public connection bit has already
    // returned to true. The following five polls are the exact same input frame.
    do {
        let base = Date(timeIntervalSince1970: 1_786_558_692)
        func ports(attach: Int, detach: Int) -> [BatteryPortControllerDetail] {
            [BatteryPortControllerDetail(
                index: 1, attachCount: attach, detachCount: detach,
                capabilityMismatch: 0, electionFailReason: 0,
                hardResetCount: 102, maxPowerMilliwatts: 65_000,
                pdState: 5, fetStatus: 12
            )]
        }
        func input(
            offset: TimeInterval, gauge: TimeInterval, current: Int,
            voltage: Int, isCharging: Bool, direct: Double,
            inputVoltage: Double, inputCurrent: Double, frameID: Int64,
            load: Double, attach: Int, detach: Int,
            capacity: Int = 3_800, maxCapacity: Int = 4_100
        ) -> PowerAssessmentInput {
            PowerAssessmentInput(
                externalConnected: true, rawExternalConnected: true,
                adapterDetailsPresent: true, adapterRatedWatts: 65,
                isCharging: isCharging, isFullyCharged: false,
                gaugeUpdateTime: Date(timeIntervalSince1970: gauge),
                learnedGaugeInterval: 60,
                currentPercent: 90,
                fullChargeCapacity: maxCapacity,
                avgTimeToFullMinutes: 30,
                rawCurrentCapacity: capacity, rawMaxCapacity: maxCapacity,
                batteryCurrentMilliamps: current,
                batteryVoltageVolts: Double(voltage) / 1000,
                systemPowerInWatts: direct,
                systemVoltageInVolts: inputVoltage,
                systemCurrentInAmps: inputCurrent,
                systemPowerInAccumulatorCount: frameID,
                systemPowerWatts: load,
                systemLoadWatts: load,
                portControllers: ports(attach: attach, detach: detach),
                transitionEstimateReady: true,
                polledAt: base.addingTimeInterval(offset)
            )
        }

        var boundaryResolver = PowerAssessmentResolver()
        var beforeChurn: PowerAssessment?
        for offset in stride(from: 0.0, through: 30.0, by: 10.0) {
            beforeChurn = boundaryResolver.resolve(input(
                offset: offset, gauge: 1_786_558_667,
                current: 2267, voltage: 12_647, isCharging: true,
                direct: 55.444, inputVoltage: 19.168, inputCurrent: 2.892,
                frameID: 41_656, load: 24.401453018188477,
                attach: 97, detach: 96
            ))
        }
        for offset in stride(from: 40.0, through: 60.0, by: 10.0) {
            beforeChurn = boundaryResolver.resolve(input(
                offset: offset, gauge: 1_786_558_727,
                current: 2487, voltage: 12_703, isCharging: true,
                direct: 52.713, inputVoltage: 19.223, inputCurrent: 2.742,
                frameID: 41_715, load: 21.50475311279297,
                attach: 97, detach: 96
            ))
        }
        expect(beforeChurn?.connection.target == .connected
               && beforeChurn?.measurementProgress.stage == .stabilizing
               && beforeChurn?.measurementProgress.validDirectionFrames == 1
               && beforeChurn?.supply.state == .stable,
               "插入前旧Gauge不进新epoch；本epoch只有一个正向新帧时保持1/2")

        let oldEpoch = beforeChurn?.epochID
        let churn = boundaryResolver.resolve(input(
            offset: 70, gauge: 1_786_558_760,
            current: -946, voltage: 12_283, isCharging: false,
            direct: 0, inputVoltage: 19.173, inputCurrent: 2.873,
            frameID: 41_747, load: 22.208019256591797,
            attach: 98, detach: 97
        ))
        expect(churn.epochID != oldEpoch
               && churn.connection.target == .unknown
               && churn.connection.phase == .conflict
               && churn.connection.confidence == .conflict,
               "02:19:22 同轮拔插建立新 epoch，并把最终拓扑降为确认中30%")
        expect(churn.adapterInput.acceptedValue == nil
               && churn.chargingPower.acceptedValue == nil,
               "快速拔插边界立即废止旧输入功率和充电功率")

        var repeated: [PowerAssessment] = []
        for offset in stride(from: 80.0, through: 120.0, by: 10.0) {
            repeated.append(boundaryResolver.resolve(input(
                offset: offset, gauge: 1_786_558_760,
                current: -946, voltage: 12_283, isCharging: false,
                direct: 0, inputVoltage: 19.173, inputCurrent: 2.873,
                frameID: 41_747, load: 22.208019256591797,
                attach: 98, detach: 97
            )))
        }
        expect(repeated.allSatisfy {
            $0.epochID == churn.epochID
                && $0.adapterInput.acceptedValue == nil
                && $0.measurementProgress.stage != .stable
        }, "同一输入帧重复五次不能累计成稳定输入或完成容量窗口")

        let recovered = boundaryResolver.resolve(input(
            offset: 130, gauge: 1_786_558_818,
            current: 2629, voltage: 12_777, isCharging: true,
            direct: 53.848, inputVoltage: 19.194, inputCurrent: 2.805,
            frameID: 41_805, load: 20.127727508544922,
            attach: 98, detach: 97
        ))
        expect(recovered.epochID == churn.epochID
               && recovered.connection.target == .connected
               && recovered.supply.state == .stable
               && recovered.adapterInput.acceptedValue == 53.848
               && recovered.batteryFlow.confidence == .corroborated,
               "02:20:22 新输入和新Gauge帧同步后恢复输入95%，流向先回到80%")
    }

    if let stableAssessment = outputs[20] {
        var sharedData = BatteryData()
        sharedData.percent = 84
        sharedData.isOnAC = true
        sharedData.isCharging = true
        sharedData.currentPowerWatts = 10
        sharedData.chargerWattage = 65
        sharedData.powerAssessment = stableAssessment
        let sharedSnapshot = DashboardMetricSnapshot(data: sharedData, realtimeData: [])
        let sharedMenu = MenuBarPresentation(data: sharedData)
        let sharedFlow = PowerFlow.resolve(sharedSnapshot)
        let sharedChargingPower = stableAssessment.chargingPower.acceptedValue
            ?? stableAssessment.chargingPower.observedValue
        expect(sharedSnapshot.batteryChargingPowerWatts == sharedChargingPower
               && sharedMenu.chargingPowerText == sharedSnapshot.chargingPowerText
               && sharedFlow.adapterToBattery == sharedChargingPower
               && stableAssessment.chargeSpeed.acceptedValue != nil
               && sharedSnapshot.timeToFullMinutes == 40,
               "总览、菜单栏、能量流和速度消费同一份 canonical PowerAssessment")
    }

    let replayCapacityPoints = replay.compactMap { sample -> RealtimeDataPoint? in
        guard let timestamp = formatter.date(from: sample.observedAt),
              let current = sample.rawCurrentCapacity else { return nil }
        return RealtimeDataPoint(
            timestamp: timestamp,
            voltage: Double(sample.batteryVoltageMillivolts ?? 0) / 1000,
            amperage: Double(sample.currentMilliamps ?? 0),
            power: sample.systemLoadWatts ?? 0,
            temperature: 30,
            percent: 87,
            isOnAC: sample.externalConnected ?? false,
            rawCurrentCapacity: current,
            rawMaxCapacity: sample.rawMaxCapacity
        )
    }
    let replayDischarge = BatteryDischargeRate.history(
        samples: replayCapacityPoints,
        fullChargeCapacity: 4_112
    )
    let scaleJumpAt = formatter.date(from: replay[84].observedAt)!
    expect(!replayDischarge.contains(where: { $0.timestamp == scaleJumpAt }),
           "21:51:16 Current/FCC 同步重估会重置窗口，不产生放电速度尖峰")
} else {
    expect(false, "20分钟匿名化回放 fixture 应可从显式测试资源目录读取")
}

// MARK: - 两小时回放的分阶段验收片段

print("── 两小时匿名化片段：事件帧、近2分钟窗口与来源裁决")

do {
    let base = Date(timeIntervalSince1970: 1_786_593_806)
    func stagedInput(
        poll: TimeInterval,
        gauge: TimeInterval,
        current: Int?,
        voltage: Double = 13.0,
        capacity: Int,
        maxCapacity: Int,
        external: Bool? = true,
        rawExternal: Bool? = true,
        directInput: Double = 26,
        viInput: Double = 26,
        systemPower: Double = 10,
        systemLoad: Double = 10,
        transitionEstimateReady: Bool = true,
        isTransitionProbe: Bool = false
    ) -> PowerAssessmentInput {
        PowerAssessmentInput(
            externalConnected: external, rawExternalConnected: rawExternal,
            adapterDetailsPresent: external == true, adapterRatedWatts: external == true ? 65 : nil,
            isCharging: (current ?? 0) > 0, isFullyCharged: false,
            gaugeUpdateTime: base.addingTimeInterval(gauge), learnedGaugeInterval: 60,
            currentPercent: 50,
            fullChargeCapacity: maxCapacity,
            avgTimeToFullMinutes: 40,
            rawCurrentCapacity: capacity, rawMaxCapacity: maxCapacity,
            batteryCurrentMilliamps: current, batteryVoltageVolts: voltage,
            systemPowerInWatts: directInput,
            systemVoltageInVolts: viInput > 0 ? 20 : 0,
            systemCurrentInAmps: viInput > 0 ? viInput / 20 : 0,
            systemPowerInAccumulatorCount: Int64(gauge.rounded()),
            systemPowerWatts: systemPower, systemLoadWatts: systemLoad,
            portControllers: [],
            transitionEstimateReady: transitionEstimateReady,
            isTransitionProbe: isTransitionProbe,
            polledAt: base.addingTimeInterval(poll)
        )
    }

    expect(BatteryService.powerSourceProbeFieldNames == ["ExternalConnected", "UpdateTime"]
           && BatteryService.powerSourceProbeInterval == 1
           && BatteryService.connectionEstimateDelay == 3
           && BatteryService.probeInterruptionThreshold == 25
           && BatteryService.liveRefreshInterval == 10,
           "一秒探针只声明连接与 Gauge 时间；十秒节拍只用于缓存历史")
    let probeClock = Date(timeIntervalSince1970: 10_000)
    expect(!BatteryService.probeRequiresRecoveryRefresh(
                previousReadAt: probeClock,
                currentReadAt: probeClock.addingTimeInterval(25),
                recoveredFromFailure: false
           )
           && BatteryService.probeRequiresRecoveryRefresh(
                previousReadAt: probeClock,
                currentReadAt: probeClock.addingTimeInterval(26),
                recoveredFromFailure: false
           )
           && BatteryService.probeRequiresRecoveryRefresh(
                previousReadAt: probeClock,
                currentReadAt: probeClock.addingTimeInterval(1),
                recoveredFromFailure: true
           ),
           "唤醒长缺口和探针读取恢复会立即触发完整刷新")

    var transitionResolver = PowerAssessmentResolver()
    _ = transitionResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 500, capacity: 3_800, maxCapacity: 4_100,
        systemPower: 14, systemLoad: 14
    ))
    let immediateDisconnect = transitionResolver.resolve(stagedInput(
        poll: 1, gauge: 0, current: 500, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 14, systemLoad: 14,
        transitionEstimateReady: false, isTransitionProbe: true
    ))
    expect(immediateDisconnect.connection.target == .disconnected
           && immediateDisconnect.adapterInput.observedValue == nil
           && immediateDisconnect.batteryPower.observedValue == nil
           && immediateDisconnect.chargingPower.observedValue == nil,
           "连接状态立即变更，但稳定三秒前不泄露旧功率")

    let settledDisconnect = transitionResolver.resolve(stagedInput(
        poll: 4, gauge: 0, current: 500, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 14, systemLoad: 14,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    expect(settledDisconnect.adapterInput.acceptedValue == 0
           && settledDisconnect.adapterInput.valueQuality == .stable
           && settledDisconnect.chargingPower.acceptedValue == 0
           && settledDisconnect.chargingPower.valueQuality == .stable
           && settledDisconnect.batteryPower.observedValue == -14
           && settledDisconnect.batteryPower.acceptedValue == nil
           && settledDisconnect.batteryPower.valueQuality == .estimated
           && settledDisconnect.batteryPower.origin == .previousSystemLoad,
           "断开稳定三秒后发布两个稳定 0W，并以前一整机功率估算电池供电")

    let expiredDisconnect = transitionResolver.resolve(stagedInput(
        poll: 81, gauge: 0, current: 500, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 14, systemLoad: 14,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    expect(expiredDisconnect.batteryPower.observedValue == nil
           && expiredDisconnect.systemLoad.observedValue == nil,
           "上一整机功率超过 Gauge 周期加 20 秒后立即失效")

    var dischargeWindowResolver = PowerAssessmentResolver()
    _ = dischargeWindowResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 500, capacity: 3_800, maxCapacity: 4_100,
        systemPower: 14, systemLoad: 14
    ))
    _ = dischargeWindowResolver.resolve(stagedInput(
        poll: 1, gauge: 0, current: -1_000, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 14, systemLoad: 14,
        transitionEstimateReady: false, isTransitionProbe: true
    ))
    let firstDischargeFrame = dischargeWindowResolver.resolve(stagedInput(
        poll: 4, gauge: 4, current: -1_000, capacity: 3_799, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 14, systemLoad: 14,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    let stableDischarge = dischargeWindowResolver.resolve(stagedInput(
        poll: 5, gauge: 5, current: -1_000, capacity: 3_798, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 14, systemLoad: 14
    ))
    expect(firstDischargeFrame.measurementProgress.validDirectionFrames == 1
           && firstDischargeFrame.measurementProgress.stage != .stable
           && stableDischarge.measurementProgress.validDirectionFrames == 2
           && stableDischarge.measurementProgress.stage == .stable
           && stableDischarge.batteryPower.acceptedValue.map { $0 < -0.5 } == true
           && stableDischarge.batteryPower.valueQuality == .stable,
           "拔出稳定三秒后，第一个新Gauge帧进入计算，第二个同向新帧立即升级稳定值")

    var plugOrderingResolver = PowerAssessmentResolver()
    _ = plugOrderingResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: -1_000, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 12, systemLoad: 12
    ))
    _ = plugOrderingResolver.resolve(stagedInput(
        poll: 10, gauge: 9, current: 1_000, capacity: 3_800, maxCapacity: 4_100,
        external: true, rawExternal: true, directInput: 26, viInput: 26,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: false, isTransitionProbe: true
    ))
    let gaugeBeforePlug = plugOrderingResolver.resolve(stagedInput(
        poll: 13, gauge: 9, current: 1_000, capacity: 3_800, maxCapacity: 4_100,
        external: true, rawExternal: true, directInput: 26, viInput: 26,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    let gaugeAtPlug = plugOrderingResolver.resolve(stagedInput(
        poll: 14, gauge: 10, current: 1_000, capacity: 3_800, maxCapacity: 4_100,
        external: true, rawExternal: true, directInput: 26, viInput: 26,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    let gaugeAfterPlug = plugOrderingResolver.resolve(stagedInput(
        poll: 15, gauge: 11, current: 1_000, capacity: 3_801, maxCapacity: 4_100,
        external: true, rawExternal: true, directInput: 26, viInput: 26,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    expect(gaugeBeforePlug.measurementProgress.validDirectionFrames == 0
           && gaugeAtPlug.measurementProgress.validDirectionFrames == 0
           && gaugeAfterPlug.measurementProgress.validDirectionFrames == 1,
           "插入时严格比较时序：Gauge早于或等于拔插边界均为旧帧，晚于边界才计1/2")

    var unplugOrderingResolver = PowerAssessmentResolver()
    _ = unplugOrderingResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 1_000, capacity: 3_800, maxCapacity: 4_100
    ))
    _ = unplugOrderingResolver.resolve(stagedInput(
        poll: 10, gauge: 9, current: -1_000, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: false, isTransitionProbe: true
    ))
    let gaugeBeforeUnplug = unplugOrderingResolver.resolve(stagedInput(
        poll: 13, gauge: 9, current: -1_000, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    let gaugeAfterUnplug = unplugOrderingResolver.resolve(stagedInput(
        poll: 14, gauge: 11, current: -1_000, capacity: 3_799, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    expect(gaugeBeforeUnplug.measurementProgress.validDirectionFrames == 0
           && gaugeAfterUnplug.measurementProgress.validDirectionFrames == 1,
           "拔出同样按时序判帧：拔出前发布的Gauge是旧帧，拔出后发布的Gauge才计1/2")

    func pluggedTransition(current: Int) -> PowerAssessment {
        var resolver = PowerAssessmentResolver()
        _ = resolver.resolve(stagedInput(
            poll: 0, gauge: 0, current: -1_000, capacity: 3_800, maxCapacity: 4_100,
            external: false, rawExternal: false, directInput: 0, viInput: 0,
            systemPower: 12, systemLoad: 12
        ))
        return resolver.resolve(stagedInput(
            poll: 4, gauge: 0, current: current, capacity: 3_800, maxCapacity: 4_100,
            external: true, rawExternal: true, directInput: 26, viInput: 26,
            systemPower: 12, systemLoad: 12,
            transitionEstimateReady: true, isTransitionProbe: true
        ))
    }
    let positivePlug = pluggedTransition(current: 1_000)
    expect(positivePlug.chargingPower.observedValue == 13
           && positivePlug.chargingPower.valueQuality == .estimated
           && positivePlug.batteryPower.observedValue == 13
           && positivePlug.batteryPower.origin == .batteryVoltageTimesCurrent,
           "插入稳定三秒后正向 V×I 发布充电功率估算值")
    let negativePlug = pluggedTransition(current: -1_000)
    expect(negativePlug.chargingPower.observedValue == nil
           && negativePlug.batteryPower.observedValue == -13
           && negativePlug.batteryPower.valueQuality == .estimated,
           "插入稳定三秒后负向 V×I 只显示电池辅助供电估算值")
    let deadBandPlug = pluggedTransition(current: 0)
    expect(deadBandPlug.chargingPower.observedValue == nil
           && deadBandPlug.batteryPower.observedValue == nil,
           "插入后位于正负 0.5W 死区时保持状态，不显示具体电池功率")

    var bounceResolver = PowerAssessmentResolver()
    _ = bounceResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 500, capacity: 3_800, maxCapacity: 4_100,
        systemPower: 12, systemLoad: 12
    ))
    let firstTransition = bounceResolver.resolve(stagedInput(
        poll: 4, gauge: 0, current: -500, capacity: 3_800, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    let bouncedBack = bounceResolver.resolve(stagedInput(
        poll: 8, gauge: 0, current: 0, capacity: 3_800, maxCapacity: 4_100,
        external: true, rawExternal: true, directInput: 0, viInput: 0,
        systemPower: 12, systemLoad: 12,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    expect(firstTransition.batteryPower.origin == .previousSystemLoad
           && bouncedBack.systemLoad.observedValue == nil
           && bouncedBack.batteryPower.observedValue == nil,
           "稳定证据出现前再次拔插会立即废止上一 epoch 的整机功率估算")

    var eventResolver = PowerAssessmentResolver()
    _ = eventResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 1_000, capacity: 3_800, maxCapacity: 4_100,
        transitionEstimateReady: false, isTransitionProbe: true
    ))
    let oneSecondEvent = eventResolver.resolve(stagedInput(
        poll: 4, gauge: 1, current: 1_050, capacity: 3_800, maxCapacity: 4_100,
        transitionEstimateReady: true, isTransitionProbe: true
    ))
    expect(oneSecondEvent.measurementProgress.validDirectionFrames == 1
           && oneSecondEvent.measurementProgress.stage == .stabilizing
           && oneSecondEvent.chargingPower.acceptedValue == nil,
           "三秒拓扑门后第一个新Gauge帧进入计算，但不能形成2/2确认")
    var noNewGauge = oneSecondEvent
    for poll in stride(from: 11.0, through: 121.0, by: 10.0) {
        noNewGauge = eventResolver.resolve(stagedInput(
            poll: poll, gauge: 1, current: 1_050, capacity: 3_800, maxCapacity: 4_100
        ))
    }
    expect(noNewGauge.measurementProgress.stage != .stable
           && noNewGauge.measurementProgress.validDirectionFrames == 1
           && noNewGauge.measurementProgress.displayProgress(at: base.addingTimeInterval(121)) == 0.5
           && noNewGauge.chargingPower.acceptedValue == nil,
           "没有第二个新Gauge帧时，无论经过多久都保持1/2，不能靠时钟自动完成")

    var stageResolver = PowerAssessmentResolver()
    let connected = stageResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: -613, voltage: 12.810,
        capacity: 3_821, maxCapacity: 4_094, directInput: 0, viInput: 0
    ))
    var realtimeCurrentResolver = PowerAssessmentResolver()
    let realtimeCurrentBaseline = realtimeCurrentResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: nil, voltage: 13.182,
        capacity: 3_847, maxCapacity: 4_098, directInput: 0, viInput: 0
    ))
    let realtimeCurrentStart = realtimeCurrentResolver.resolve(stagedInput(
        poll: 10, gauge: 0, current: 1_332, voltage: 13.182,
        capacity: 3_847, maxCapacity: 4_098, directInput: 0, viInput: 0
    ))
    expect(realtimeCurrentStart.measurementProgress.stage == .currentChanging
           && realtimeCurrentStart.measurementProgress.validDirectionFrames
                == realtimeCurrentBaseline.measurementProgress.validDirectionFrames
           && realtimeCurrentStart.chargeSpeed.acceptedValue == nil,
           "GaugeUpdateTime未变化时即使电流转正也不增加证据或升级稳定值"
            + " [stage=\(realtimeCurrentStart.measurementProgress.stage.rawValue)"
            + ", frames=\(realtimeCurrentStart.measurementProgress.validDirectionFrames)"
            + ", source=\(String(describing: realtimeCurrentStart.chargeSpeed.acceptedValue?.source))]")
    for poll in stride(from: 10.0, through: 50.0, by: 10.0) {
        _ = stageResolver.resolve(stagedInput(
            poll: poll, gauge: 0, current: -613, voltage: 12.810,
            capacity: 3_821, maxCapacity: 4_094, directInput: 0, viInput: 0
        ))
    }
    let firstPositive = stageResolver.resolve(stagedInput(
        poll: 60, gauge: 60, current: 1_332, voltage: 13.182,
        capacity: 3_847, maxCapacity: 4_098, directInput: 28.055, viInput: 28.045
    ))
    for poll in [70.0, 80.0] {
        _ = stageResolver.resolve(stagedInput(
            poll: poll, gauge: 60, current: 1_332, voltage: 13.182,
            capacity: 3_847, maxCapacity: 4_098, directInput: 28.055, viInput: 28.045
        ))
    }
    let directionConfirmed = stageResolver.resolve(stagedInput(
        poll: 90, gauge: 90, current: 1_250, voltage: 13.185,
        capacity: 3_858, maxCapacity: 4_098, directInput: 27, viInput: 27
    ))
    for poll in [100.0, 110.0] {
        _ = stageResolver.resolve(stagedInput(
            poll: poll, gauge: 90, current: 1_250, voltage: 13.185,
            capacity: 3_858, maxCapacity: 4_098, directInput: 27, viInput: 27
        ))
    }
    let stable = stageResolver.resolve(stagedInput(
        poll: 120, gauge: 120, current: 1_193, voltage: 13.180,
        capacity: 3_868, maxCapacity: 4_098, directInput: 25.513, viInput: 25.5
    ))
    expect(connected.measurementProgress.stage == .currentChanging
           && connected.chargeSpeed.acceptedValue == nil
           && connected.chargingPower.observedValue == nil,
           "缺少Gauge端点时实时负电流先判为非充电，不启动历史/适配器动画")
    expect(firstPositive.measurementProgress.stage == .stabilizing
           && firstPositive.batteryFlow.observedPowerWatts != nil
           && firstPositive.chargingPower.observedValue != nil
           && firstPositive.chargingPower.acceptedValue == nil
           && firstPositive.chargeSpeed.acceptedValue?.source == .estimated
           && firstPositive.chargeSpeed.acceptedValue?.estimationBasis == .batteryCurrent,
           "第一份新鲜正向帧立即给出V×I观测功率和电流推断速度，但仍保持1/2确认")
    var firstPositiveData = BatteryData()
    firstPositiveData.isOnAC = true
    firstPositiveData.isCharging = true
    firstPositiveData.powerAssessment = firstPositive
    let firstPositiveSnapshot = DashboardMetricSnapshot(
        data: firstPositiveData,
        realtimeData: []
    )
    expect(firstPositiveSnapshot.hasObservedChargingFlow
           && firstPositiveSnapshot.batteryChargingCurrentMilliamps == 1_332,
           "充电功率已有正向观测值时，同源充电电流立即显示数字而不是横线")
    expect(firstPositiveSnapshot.batteryDischargingCurrentMilliamps == 0
           && firstPositiveSnapshot.batteryDischargingPowerWatts == 0
           && firstPositiveSnapshot.batteryDischargingPowerQuality == nil,
           "正向充电观测期间放电电流和功率归零，且零值不误标为估算")
    expect(dashboardText("p.charging_no_discharge_data") == "充电中，无放电相关数据",
           "放电三卡在充电期间使用明确的无放电数据备注")
    expect(directionConfirmed.measurementProgress.stage == .stable
           && directionConfirmed.measurementProgress.validDirectionFrames == 2
           && abs((directionConfirmed.chargingPower.acceptedValue ?? 0) - 16.48125) < 0.001,
           "两个同向新Gauge帧立即稳定，并接受最新电压乘电流功率")
    expect(stable.measurementProgress.stage == .stable
           && stable.measurementProgress.verifiedCapacitySpan >= 120
           && abs((stable.chargingPower.acceptedValue ?? 0) - 15.72374) < 0.001
           && stable.chargeSpeed.acceptedValue?.source == .measured
           && (stable.chargeSpeed.acceptedValue?.measuredWindowSeconds ?? 0) >= 120,
           "两帧稳定功率持续使用最新V×I；近2分钟容量窗口只校正充电速度为实测")

    // 16:18 拔线实测：方向已判为放电但只有 1/2 帧，phase 停在 estimated 约两分钟。
    // 期间电量计先沉默一分钟（Amperage 仍是 0），再发布 -570mA。
    var unplugResolver = PowerAssessmentResolver()
    _ = unplugResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: -600, capacity: 3_900, maxCapacity: 4_100
    ))
    var gaugeSilent = unplugResolver.resolve(stagedInput(
        poll: 10, gauge: 10, current: 0, voltage: 12.97,
        capacity: 3_900, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0
    ))
    for poll in stride(from: 20.0, through: 60.0, by: 10.0) {
        gaugeSilent = unplugResolver.resolve(stagedInput(
            poll: poll, gauge: 10, current: 0, voltage: 12.97,
            capacity: 3_900, maxCapacity: 4_100,
            external: false, rawExternal: false, directInput: 0, viInput: 0
        ))
    }
    let freshNegative = unplugResolver.resolve(stagedInput(
        poll: 70, gauge: 70, current: -570, voltage: 12.97,
        capacity: 3_890, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0
    ))
    var gaugeSilentData = BatteryData()
    gaugeSilentData.isOnAC = false
    gaugeSilentData.powerAssessment = gaugeSilent
    let gaugeSilentSnapshot = DashboardMetricSnapshot(data: gaugeSilentData, realtimeData: [])
    // 主机负载 10W ÷ 12.97V = 771mA。断电后电池是唯一来源，所以这个反推可以在
    // 电量计沉默期顶上，但必须标成拟合值，不能冒充电量计读数。
    expect(gaugeSilent.batteryFlow.state == .discharging
           && gaugeSilent.batteryFlow.phase != .stable
           && gaugeSilent.batteryFlow.fittedCurrentMilliamps == 771
           && gaugeSilentSnapshot.batteryDischargingCurrentMilliamps == 771
           && abs((gaugeSilentSnapshot.batteryDischargingPowerWatts ?? -1) - 10) < 0.001
           && gaugeSilentSnapshot.batteryDischargingPowerQuality == .fitted
           && gaugeSilentSnapshot.isBatteryDischargeFitted,
           "电量计沉默期用主机负载÷电池电压反推，标拟合值而不是留横线"
            + " [phase=\(gaugeSilent.batteryFlow.phase.rawValue)"
            + ", mA=\(String(describing: gaugeSilentSnapshot.batteryDischargingCurrentMilliamps))"
            + ", Q=\(String(describing: gaugeSilentSnapshot.batteryDischargingPowerQuality))]")
    expect(DashboardMetricSnapshot.qualifiedCurrentText(milliamps: 771, isFitted: true)
            == "约 771 mA · 拟合值"
           && DashboardMetricSnapshot.qualifiedCurrentText(milliamps: 617, isFitted: false)
            == "617 mA",
           "电流卡只在拟合态带后缀，实测与稳定态保持裸数字")

    // 连主机负载都拿不到时不许凭空造数：仍旧是横线。
    var blindResolver = PowerAssessmentResolver()
    _ = blindResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: -600, capacity: 3_900, maxCapacity: 4_100
    ))
    let blind = blindResolver.resolve(stagedInput(
        poll: 10, gauge: 10, current: 0, voltage: 12.97,
        capacity: 3_900, maxCapacity: 4_100,
        external: false, rawExternal: false, directInput: 0, viInput: 0,
        systemPower: 0, systemLoad: 0
    ))
    var blindData = BatteryData()
    blindData.isOnAC = false
    blindData.powerAssessment = blind
    let blindSnapshot = DashboardMetricSnapshot(data: blindData, realtimeData: [])
    expect(blind.batteryFlow.fittedCurrentMilliamps == nil
           && blindSnapshot.batteryDischargingCurrentMilliamps == nil
           && blindSnapshot.batteryDischargingPowerWatts == nil,
           "没有主机负载可用时不拟合，放电两卡保持横线")
    var freshNegativeData = BatteryData()
    freshNegativeData.isOnAC = false
    freshNegativeData.powerAssessment = freshNegative
    let freshNegativeSnapshot = DashboardMetricSnapshot(
        data: freshNegativeData, realtimeData: []
    )
    expect(freshNegative.batteryFlow.phase != .stable
           && freshNegativeSnapshot.batteryDischargingCurrentMilliamps == 570
           && abs((freshNegativeSnapshot.batteryDischargingPowerWatts ?? -1) - 7.3929) < 0.001
           && freshNegativeSnapshot.batteryDischargingPowerQuality == .estimated,
           "第一份合格负向观测立即给出放电电流和同源V×I功率并标估算，不等第二帧"
            + " [phase=\(freshNegative.batteryFlow.phase.rawValue)"
            + ", mA=\(String(describing: freshNegativeSnapshot.batteryDischargingCurrentMilliamps))"
            + ", W=\(String(describing: freshNegativeSnapshot.batteryDischargingPowerWatts))]")
    // 三档递进的关键一环：本 epoch 一旦有真实帧，拟合值必须让位，
    // 否则推算数字会盖住电量计的实测。
    expect(freshNegative.batteryFlow.fittedCurrentMilliamps == nil
           && !freshNegativeSnapshot.isBatteryDischargeFitted,
           "电量计在本 epoch 发布后停止拟合，观测值优先于反推值")

    expect(PowerValueQuality.fitted < PowerValueQuality.estimated
           && PowerValueQuality.estimated < PowerValueQuality.stable,
           "质量强弱只有一处定义：拟合 < 估算 < 稳定")
    let fittedBucketBase = Date(timeIntervalSince1970: 1_800)
    func qualitySample(_ quality: PowerValueQuality?, at offset: TimeInterval) -> RealtimeDataPoint {
        RealtimeDataPoint(
            timestamp: fittedBucketBase.addingTimeInterval(offset),
            voltage: 12.9, amperage: -700, power: 9, temperature: 30, percent: 80,
            inputPower: 0, adapterVoltage: nil, adapterCurrent: nil, isOnAC: false,
            rawCurrentCapacity: nil, adapterRatedPower: nil, adapterDescription: nil,
            adapterOutputPower: nil, batteryPower: -9, chargingPower: nil,
            cycleCount: nil, healthPercent: nil, batteryPowerQuality: quality
        )
    }
    let twoFitted = TelemetryHistoryArchive.appending(
        qualitySample(.fitted, at: 10),
        to: TelemetryHistoryArchive.appending(qualitySample(.fitted, at: 0), to: [])
    )
    let fittedPlusStable = TelemetryHistoryArchive.appending(
        qualitySample(.stable, at: 10),
        to: TelemetryHistoryArchive.appending(qualitySample(.fitted, at: 0), to: [])
    )
    let stableOnly = TelemetryHistoryArchive.appending(
        qualitySample(.stable, at: 10),
        to: TelemetryHistoryArchive.appending(qualitySample(.stable, at: 0), to: [])
    )
    expect(twoFitted.last?.batteryPowerQuality == .fitted
           && fittedPlusStable.last?.batteryPowerQuality == .fitted
           && stableOnly.last?.batteryPowerQuality == .stable,
           "归档合并取较弱一档且同档幂等：拟合+拟合仍是拟合，不被提升成估算"
            + " [两拟合=\(String(describing: twoFitted.last?.batteryPowerQuality))]")

    // 未知枚举值以前会让整份历史文件被 try? 吞成空数组，而不是只丢一个字段。
    let futureQualityJSON = """
    [{"timestamp": 1000, "voltage": 12.9, "amperage": -700, "power": 9,
      "temperature": 30, "percent": 80, "isOnAC": false,
      "batteryPowerQuality": "quantum", "batteryPowerOrigin": "fromTheFuture",
      "batteryFlowPhase": "teleported", "measurementStage": "unheardOf"}]
    """
    let survivedUnknownEnums = (try? JSONDecoder().decode(
        [RealtimeDataPoint].self, from: Data(futureQualityJSON.utf8)
    )) ?? []
    expect(survivedUnknownEnums.count == 1
           && survivedUnknownEnums.first?.batteryPowerQuality == nil
           && survivedUnknownEnums.first?.amperage == -700,
           "未来版本写入的未知枚举值只降级为 nil，不会让整份历史解码失败"
            + " [解出=\(survivedUnknownEnums.count) 条]")

    var zeroResolver = PowerAssessmentResolver()
    var zeroInput = zeroResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 800, capacity: 3_800, maxCapacity: 4_100,
        directInput: 0, viInput: 0
    ))
    for offset in stride(from: 10.0, through: 40.0, by: 10.0) {
        zeroInput = zeroResolver.resolve(stagedInput(
            poll: offset, gauge: 0, current: 800, capacity: 3_800, maxCapacity: 4_100,
            directInput: 0, viInput: 0
        ))
    }
    expect(zeroInput.supply.phase != .stable && zeroInput.adapterInput.acceptedValue == nil,
           "SystemPowerIn=0与V×I=0只表示输入遥测未更新，不能成为双源一致")

    var conflictResolver = PowerAssessmentResolver()
    let rawLeads = conflictResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: -500, capacity: 3_800, maxCapacity: 4_100,
        external: true, rawExternal: false
    ))
    expect(rawLeads.connection.phase == .conflict
           && rawLeads.measurementProgress.stage == .conflict,
           "12:20:36 Raw连接位提前一拍时进入冲突，不沿用旧epoch")

    var recalibrationResolver = PowerAssessmentResolver()
    _ = recalibrationResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 1_000, capacity: 4_000, maxCapacity: 4_100
    ))
    _ = recalibrationResolver.resolve(stagedInput(
        poll: 60, gauge: 60, current: 1_000, capacity: 4_020, maxCapacity: 4_100
    ))
    let recalibrated = recalibrationResolver.resolve(stagedInput(
        poll: 120, gauge: 120, current: 1_000, capacity: 4_079, maxCapacity: 4_161
    ))
    expect(recalibrated.measurementProgress.capacityBaselineGaugeAt == base.addingTimeInterval(120)
           && recalibrated.chargingPower.acceptedValue == nil,
           "+59/+61mAh容量重估重置窗口，不产生功率尖峰")

    var minorFCCResolver = PowerAssessmentResolver()
    _ = minorFCCResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 1_000, voltage: 12,
        capacity: 4_000, maxCapacity: 4_100
    ))
    for poll in stride(from: 10.0, through: 50.0, by: 10.0) {
        _ = minorFCCResolver.resolve(stagedInput(
            poll: poll, gauge: 0, current: 1_000, voltage: 12,
            capacity: 4_000, maxCapacity: 4_100
        ))
    }
    _ = minorFCCResolver.resolve(stagedInput(
        poll: 60, gauge: 60, current: 1_000, voltage: 12,
        capacity: 4_022, maxCapacity: 4_102
    ))
    for poll in stride(from: 70.0, through: 110.0, by: 10.0) {
        _ = minorFCCResolver.resolve(stagedInput(
            poll: poll, gauge: 60, current: 1_000, voltage: 12,
            capacity: 4_022, maxCapacity: 4_102
        ))
    }
    let minorFCC = minorFCCResolver.resolve(stagedInput(
        poll: 120, gauge: 120, current: 1_000, voltage: 12,
        capacity: 4_044, maxCapacity: 4_104
    ))
    expect(abs((minorFCC.chargingPower.acceptedValue ?? 0) - 12) < 0.001
           && minorFCC.chargeSpeed.acceptedValue?.source == .measured,
           "稳定功率保持最新V×I；轻微FCC变化只修正近2分钟充电速度")

    var closureResolver = PowerAssessmentResolver()
    _ = closureResolver.resolve(stagedInput(
        poll: 0, gauge: 0, current: 840, voltage: 12,
        capacity: 4_000, maxCapacity: 4_100,
        directInput: 30, viInput: 30, systemPower: 20, systemLoad: 30
    ))
    for poll in stride(from: 10.0, through: 50.0, by: 10.0) {
        _ = closureResolver.resolve(stagedInput(
            poll: poll, gauge: 0, current: 840, voltage: 12,
            capacity: 4_000, maxCapacity: 4_100,
            directInput: 30, viInput: 30, systemPower: 20, systemLoad: 30
        ))
    }
    _ = closureResolver.resolve(stagedInput(
        poll: 60, gauge: 60, current: 840, voltage: 12,
        capacity: 4_014, maxCapacity: 4_100,
        directInput: 30, viInput: 30, systemPower: 20, systemLoad: 30
    ))
    for poll in stride(from: 70.0, through: 110.0, by: 10.0) {
        _ = closureResolver.resolve(stagedInput(
            poll: poll, gauge: 60, current: 840, voltage: 12,
            capacity: 4_014, maxCapacity: 4_100,
            directInput: 30, viInput: 30, systemPower: 20, systemLoad: 30
        ))
    }
    let closedSource = closureResolver.resolve(stagedInput(
        poll: 120, gauge: 120, current: 840, voltage: 12,
        capacity: 4_028, maxCapacity: 4_100,
        directInput: 30, viInput: 30, systemPower: 20, systemLoad: 30
    ))
    expect(closedSource.systemLoad.origin == .batteryDataSystemPower
           && closedSource.systemLoad.acceptedValue == 20,
           "SystemPower与SystemLoad冲突时选择满足输入减电池功率闭合的来源")
}

// MARK: - 电脑主机窗口平均功率

print("── 电脑主机平均功率：累计值差分折算、分段与预热口径")

do {
    /// 实测节奏：电量计每 60 秒发一帧，计数器每帧 +59（即每秒一次采样）。
    /// App 每 10 秒落一个样本，所以同一帧内的 6 个样本累计值完全相同。
    func loadSample(
        secondsFromStart: Double,
        accumulated: Int64?,
        count: Int64?
    ) -> RealtimeDataPoint {
        RealtimeDataPoint(
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + secondsFromStart),
            voltage: 12.0, amperage: -1_000, power: 12.0,
            temperature: 30, percent: 80,
            accumulatedSystemLoad: accumulated,
            systemLoadAccumulatorCount: count
        )
    }

    var loadDetail = healthyDetail()
    loadDetail.accumulatedSystemLoad = 1_706_973_057
    loadDetail.systemLoadAccumulatorCount = 276_617
    loadDetail.presentRawFields.formUnion([
        SystemLoadAverage.accumulatedFieldPath, SystemLoadAverage.countFieldPath
    ])
    let loadData = data(from: loadDetail)

    /// 生成连续的 10 秒采样：每 6 个样本（60 秒）电量计发一帧，
    /// 帧内累计值不动，帧边界 +590_000 mW·samples / +59 次采样 ⇒ 每帧均值 10 W。
    func steadyFrames(
        frames: Int,
        startSecond: Double = 0,
        firstAccumulated: Int64 = 1_700_000_000,
        firstCount: Int64 = 276_000
    ) -> [RealtimeDataPoint] {
        var result: [RealtimeDataPoint] = []
        var accumulated = firstAccumulated
        var count = firstCount
        for frame in 0..<frames {
            for tick in 0..<6 {
                result.append(loadSample(
                    secondsFromStart: startSecond + Double(frame) * 60 + Double(tick) * 10,
                    accumulated: accumulated, count: count
                ))
            }
            accumulated += 590_000
            count += 59
        }
        return result
    }

    let steady = steadyFrames(frames: 12)
    let steadyNow = steady.last!.timestamp
    let steadySet = SystemLoadAverage.resolve(
        data: loadData, samples: steady, now: steadyNow
    )

    if let oneMinute = steadySet.state(.oneMinute).point {
        expect(abs(oneMinute.watts - 10) < 0.001
               && oneMinute.gaugeSampleCount == 59,
               "1 分钟窗口按 Δ累计 ÷ Δ采样次数 ÷ 1000 折算出 10 W，覆盖 59 次采样")
    } else {
        expect(false, "1 分钟窗口应有结果")
    }
    if let tenMinute = steadySet.state(.tenMinutes).point {
        expect(abs(tenMinute.watts - 10) < 0.001
               && tenMinute.gaugeSampleCount == 59 * 10
               && tenMinute.windowSeconds == 600,
               "10 分钟窗口覆盖十帧共 590 次采样、跨度 600 秒")
    } else {
        expect(false, "10 分钟窗口应有结果")
    }
    expect(steadySet.state(.oneMinute) == .measured(steadySet.state(.oneMinute).point!)
           && steadySet.state(.tenMinutes) == .measured(steadySet.state(.tenMinutes).point!),
           "跨度落在接受带内的窗口判为实测，不标预热")

    // 只有 3 分钟历史时，30 分钟卡必须给出真实已覆盖跨度而不是假装满窗口。
    let shortHistory = Array(steady.prefix(6 * 4))
    let shortSet = SystemLoadAverage.resolve(
        data: loadData, samples: shortHistory,
        now: shortHistory.last!.timestamp
    )
    if case let .partial(point) = shortSet.state(.thirtyMinutes) {
        expect(abs(point.watts - 10) < 0.001
               && point.gaugeSampleCount == 59 * 3
               && !point.coversNominalWindow,
               "30 分钟窗口未积满时给出真实三帧均值并标记未达标称跨度")
        expect(DashboardMetricSnapshot.averagePowerHint(shortSet.state(.thirtyMinutes))
                .contains("3"),
               "预热期副标题按电量计真实采样数报出约 3 分钟覆盖")
    } else {
        expect(false, "30 分钟窗口未积满时应为 partial 而不是 measured 或空值")
    }

    // 计数器回退（重启或电量计重校准）必须断段重启，不得产生负均值或跨越尖峰。
    let afterReset = Array(steady.prefix(6 * 3)) + steadyFrames(
        frames: 3, startSecond: 180, firstAccumulated: 12_000, firstCount: 12
    )
    let resetHistory = SystemLoadAverage.history(samples: afterReset, window: .oneMinute)
    expect(resetHistory.allSatisfy { $0.watts >= 0 },
           "计数器回退后不得产生负的平均功率")
    expect(Set(resetHistory.map(\.segmentID)).count >= 2,
           "计数器回退在历史里另起分段，折线不跨越重启相连")
    expect(resetHistory.last.map { $0.startCount >= 12 } ?? false,
           "重启后的窗口只用新段内的计数器端点")

    // 观测中断（休眠）同样断段：墙钟跨度会与电量计采样数脱节。
    let afterSleep = Array(steady.prefix(6 * 3)) + steadyFrames(
        frames: 3, startSecond: 180 + 3_600,
        firstAccumulated: 1_800_000_000, firstCount: 300_000
    )
    let sleepHistory = SystemLoadAverage.history(samples: afterSleep, window: .oneMinute)
    expect(sleepHistory.last.map { $0.startCount >= 300_000 } ?? false,
           "休眠中断后窗口不跨越缺口取端点")
    expect(sleepHistory.allSatisfy { $0.windowSeconds <= $0.window.maximumSeconds },
           "休眠缺口不会被折算成一个横跨一小时的“1 分钟”均值")

    // 缺字段的机器必须整组不可用，而不是显示 0 W。
    var barePresent = healthyDetail()
    barePresent.accumulatedSystemLoad = nil
    barePresent.systemLoadAccumulatorCount = nil
    let bareSet = SystemLoadAverage.resolve(
        data: data(from: barePresent), samples: steady, now: steadyNow
    )
    expect(SystemLoadAverageWindow.allCases.allSatisfy { bareSet.state($0) == .unavailable },
           "电量计不提供累计字段时四个窗口一律 unavailable")

    // 同一帧内没有第二次读数时只能是 collecting。
    let singleFrame = Array(steady.prefix(6))
    let singleSet = SystemLoadAverage.resolve(
        data: loadData, samples: singleFrame, now: singleFrame.last!.timestamp
    )
    expect(singleSet.state(.oneMinute) == .collecting,
           "只有一帧累计读数时为 collecting，不猜一个数出来")

    // 帮助面板必须打印可手算复核的端点，并按窗口给出独立身份。
    let help = DashboardHelp.averagePower(
        DashboardMetricSnapshot(data: loadData, realtimeData: steady),
        window: .fiveMinutes,
        state: steadySet.state(.fiveMinutes),
        history: steadySet.history(.fiveMinutes)
    )
    expect(help.id == "power.average.5m", "五分钟平均功率帮助面板身份稳定")
    expect(help.substitution.contains("÷ 1000")
           && help.substitution.contains("W"),
           "帮助面板代入式打印真实端点与除数，可对着 ioreg 手算")
    expect(help.rawFields.contains { $0.name == "Derived.LoadWindowGaugeSamples" }
           && help.rawFields.contains { $0.name == "Derived.LoadWindowSpan" }
           && help.rawFields.allSatisfy { !$0.localizedExplanation.isEmpty },
           "帮助面板列出窗口采样数与真实跨度，且每行都有本地化解释")
    expect(help.trend?.unit == "W" && help.trend?.preservesSourceSegments == true,
           "趋势单位与分段口径由 MetricHelpTrend 定义")
}

// MARK: - 帧间携带：探针不把已确认帧降级成估算

print("── 实时功率：Gauge 帧之间保持原帧质量")

do {
    var resolver = PowerAssessmentResolver()
    let carryBase = Date(timeIntervalSince1970: 1_800_100_000)
    func batteryFrame(
        poll: TimeInterval,
        gauge: TimeInterval,
        isTransitionProbe: Bool = false
    ) -> PowerAssessmentInput {
        PowerAssessmentInput(
            externalConnected: false, rawExternalConnected: false,
            adapterDetailsPresent: false, adapterRatedWatts: nil,
            isCharging: false, isFullyCharged: false,
            gaugeUpdateTime: carryBase.addingTimeInterval(gauge),
            learnedGaugeInterval: 60,
            currentPercent: 80,
            fullChargeCapacity: 4_100,
            avgTimeToFullMinutes: nil,
            rawCurrentCapacity: 3_500, rawMaxCapacity: 4_100,
            batteryCurrentMilliamps: -1_000, batteryVoltageVolts: 12.0,
            systemPowerInWatts: 0,
            systemVoltageInVolts: 0,
            systemCurrentInAmps: 0,
            systemPowerInAccumulatorCount: nil,
            systemPowerWatts: 12.0, systemLoadWatts: 12.0,
            portControllers: [],
            transitionEstimateReady: true,
            isTransitionProbe: isTransitionProbe,
            polledAt: carryBase.addingTimeInterval(poll)
        )
    }

    // 电池供电、SystemPower 与 SystemLoad 一致的帧：应当判为稳定值。
    _ = resolver.resolve(batteryFrame(poll: 0, gauge: 0))
    let confirmed = resolver.resolve(batteryFrame(poll: 10, gauge: 0))
    expect(confirmed.systemLoad.valueQuality == .stable
           && confirmed.systemLoad.acceptedValue == 12.0,
           "两个来源一致的 Gauge 帧判为稳定值")
    let confirmedAt = confirmed.systemLoad.observedAt

    // 帧之间的 1 秒探针：同一帧未变，必须原样复述而不是降级成估算值。
    resolver.observeProbe(at: carryBase.addingTimeInterval(30))
    let carried = resolver.resolve(
        batteryFrame(poll: 30, gauge: 0, isTransitionProbe: true)
    )
    expect(carried.systemLoad.valueQuality == .stable
           && carried.systemLoad.acceptedValue == 12.0,
           "Gauge 帧之间的探针保持稳定值，不降级成估算值")
    expect(carried.systemLoad.observedAt == confirmedAt,
           "复述保留原帧观测时刻，卡片“上次”不跳到探针时间")
    expect(carried.systemLoad.blockers.isEmpty,
           "复述不再挂 waitingForGaugeFrame，折线不打 E")
}

// ── 诊断报告：远端机器只能给日志加截图，自检必须替维护者点出根因
do {
    print("── 诊断报告：类型误读自检")

    // 另一台机器实测：整机功率显示成 1,091,582,484 W。那是 9.0142W 的 float32
    // 位模式 0x41103A14 被当整数读，界面上完全看不出来。
    let poisoned: [String: Any] = [
        "BatteryData": ["SystemPower": 1_091_582_484],
        "Voltage": 12_813,
        "Amperage": 2_862,
    ]
    expect(DiagnosticReport.kind(of: DiagnosticReport.rawValue(poisoned, "BatteryData.SystemPower"))
            == "integer",
           "报告如实报出 CFNumber 真实类型是整数，而不是 as? Double 的结果")
    let hint = DiagnosticReport.float32BitPattern(1_091_582_484 as NSNumber)
    expect(hint.map { abs($0 - 9.0142) < 0.001 } == true,
           "整数按 float32 位模式重解释得到 9.0142W"
            + " [\(hint.map { String($0) } ?? "nil")]")

    var poisonedData = BatteryData()
    poisonedData.isOnAC = true
    let poisonedSnapshot = DashboardMetricSnapshot(data: poisonedData, realtimeData: [])
    let poisonedFindings = DiagnosticReport.findings(
        registry: poisoned, snapshot: poisonedSnapshot
    )
    expect(poisonedFindings.contains { $0.level == .critical && $0.text.contains("float32") },
           "自检直接点名 float32 位模式误读，维护者不必自己反推数字"
            + " [\(poisonedFindings.map(\.text).joined(separator: " | ").prefix(120))]")

    // 本机这类正常机器给的是真浮点，不能误报。
    let healthy: [String: Any] = ["BatteryData": ["SystemPower": 7.7032833099365234]]
    expect(DiagnosticReport.kind(of: DiagnosticReport.rawValue(healthy, "BatteryData.SystemPower"))
            == "real"
           && DiagnosticReport.float32BitPattern(7.7032833099365234 as NSNumber) == nil,
           "浮点字段不做位模式重解释，正常机器不被误报")
    let healthyFindings = DiagnosticReport.findings(
        registry: healthy, snapshot: poisonedSnapshot
    )
    expect(!healthyFindings.contains { $0.level >= .warning },
           "正常浮点读数不产生 warning 及以上结论")

    // `estimated` 恰好九字符，与 quality 列宽相等。上一版表头是手写字符串、数据行
    // 是 padding 出来的，两边一撞就输出成 `estimatedyes`，所以这里专挑它当样本。
    let reportSampleAt = Date(timeIntervalSince1970: 1_700_000_000)
    let alignmentSample = RealtimeDataPoint(
        timestamp: reportSampleAt,
        voltage: 13.182,
        amperage: 662,
        power: 9.923,
        temperature: 30.5,
        percent: 96,
        inputPower: nil,
        adapterVoltage: nil,
        adapterCurrent: nil,
        isOnAC: true,
        batteryPower: 8.73,
        batteryPowerQuality: .estimated
    )
    let averages = SystemLoadAverageSet(
        states: [.oneMinute: .measured(SystemLoadAveragePoint(
            timestamp: reportSampleAt,
            window: .oneMinute,
            watts: 13.12,
            startAccumulated: 1_000,
            endAccumulated: 1_787,
            startCount: 100,
            endCount: 159,
            windowSeconds: 59,
            gaugeSampleCount: 59,
            segmentID: 1
        ))],
        histories: [:]
    )
    let rate = BatteryDischargeRateState.measured(BatteryDischargeRatePoint(
        timestamp: reportSampleAt,
        percentPerMinute: -0.42,
        olderCapacityMilliampHours: 3_913,
        newerCapacityMilliampHours: 3_800,
        fullChargeCapacityMilliampHours: 4_096,
        windowSeconds: 300,
        segmentID: 1,
        sampleCount: 30
    ))

    let report = DiagnosticReport.make(
        registry: poisoned,
        snapshot: poisonedSnapshot,
        samples: [alignmentSample],
        loadAverages: averages,
        dischargeRate: rate,
        environment: DiagnosticReport.Environment(
            appVersion: "1.3", appBuild: "8",
            systemVersion: "Version 26.0", hardwareModel: "MacBookPro18,3",
            generatedAt: reportSampleAt
        )
    )
    expect(report.contains("MacBookPro18,3") && report.contains("Version 26.0")
           && report.contains("1.3") && report.contains("8"),
           "报告含机型、系统版本与 App 版本构建号，便于区分机型差异")
    expect(report.contains("== raw fields ==") && report.contains("== values the app is showing ==")
           && report.contains("== verdict ==") && report.contains("== findings =="),
           "报告同时给出底层原始字段与 App 当前输出，两者并排才能定位")

    // 覆盖率：报告的用途是证明界面上那个数从哪来，所以每张卡都得有一行。第一版
    // 手写了八行，缺的十二张恰好包含健康度和四档平均功率。
    let groupedMetrics = DashboardOverviewMetricGroup.allCases.flatMap(\.defaultMetrics)
    let ungrouped = Set(DashboardOverviewMetric.allCases).subtracting(groupedMetrics)
    expect(ungrouped.isEmpty,
           "每个指标都归属某一分组，否则报告按分组遍历时会漏印"
            + " [游离 \(ungrouped.map(\.rawValue).sorted())]")
    let missingCards = DashboardOverviewMetric.allCases.filter {
        !report.contains("  " + $0.rawValue.padding(toLength: 20, withPad: " ", startingAt: 0) + ": ")
    }
    expect(missingCards.isEmpty,
           "\(DashboardOverviewMetric.allCases.count) 张总览卡每张都在报告里有一行"
            + " [缺 \(missingCards.map(\.rawValue).sorted())]")

    // 健康度是逆推公式，三个输入缺一个就无法拿系统设置的百分比复算。
    expect(report.contains("rawMax=") && report.contains("design=")
           && report.contains("packReserve="),
           "健康度印出逆推公式的三个输入")
    for key in ["DesignCapacity", "PackReserve", "MaxCapacity"] {
        expect(report.contains(key), "raw 段收录 \(key)，健康度才能自证")
    }

    // raw 段是手写清单，values 段遍历卡片枚举，两者会脱节。实测漏过一次：四档平均
    // 功率写 collecting、输入电压写 absent，而成因 key 一个都没印，报告自证不了。
    for path in [SystemLoadAverage.accumulatedFieldPath, SystemLoadAverage.countFieldPath] {
        expect(report.contains(path),
               "raw 段收录 \(path)，四档平均功率空着时才分得清没计数器和在预热")
    }
    for key in ["PowerTelemetryData.SystemVoltageIn", "PowerTelemetryData.SystemCurrentIn"] {
        expect(report.contains(key),
               "raw 段收录 \(key)，采集端的 fallback 取到 0 才不会被误读成 absent")
    }
    // 写死列宽会截断更长的 key，截断后上面的 contains 全过、报告里却是残缺名字。
    expect(report.contains(SystemLoadAverage.countFieldPath + " "),
           "最长的 raw key 完整印出，不被列宽截断")

    // 窗口值必须带上它实际覆盖了多少，否则一个数字看不出可不可信。
    expect(report.contains("13.120 W") && report.contains("gaugeSamples=59")
           && report.contains("accumulated=1000->1787"),
           "平均功率印出瓦数、电量计采样数与累计器端点，可直接复算")
    expect(report.contains("state=unavailable"),
           "没有数据的窗口如实标 unavailable，不留空值让人当成 0 W")
    expect(report.contains("window=300s") && report.contains("capacity=3913->3800"),
           "放电速度带上实际窗口与容量端点，只印百分比无法判断可信度")

    // 列对齐：表头和数据行现在走同一个 row()，这条断言守住它们不再各自漂移。
    let reportLines = report.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    func columnStart(_ line: String, _ token: String) -> Int? {
        line.range(of: token).map { line.distance(from: line.startIndex, to: $0.lowerBound) }
    }
    expect(!report.contains("estimatedyes"),
           "quality 与 onAC 之间保留分隔，不粘成 estimatedyes")
    if let header = reportLines.first(where: { $0.contains("battPow") }),
       let dataRow = reportLines.first(where: { $0.contains("estimated") }) {
        expect(columnStart(header, "onAC") == columnStart(dataRow, "yes"),
               "onAC 列在表头与数据行从同一列开始"
                + " [表头 \(columnStart(header, "onAC") ?? -1)"
                + " 数据 \(columnStart(dataRow, "yes") ?? -1)]")
        expect(columnStart(header, "quality") == columnStart(dataRow, "estimated"),
               "quality 列在表头与数据行从同一列开始"
                + " [表头 \(columnStart(header, "quality") ?? -1)"
                + " 数据 \(columnStart(dataRow, "estimated") ?? -1)]")
    } else {
        expect(false, "报告里应有 samples 表头与一行 estimated 数据")
    }
    // 隐私红线：截图可以打码，日志里的序列号不会，所以根本不收集。
    for forbidden in ["Serial", "serial", "BatterySerialNumber", "DeviceName"] {
        expect(!report.contains(forbidden),
               "诊断报告不含 \(forbidden)，用户才敢原样贴出来")
    }
}

print("\n" + (failures == 0 ? "✅ 全部通过" : "❌ \(failures) 项失败"))
exit(failures == 0 ? 0 : 1)
