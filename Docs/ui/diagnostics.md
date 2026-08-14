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

---

