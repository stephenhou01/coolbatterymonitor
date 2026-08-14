# BatteryMonitor 纵向功能链地图

**用途**：已知“界面上看到的功能”或准备修改一个数字/交互时，用稳定的 `feature:<id>` 一次找到 UI、算法权威、采集/状态、复用消费者、本地化源和测试入口。

只读当前任务命中的一行，再打开其中列出的具体文件；不要默认通读全部地图。已知界面区域先查 `UI-MAP.md`，已知文件职责先查 `CODE-MAP.md`。

## 阅读约定

- `文件#符号` 是稳定锚点，不依赖会漂移的行号；用 `rg -n '符号' 文件` 精确定位。
- **权威计算**只能有一个。View 可以选择和格式化，不能复制业务公式。
- **复用消费者**用于判断修改影响面；动权威计算前至少检查这一列。
- **本地化源**是 `Localization/Sources/` 下的编辑范围，生成包不得直接修改。
- 表中测试只列最接近的入口；完整运行、安全和签名规则只见 `QA-RUNBOOK.md`。

## 续航与历史

| Feature ID | UI 入口 | 权威计算 / 选择 | 采集、状态、持久化 | 复用消费者 | 本地化源 | 测试入口 |
|---|---|---|---|---|---|---|
| `feature:runtime.comparison` | `BatteryMonitor/Views/DashboardOverviewPage.swift#DashboardOverviewPage`；`BatteryMonitor/Views/RemainingTimeHeroSection.swift#RemainingTimeHeroSection` | `BatteryMonitor/Models/DashboardMetricSnapshot.swift#systemRuntimeMinutes`、`#stableRuntimeMinutes`、`#currentLoadRuntimeMinutes`、`#displayedRuntimeMinutes` | `BatteryMonitor/Services/BatteryService+Hardware.swift#parseHardwareDetail` 提供系统值与原始功率；`BatteryMonitor/Services/BatteryService.swift#realtimeData` 提供稳健窗口 | 总览、技术页、菜单栏、帮助抽屉、实时趋势 | `Localization/Sources/overview/runtime-comparison.json`；`technical/remaining-time.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:runtime.history` | `BatteryMonitor/Views/RemainingTimeHistorySection.swift#RemainingTimeHistorySection`；`BatteryMonitor/Views/DashboardTrendsPage.swift#DashboardTrendsPage` | `BatteryMonitor/Models/RuntimeSample.swift#isValid` 与 `#minimumSamplingInterval` | `BatteryMonitor/Services/BatteryService.swift#runtimeSamples`、`#saveRuntimeHistoryIfNeeded` | 技术页历史图、趋势页汇总、续航帮助 | `Localization/Sources/technical/runtime-history.json`；`trends/realtime-monitor.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |
| `feature:runtime.benchmark` | `BatteryMonitor/Views/RuntimeBenchmarkSection.swift#RuntimeBenchmarkSection` | `BatteryMonitor/Models/BatteryModelSpecification.swift#BatteryModelSpecification` | 当前机型和电池快照来自 `BatteryService` | 技术页、续航帮助 | `Localization/Sources/technical/runtime-benchmark.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |

## 功率、充电与能量流

| Feature ID | UI 入口 | 权威计算 / 选择 | 采集、状态、持久化 | 复用消费者 | 本地化源 | 测试入口 |
|---|---|---|---|---|---|---|
| `feature:power.current` | 总览电脑主机分组的“电脑主机实时功率”、技术页功率中心、菜单栏与趋势图 | `BatteryMonitor/Models/DashboardMetricSnapshot.swift#currentPowerWatts` | `BatteryMonitor/Services/BatteryService+Hardware.swift#parseHardwareDetail`；`BatteryMonitor/Services/BatteryService.swift#realtimeData` | `DashboardOverviewPage`、`PowerCenterSection`、`RealtimeMonitorView`、`MenuBarPresentation`、功率帮助 | `Localization/Sources/overview/battery-status.json`；`technical/power-center.json`；`trends/realtime-monitor.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:power.adapter-rating` | 总览充电器分组的“充电器协商功率上限”卡及问号里的类型、上限、当前连接时长、插拔/规格历史 | `BatteryMonitor/Models/TelemetryHistoryArchive.swift#AdapterUsageHistory`；内容选择为 `DashboardHelp.adapterPower` | `BatteryService` 每秒更新连接拓扑，10 秒从当前缓存把 `isOnAC`、`adapterRatedPower`、`adapterDescription` 写入 `RealtimeDataPoint`；三分钟归档对身份字段取最新状态而非平均；界面载入最近 24 小时 | 总览充电器分组、适配器问号、实时监控的额定功率序列；明确它是能力上限而非实时输出 | `Localization/Sources/trends/realtime-monitor.json`；`shared/help.json`；`technical/hardware-details.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Localization/main.swift` |
| `feature:power.adapter-output` | 总览充电器分组的“充电器实时输出功率”、输出电压/电流、能量流和帮助 | `PowerAssessmentResolver` 要求 `SystemPowerIn` 或输入 V×I 至少一路 >0.5W；单一路或守恒值先为 estimated，直接输入与输入 V×I 一致、或与守恒连续一致后为 stable；断开稳定 3 秒为 stable 0W | `BatteryService` 的一秒探针建立连接 epoch，Gauge 新帧驱动完整采集；10 秒历史保存数值、质量和来源且不跨 epoch 延续旧值 | `DashboardOverviewPage`、`PowerFlow.resolve`、`MenuBarPresentation`、`DashboardHelp.adapterOutputPower`；产品界面统一归属并命名为充电器输出，不再显示“电脑主机输入” | `Localization/Sources/overview/power-flow.json`；`overview/battery-status.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` 的 121 帧、过渡估算与两小时匿名化片段回放 |
| `feature:power.battery-charging` | 电池充/放电小组的方向功率与方向电流、系统充满时间及电池状态面板；按“计算中/稳定值”展示同源 V×I | 插入或拔出后拓扑先稳定 3 秒；以拔插状态变化时刻为严格 epoch 边界，只有 `Gauge UpdateTime` 晚于该时刻才是新帧，早于或等于都按旧帧；第一同向新帧为 1/2，第二同向新帧立即 stable；稳定 signed power 取最新 pack voltage × signed current，±0.5W 死区归零。`DashboardMetricSnapshot` 将正方向拆为充电功率/电流、负方向绝对值拆为放电功率/电流，反方向固定为 0；第一份合格正向观测可同时显示估算功率与同源电流，但不升级置信度；此时放电功率/电流为 0，放电速度无值并备注“充电中，无放电相关数据”；充满时间直读有效 `AvgTimeToFull`，折线独立取接电期间 `AppleRawCurrentCapacity` | `BatteryService` 每秒只读 `ExternalConnected`/`UpdateTime`；Gauge `UpdateTime` 变化立即完整刷新；旧功率和旧正电流不能跨连接 epoch；FCC 重估重置帧证据；110–120 秒 Current−FCC 窗口只用于充电速度切换 `.measured`，不阻挡功率稳定 | 电池状态面板、总览电池充电/放电组、`MenuBarPresentation`、`PowerFlow.resolve`、方向功率/电流与充满时间帮助 | `Localization/Sources/overview/power-flow.json`；`overview/battery-status.json`；`trends/realtime-monitor.json`；`menubar/dashboard.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` 的拔插/Gauge严格时序、首帧充电电流、方向互斥归零、充电中放电备注、V×I、系统充满时间/容量曲线、3秒门、1/2→2/2、重复帧、FCC重估与两小时回放；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:charging.speed` | 总览充电动量主视觉、能量流、菜单栏指标、充电记录与离线 Benchmark | `BatteryMonitor/Models/PowerAssessment.swift#PowerAssessmentResolver.resolveChargeSpeed`：本次连接的第一份新鲜正向 Gauge 帧到达后，电流÷FCC 发布推断速度；Gauge 尚未更新、零/负向电流均不启动读秒；电流字段缺失时只允许合格输入−负载兜底，不使用历史或适配器额定能力冒充本次读数；目标 120 秒、最低 110 秒有效跨度的 Δ(Current−FCC)÷最新 FCC÷时间切换实测；`ChargeSpeedEstimate` 提供每秒速率，`ChargingMomentumHero` 以 10 Hz UI 时钟显示从真实系统电量起步的四位小数预计增量和计时 | 推断速度不提高方向确认等级、不解锁 Benchmark；10 Hz 只重绘拟合数字，不改变 Gauge、采样、速度或置信度；连接 epoch、Gauge 帧、FCC 重估、PD/来源冲突都由同一 resolver 管理并及时清空速度；`BatteryService.chargeSpeed` 仅兼容读取 `PowerAssessment.chargeSpeed`；`ChargingBenchmarkCatalog.json` 只保存聚合分位，首版为空 | `ChargingMomentumHero`、`PowerFlow.resolve`、`MenuBarPresentation`、`ChargingSessionTracker`、`ChargingBenchmarkCatalog` 全部消费同一 assessment；Benchmark 只接受 `.measured` 且要求同机型/SOC/负载至少 30 人 | `Localization/Sources/overview/battery-status.json`；`menubar/dashboard.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` 的 10 Hz 连续小数、未更新Gauge/首个新帧/重复帧/近 2 分钟/FCC/冲突测试与独立 Benchmark fixture；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:charging.history` | 趋势页「充电记录」分段：三档摘要、电量桶、实时卡、最近十次比较和五十条明细 | `ChargingSessionTracker` 先按连接 epoch 建临时 envelope，再以两个 Gauge 帧、正向证据及 Q/容量净改善后验确认；`ChargingSession.evidence` 区分 live / retrospective / legacy | `BatteryService#recordChargingSession` 原子保存运行中状态和最近 50 条；Current/FCC 同跳只视为标尺重估；摘要继续复用实时/归档遥测 | `DashboardTrendsPage`、`ChargingHistoryDashboard`；当前速度只读复用 `chargeSpeed` | `Localization/Sources/trends/charging-history.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`python3 Localization/build-language-packs.py check` |
| `feature:power.flow` | `PowerFlowDiagram` 的三节点与三条边 | `PowerAssessmentResolver` 分开输出连接、方向、供电质量、容量净平均和两路整机功率裁决；`PowerFlow.resolve` 可消费当前 estimated 或 stable 值，并以 `≈`/“估算值”明确区分 | `BatteryService` 跨探针保存 epoch、Gauge 帧和 PD 端口计数基线；重复 `UpdateTime` 不累计证据；冲突或不稳定时不绘制具体瓦数 | 总览能量流、功率帮助、菜单栏和 `BatteryData.isOnAC` 消费者 | `Localization/Sources/overview/power-flow.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` 的连接、流向、121 帧、快速拔插及两小时匿名化片段回放；`QATests/TestKit/Sources/Localization/main.swift` |

## 容量、健康与硬件

| Feature ID | UI 入口 | 权威计算 / 选择 | 采集、状态、持久化 | 复用消费者 | 本地化源 | 测试入口 |
|---|---|---|---|---|---|---|
| `feature:capacity.health` | 总览健康卡、技术参数、诊断、菜单栏 | 对齐系统：`BatteryMonitor/Models/BatteryHardwareDetail.swift#systemHealthPercent`；裸值：`#rawHealthPercent`；页面选择：`BatteryMonitor/Models/DashboardMetricSnapshot.swift#healthPercent` | FCC、设计容量、`PackReserve` 由 `BatteryMonitor/Services/BatteryService+Hardware.swift#parseHardwareDetail` 提供 | 总览、容量拆解、硬件表、洞察、菜单栏、帮助 | `Localization/Sources/overview/battery-status.json`；`technical/capacity-breakdown.json`；`diagnostics/insights.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |
| `feature:capacity.state-of-charge` | 总览“电池电量”卡及帮助趋势 | 系统 `CurrentCapacity` 百分比；展示复用 `MenuBarPresentation.percentText` | `BatteryService.realtimeData.percent` 保留最近 24 小时，现有三档固定桶负责绘图 | 总览十六卡、电量帮助抽屉 | `Localization/Sources/overview/battery-status.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:capacity.discharge-rate` | 总览“容量放电速度”卡及帮助趋势 | `BatteryMonitor/Models/BatteryDischargeRate.swift`：同一放电段约五分钟的 `ΔAppleRawCurrentCapacity ÷ 当前 AppleRawMaxCapacity ÷ 分钟 × 100` | `BatteryService.dischargeRateState` / `dischargeRateHistory` 从现有实时与三分钟档案派生，不增加持久化 schema；休眠、充电、校准与缺字段断段 | 总览十六卡、容量放电速度帮助抽屉 | `Localization/Sources/overview/battery-status.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:capacity.breakdown` | `BatteryMonitor/Views/CapacityBreakdownSection.swift#CapacityBreakdownSection` | `BatteryMonitor/Models/DashboardMetricSnapshot.swift#currentCapacity`、`#inaccessibleCapacity`、`#truePermanentLoss` | 容量原始字段来自硬件详情；无额外 View 状态 | 技术页、容量帮助、洞察解释 | `Localization/Sources/technical/capacity-breakdown.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |
| `feature:hardware.catalog` | `BatteryMonitor/Views/CompleteHardwareDetailView.swift#CompleteHardwareDetailView` | 行定义：`BatteryMonitor/Views/CompleteHardwareMetricCatalog.swift#CompleteHardwareMetricCatalog`；存在性：`BatteryMonitor/Models/BatteryHardwareDetail.swift#presentRawFields` | 采集/解码：`BatteryMonitor/Services/BatteryService+Hardware.swift#parseHardwareDetail` | 技术页完整字段表、帮助原始字段 | `Localization/Sources/technical/hardware-details.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Localization/main.swift` |

## 进程、诊断与系统核验

| Feature ID | UI 入口 | 权威计算 / 选择 | 采集、状态、持久化 | 复用消费者 | 本地化源 | 测试入口 |
|---|---|---|---|---|---|---|
| `feature:process.load-context` | `BatteryMonitor/Views/ProcessListView.swift#ProcessListView`；功率中心；菜单栏进程区 | 排序/聚合：`BatteryMonitor/Models/ProcessInfo.swift#rankedForDisplay`；整机口径：`BatteryMonitor/Services/SystemCPULoad.swift#SystemCPULoad` | `BatteryMonitor/Services/ProcessMonitorService.swift#fetchProcesses` 与 `#topProcesses` | 趋势页、技术页、菜单栏、`BatteryMonitor/Services/BatteryService.swift#updateProcesses` 洞察上下文 | `Localization/Sources/trends/process-list.json`；`technical/power-center.json`；`menubar/dashboard.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |
| `feature:diagnostics.insights` | `BatteryMonitor/Views/InsightCards.swift#HealthDiagnosisCard` 等四类卡 | `BatteryMonitor/Services/InsightEngine.swift#InsightEngine` | `BatteryMonitor/Services/BatteryService.swift#insight` 每 30 秒或切语言重算；输入含 SOC 历史和进程上下文 | 诊断页、状态提示 | `Localization/Sources/diagnostics/insights.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |
| `feature:system.workbench` | `BatteryMonitor/Views/SystemDataWorkbenchView.swift#SystemDataWorkbenchView` | 元数据/换算：`BatteryMonitor/Models/SystemDataSnapshot.swift#SystemFieldCatalog` 与 `#SystemFieldValueConversion` | `BatteryMonitor/Services/SystemDataCollector.swift#collect`；`BatteryMonitor/Services/BatteryService.swift#systemDataSnapshot` | 技术页核验台、诊断异常汇总 | `Localization/Sources/technical/system-workbench.json`；`catalogs/system-fields.json`；`diagnostics/system-anomalies.json` | `QATests/TestKit/Sources/Localization/main.swift`；`Scripts/generate-system-field-catalog.py` |
| `feature:telemetry.history` | 实时监控及总览帮助的 10 分钟 / 1 小时 / 24 小时趋势 | `BatteryMonitor/Models/TelemetryHistoryArchive.swift#appending`、`#retainedForCharts`、`#mergedHistory`；输入电压/电流按连接 epoch 分段，质量合并从严，任一 estimated 不升级 stable | `BatteryService` 每 10 秒从当前缓存生成 `RealtimeDataPoint`，不触发完整硬件读取；电池、充电、输入和整机功率分别保存 optional quality/origin，旧缓存缺字段保持 nil | `RealtimeMonitorView`、帮助抽屉趋势、总览六张原始电气卡 | `Localization/Sources/trends/realtime-monitor.json`；`overview/battery-status.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |

## 菜单栏、帮助与本地化

| Feature ID | UI 入口 | 权威计算 / 选择 | 状态 / 持久化 | 复用消费者 | 本地化源 | 测试入口 |
|---|---|---|---|---|---|---|
| `feature:menu.metrics` | 状态栏 label、弹出面板、设置页指标编辑 | 枚举/顺序：`BatteryMonitor/Services/MenuBarSettings.swift#MenuBarMetric`；格式化：`BatteryMonitor/Views/MenuBarPresentation.swift#value` | `BatteryMonitor/Services/MenuBarSettings.swift#visibleMetrics`、`#visibleTrendMetrics` 写 `UserDefaults` | `MenuBarStatusItem`、`MenuBarDashboardView`、`DashboardSettingsPage`、`AppTheme` 图标 | `Localization/Sources/menubar/dashboard.json`；`settings/preferences.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/MenuBarSnapshotHarness.swift`；`QATests/TestKit/Sources/Localization/main.swift` |
| `feature:overview.metric-order` | 总览每个指标小组内的卡片拖拽 | `DashboardOverviewMetricGroup.defaultMetrics` 固定成员与默认顺序；`DashboardOverviewPage` 用自定义水平手势让拖动卡持续跟手，以拖动卡中心点越过同组其他卡中心线作为唯一换位判据，交叉时仅让其他卡 spring 让位，松手用无动画事务提交当前顺序 | `DashboardOverviewSettings` 纯函数把中心线左右关系换算成目标槽位，校验完整同组排列后按组写 `UserDefaults`；过滤未知/重复项并自动追加新指标 | 总览十六张指标卡；不改变采集、计算、帮助或组归属 | 无新增文案 | `QATests/TestKit/Sources/MainMetrics/main.swift` 的中轴线边界、跨多卡槽位、完整排列校验、同组移动、跨组拒绝、重启恢复与旧设置迁移 |
| `feature:settings.system-field-names` | 设置页“显示系统字段名称” | `BatteryMonitor/Services/SystemFieldDisplaySettings.swift#SystemFieldPresentation` 只转换字段名、公式、来源和搜索文本 | `SystemFieldDisplaySettings#showSystemFieldNames` 写 `app.technical.showSystemFieldNames`，缺失时固定关闭 | 概览指标脚注、帮助抽屉、完整硬件表、四层核验台、诊断异常汇总；不改变采集与计算 | `Localization/Sources/settings/preferences.json`；`shared/help.json`；`technical/system-workbench.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Localization/main.swift` |
| `feature:help.metric` | 所有指标旁的问号与抽屉 | 内容结构：`BatteryMonitor/Views/MetricHelpContent.swift#MetricHelpContent`；共用构造：`BatteryMonitor/Views/DashboardHelp.swift#DashboardHelp`；渲染：`BatteryMonitor/Views/MetricHelpView.swift#MetricHelpDrawer` | 趋势来自 `BatteryService` 遥测；读取时刻来自 `BatteryMonitor/Views/MetricHelpModels.swift#MetricReadStamp` | 总览、技术页、菜单栏的多个指标 | `Localization/Sources/shared/help.json` 及对应页面源文件 | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Localization/main.swift` |
| `feature:localization.runtime` | 语言选择器和全部用户可见文案 | `BatteryMonitor/Services/Localization.swift#L10n`、`#string`、`#format`、`#select` | 内置包逐 key 回退；外部包只能覆盖已有 key | 所有 View、洞察、字段 catalog、HTML 原型 | 唯一编辑权威为 `Localization/Sources/**/*.json`；生成物为 `Localization/Languages/*.json` | `python3 Localization/build-language-packs.py check`；`QATests/TestKit/Sources/Localization/main.swift` |

## 修改顺序

1. 在 `UI-MAP.md` 找到界面区域及 `feature:<id>`。
2. 只读本表命中行，先打开“权威计算 / 选择”，再按需要打开上游状态和 UI。
3. 修改前检查“复用消费者”；同一公式不得在另一个 View 或 Presentation 重新实现。
4. 用户可见文案必须完整阅读 `LOCALIZATION.md`，先查 key/译文再改源文件。
5. 按“测试入口”选择最小验证；运行 App 前完整阅读 `QA-RUNBOOK.md`。

## 维护约定

- 新增跨层功能时使用小写点分 ID，例如 `feature:charging.efficiency`；ID 一旦被 `UI-MAP.md` 引用就不要随意改名。
- 权威算法、上游状态、复用消费者或测试入口变化时更新对应一行；不要加入精确行号。
- `UI-MAP.md` 只保存界面区域和 Feature ID，不复制本表的纵向链路。
- 修改地图后运行 `python3 Scripts/check-doc-maps.py`。
