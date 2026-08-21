> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 诊断页（侧边栏第 4 项）

| 区域 | 文案 key | 动态变量 | 渲染位置 | 数据来源 |
|---|---|---|---|---|
| 健康诊断卡 `HealthDiagnosisCard`（评分环 = `health.score`，等级色 = `health.level`） | `insight.section.health` `insight.level.excellent` `insight.collapse` `insight.expand_factors` `insight.life.label` `insight.life.months` `insight.age.label` `insight.factor.cycles` | `diagnosis.score/level/headline/factors/remainingLife/age` `showFactors` | `Views/InsightCards.swift:5-187`（环 103-112；挂载 `DashboardDiagnosticsPage.swift:16`） | `Services/InsightEngine.swift:60-66`（`BatteryInsight.health` :145） |
| 充电习惯卡 `ChargingHabitCard`（评分条 = `habit.score`/100，等级字母 = `habit.grade`） | `insight.section.habit` `insight.collecting` `insight.days_left` | `habit.score/grade/behaviors/topSuggestion/daysCollected/daysNeeded` | `Views/InsightCards.swift:261-295`（挂载 `:17`） | `Services/InsightEngine.swift:76-83`（`.habit` :146） |
| 配件诊断卡 `AccessoryCard`（无环，状态由 `isConnected` + `checks.passed` 决定） | `insight.section.accessory` | `accessory.isConnected/summary/subtitle/checks/suggestion` | `Views/InsightCards.swift:320-376`（挂载 `:18`） | `Services/InsightEngine.swift:93-98`（`.accessory` :147） |
| 功耗分析卡 `PowerAnalysisCard`（无环，进度条 = 每进程 `cpuPercent`，主色 = `power.level`） | `insight.section.power` `insight.power.eta` `insight.power.on_ac` `proc.col_cpu` | `analysis.currentWatts/level/estimatedHoursRemaining/topConsumers/note` `displayName` `cpuPercent` `energyImpact` | `Views/InsightCards.swift:380-448`（挂载 `:19`） | `Services/InsightEngine.swift:125-130`（`.power` :148） |
| 系统异常汇总卡 `SystemAnomalySummaryCard`（计数徽标 = `anomalies.count`，最多列 8 条） | `shell.system_anomalies` `p.system_no_anomaly` | `anomalies.count` `field.metadata.path` `field.anomalyReason` `field.valueWithUnit` `field.anomalyLevel` `dataVersion` `selectedHelp` | `Views/DashboardDiagnosticsPage.swift:42-113`（调用 21-22） | `Models/SystemDataSnapshot.swift`（`systemDataSnapshot`，取用点 `:44`） |
| 页头 + 加载占位 | `shell.diagnostics` `shell.diagnostics_subtitle` `shell.diagnosing` | `batteryService.insight` | `Views/DashboardDiagnosticsPage.swift:10-13,24-31` | `Services/InsightEngine.swift:144-149` |
| 诊断报告卡 `DiagnosticReportCard`（一键复制，3 秒内显示已复制） | `shell.copy_diagnostic_report` `shell.copy_diagnostic_report_hint` `shell.copy` `shell.copied` | `BatteryService.readRegistry()` `batteryData` `realtimeData` `systemLoadAverages` `dischargeRateState` `Bundle` 版本 / 构建号 `ProcessInfo` 系统版本 `BatteryService.hardwareModel()` | `Views/DashboardDiagnosticsPage.swift`（`DiagnosticReportCard`，挂载于外层 `body`） | `Models/DiagnosticReport.swift` |

## 诊断报告的硬口径

- 报告正文是英文技术格式，**不进十语言语言包**：它是导出给维护者的数据，不是界面文案；只有按钮与说明文字走本地化。
- 只写剪贴板，不落盘、不联网、不含设备或电池序列号（`MainMetrics` 有反向断言逐个兜住）。机型加系统版本已足够定位机型差异，序列号只会让用户不敢把日志贴出来。
- 必须同时给出**原始字段的真实 CFNumber 类型**与 App 采用值。截图只能看到后者：实测另一台机器把整机功率显示成 1,091,582,484 W，那是 9.0142 W 的 float32 位模式 `0x41103A14` 被当整数读，而 `as? Double` 对整数 NSNumber 同样成功，从界面无法分辨。
- `findings` 段是这张卡存在的理由：让 App 自己点名根因，而不是让维护者对着一堆数字反推。规则只增不减，每条都对应一次真实发生过的故障。
- `values` 段必须覆盖总览页**每一张卡**，且由 `DashboardOverviewMetricGroup.defaultMetrics` 与 `DashboardOverviewMetric` 驱动遍历，不得手写行。`DiagnosticReport.cardLine` 的 `switch` 穷尽全部指标，新增一张卡漏加会编译失败；`MainMetrics` 另有断言核对二十张卡逐张在报告里有一行，兜住 `defaultMetrics` 漏挂的情况。手写版曾只印八行，缺的十二张恰好包含健康度和四档平均功率。
- 窗口聚合值（`averagePower` 四档、`dischargeRate`）必须连同**实际覆盖跨度**一起印：平均功率带 `state` / `span` / `gaugeSamples` / 累计器端点，放电速度带 `window` / `samples` / 容量端点。只印一个数字无法判断它可不可信，也无法复算。
- 健康度必须同时印 `system` 与 `raw` 两个口径及三个输入（`AppleRawMaxCapacity` / `DesignCapacity` / `PackReserve`），因为首选公式是逆推的（见 `BatteryHardwareDetail.systemHealthPercent`）。缺任一输入，维护者就无法拿系统设置里的百分比判断是公式不适用于该机型还是取值本身错了。
- `raw` 段必须收录**每张空卡的成因 key**，包括采集端的 fallback key。它是手写清单，会跟 `values` 段脱节：实测一份真实报告里四档平均功率写 `collecting`、`inputVoltage` 写 `absent`，而 `AccumulatedSystemLoad` / `SystemLoadAccumulatorCount` / `SystemVoltageIn` / `SystemCurrentIn` 一个都没印——报告分不出「这台机器没有计数器」和「刚启动在预热」，也把 fallback 取到的 0 显示成取不到。`MainMetrics` 逐个断言这四个 key 在段内。
- `raw` 段列宽按清单里最长 key 计算，不写死。`padding(toLength:)` 对更长的字符串是**截断**：写死 34 时 `PowerTelemetryData.SystemLoadAccumulatorCount`（45 字符）会印成残缺名字，而 `contains(key)` 类断言照过。
- `samples` 表头与数据行走同一个 `row()` 列宽函数。手写表头会漂移：`quality` 列宽正好等于 `estimated` 的九字符时，它与 `onAC` 之间一个空格都不剩，输出成 `estimatedyes`。

---

