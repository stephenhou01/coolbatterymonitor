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
| 诊断报告卡 `DiagnosticReportCard`（一键复制，3 秒内显示已复制） | `shell.copy_diagnostic_report` `shell.copy_diagnostic_report_hint` `shell.copy` `shell.copied` | `BatteryService.readRegistry()` `batteryData` `realtimeData` `Bundle` 版本 / 构建号 `ProcessInfo` 系统版本 `BatteryService.hardwareModel()` | `Views/DashboardDiagnosticsPage.swift`（`DiagnosticReportCard`，挂载于外层 `body`） | `Models/DiagnosticReport.swift` |

## 诊断报告的硬口径

- 报告正文是英文技术格式，**不进十语言语言包**：它是导出给维护者的数据，不是界面文案；只有按钮与说明文字走本地化。
- 只写剪贴板，不落盘、不联网、不含设备或电池序列号（`MainMetrics` 有反向断言逐个兜住）。机型加系统版本已足够定位机型差异，序列号只会让用户不敢把日志贴出来。
- 必须同时给出**原始字段的真实 CFNumber 类型**与 App 采用值。截图只能看到后者：实测另一台机器把整机功率显示成 1,091,582,484 W，那是 9.0142 W 的 float32 位模式 `0x41103A14` 被当整数读，而 `as? Double` 对整数 NSNumber 同样成功，从界面无法分辨。
- `findings` 段是这张卡存在的理由：让 App 自己点名根因，而不是让维护者对着一堆数字反推。规则只增不减，每条都对应一次真实发生过的故障。

---

