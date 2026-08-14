> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 趋势页（侧边栏第 3 项）

| 区域 | 文案 key | 动态变量 | 渲染位置 | 数据来源 |
|---|---|---|---|---|
| 页头 +「实时趋势 / 充电记录」页内分段 | `shell.trends_subtitle` `hist.tab_realtime` `hist.tab_history` | `DashboardDestination.trends.title` `selectedSection` | `Views/DashboardTrendsPage.swift#DashboardTrendsPage` | 分段选择只在当前页面生命周期内保留；侧边栏仍为五项 |
| 实时监控图 + 十指标切换 + 10分钟/1小时/24小时时间窗 + hover 读数 | `rt.title` `rt.collecting` `rt.time` `p.live_10s` `p.trend_last_*` `p.trend_fitted` `rt.y_*` | `selectedMetric` `selectedRange` `historySource` `visiblePoints` `hoveredPoint` `metricValue` `chartColor` `yAxisLabel` | `Views/RealtimeMonitorView.swift` | `Services/BatteryService.swift`（`realtimeData` + `archivedRealtimeData`）→ `Models/BatteryData.swift` `Models/TelemetryHistoryArchive.swift` |
| 图下方四个小统计卡（`StatMiniCard`） | `rt.power` `rt.voltage` `rt.amperage` `rt.temperature` `p.help_summary_power` `tip.voltage` `tip.amperage` `tip.temperature` | `currentPowerWatts` `voltage` `amperage` `temperatureCelsius` `tempColor` | `Views/RealtimeMonitorView.swift:233-264` | `Models/BatteryData.swift:53-55,60` |
| 系统剩余时间记录图（`RuntimeHistorySummaryCard`） | `p.remaining_trend` `p.no_history` | `samples` `points` `hovered` `selectedDate` `fallbackMinutes` `minutesRemaining` | `Views/DashboardTrendsPage.swift:52-114` | `Services/BatteryService.swift:15`（`runtimeSamples`）→ `Models/RuntimeSample.swift:7-9`；fallback `Models/BatteryData.swift:52` |
| 耗电应用列表（刷新 / 空态 / 加载态） | `proc.title` `proc.refresh` `proc.cpu_live` `proc.empty` `proc.loading` `proc.group_subtitle` `proc.group_count` | `processes` `hasSampled` `displayName` `cpuPercent` `memoryMB` `energyImpact` `processCount` `topChildName` | `Views/ProcessListView.swift:9-206` | `Services/ProcessMonitorService.swift:7`（`topProcesses`）→ `Models/ProcessInfo.swift:7-25` |
| 进程行展开后的 CPU 迷你趋势图（`CPUSparkline`） | `proc.cpu_trend` `tip.cpu` `proc.peak` `proc.avg` `proc.collecting` `p.live_10s` | `history` `peak` `avg` `isExpanded` | `Views/ProcessListView.swift:211-292` | `Models/ProcessInfo.swift:13`（`cpuHistory`） |
| 充电记录三档摘要 + 电量柱图 | `hist.overview_title` `hist.overview_subtitle` `hist.recovered_value` `hist.capacity_value` `hist.capacity_unavailable` | `selectedRange` `ChargeHistoryRangeSummary` `ChargeHistoryBucket` | `Views/HistoryChartView.swift#ChargingHistoryDashboard` | 复用 `MetricHelpTrendRange` 的 10×1 分钟、20×3 分钟、40×36 分钟封闭桶；充电桶带 `bolt.fill` → `feature:charging.history` |
| 正在充电实时卡 | `hist.active_title` `hist.active_since` `hist.active_duration` `hist.current_speed_value` `hist.source_measured` `hist.source_derived` | `activeChargingSession` `chargeSpeed` `ChargingSessionProgress` | `Views/HistoryChartView.swift#activeSessionCard` | 当前速度复用 `ChargeSpeedEstimate`；不写入完成列表 → `feature:charging.history` |
| 最近十次会话比较柱图（时长 / 容量） | `hist.comparison_title` `hist.metric_duration` `hist.metric_capacity` `hist.comparison_a11y` | `chartMetric` `chartSessions` `selectedChartDate` `hoveredSession` | `Views/HistoryChartView.swift#sessionComparisonCard` | hover 联动明细行；每根有效柱带 `bolt.fill` → `feature:charging.history` |
| 最近五十条充电明细 | `hist.records_title` `hist.table_date` `hist.table_range` `hist.average_speed` `hist.net_capacity` `hist.partial` | `sessions` `speedWindowMinutes` `ChargingSession` | `Views/HistoryChartView.swift#sessionListCard` | 倒序显示；5/10 分钟平均速度全局切换；缺容量显示破折号 → `feature:charging.history` |

### 实时监控图可选指标（`RealtimeMonitorView.MetricType`，`Views/RealtimeMonitorView.swift:12-34`）

数据源全部挂在 `RealtimeDataPoint`（`Models/BatteryData.swift`）。

| 成员 | 取值 | 颜色 | 单位 | Y 轴 key | tooltip key |
|---|---|---|---|---|---|
| `.voltage` | `point.voltage` (:196) | accentPurple | V | `rt.y_voltage` | `tip.voltage` |
| `.amperage` | `point.amperage` (:197) | chargingCyan | mA | `rt.y_amperage` | `tip.amperage` |
| `.power`（默认选中） | `point.power` (:198) | chargingBlue | W | `rt.y_power` | `p.help_summary_power` |
| `.temperature` | `point.temperature` (:199) | batteryYellow | ℃ | `rt.y_temperature` | `tip.temperature` |
| `.percent` | `Double(point.percent)` (:200) | batteryGreen | % | `rt.y_percent` | `tip.percent` |
| `.adapterRatedPower` | `point.adapterRatedPower`，缺失时 `adapterVoltage × adapterCurrent` | batteryYellow | W | 动态标题 | `p.help_summary_adapter_power` |
| `.adapterOutputPower` | `point.adapterOutputPower` | chargingCyan | W | 动态标题 | `p.help_summary_adapter_output_power` |
| `.chargingPower` | `point.chargingPower` | batteryGreen | W | 动态标题 | `p.help_summary_charging_power` |
| `.cycleCount` | `point.cycleCount` | accentPurple | 次 | 动态标题 | `p.help_summary_cycle_count` |
| `.health` | `point.healthPercent` | batteryGreen | % | 动态标题 | `p.help_summary_health` |

时间窗与问号面板共用 `MetricHelpTrendRange`：`.tenMinutes`（默认，1 分钟一桶，10 点）／`.oneHour`（3 分钟一桶，20 点）／`.twentyFourHours`（36 分钟一桶，40 点）。连续数值趋势只显示已封闭的固定均值桶，因此图表最快 1 分钟推进；短缺口最多拟合 2 桶/1 桶并标 `p.trend_fitted`，更长离线时段按 `segmentID` 断线。适配器额定功率帮助是例外：它用 `.stateChanges` 保留真实插拔/规格变化时刻并画阶梯线，不对 65 W、30 W 等离散规格求平均。

---

