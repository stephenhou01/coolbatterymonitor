> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 技术参数页（侧边栏第 2 项）

**界面可见标题与项目文件地图里的内部说法不是一套词**，下表用可见标题。

| 区域（界面可见标题） | 文案 key | 动态变量 | 渲染位置 | 数据来源 |
|---|---|---|---|---|
| 页头「技术参数」 | `shell.technical_subtitle` | `DashboardDestination.technical.title` `batteryData` `realtimeData` `runtimeSamples` | `Views/DashboardTechnicalPage.swift:14` | `Services/BatteryService.swift:12` |
| 还能用多久 | `p.remaining` `p.unplug_kicker` `p.src_note` `p.unplug_badge` `p.system_charge` `p.priority_health` `p.priority_power` `p.priority_temp` | `displayedRuntimeMinutes` `percent` `isOnAC` `healthPercent` `currentPowerWatts` `usualPowerWatts` `peakPowerWatts` `temperatureCelsius` `temperatureHistoryText` | `Views/RemainingTimeHeroSection.swift:5`（header 11） | `Models/DashboardMetricSnapshot.swift`（同名派生属性）→ `feature:runtime.comparison` |
| 公开基准 × 这台电脑 | `p.runtime_audit_tag` `p.runtime_audit_title` `p.audit_official` `p.audit_same_load` `p.audit_actual` `p.audit_cause` `p.audit_method` `p.audit_conditions` `p.audit_*` | `specification.designEnergyWh` `specification.officialWebHours` `specification.officialVideoHours` `currentFullEnergyWh` `remainingEnergyWh` `currentPowerWatts` `unplugEstimateMinutes` `detail.chipModel` `modelIdentifier` | `Views/RuntimeBenchmarkSection.swift:5`（header 22） | `Models/BatteryModelSpecification.swift` + `Models/DashboardMetricSnapshot.swift`（同名属性）→ `feature:runtime.benchmark` |
| 当前功耗与程序活动 | `p.power_center_title` `p.current_power_short` `p.window_average` `p.window_peak` `p.active_processes` `proc.col_cpu` `proc.cpu_machine` `proc.cpu_visible` `proc.cpu_system` `proc.cpu_system_note` `proc.cpu_scale_note` | `currentPowerWatts` `chartPoints` `peak` `average` `topProcesses` `systemCPU` `hasSampled` `detail.systemPowerWatts` `detail.systemLoad` | `Views/PowerCenterSection.swift:7`（header 39） | `Services/ProcessMonitorService.swift:7,14` `Models/BatteryData.swift:193` |
| 系统剩余时间记录 / 拔电后的预计续航 | `p.unplug_trend` `p.remaining_trend` `p.dual_head` `p.unplug_head` `p.chart_time` `p.chart_hours` `p.no_history` `p.learn_summary` `p.learn_*` | `chartSamples`（`persistedRuntimeSamples` + `sessionRuntimeSamples`）`unplugEstimateMinutes` `lastUpdated` `point.hours` `isForecast` | `Views/RemainingTimeHistorySection.swift:6`（header 39） | `Models/RuntimeSample.swift:6` `Services/BatteryService.swift:15` |
| 你买的容量去哪了 | `p.where_title` `p.eq_capacity_title` `p.eq_usage_title` `p.design_capacity` `p.current_max` `p.current_actual` `p.used_since_full` `p.capacity_gap` `p.seg_*` | `designCapacity` `fullChargeCapacity` `currentCapacity` `usedSinceFull` `longTermCapacityGap` `inaccessibleCapacity` `truePermanentLoss` `detail.qmax` | `Views/CapacityBreakdownSection.swift:5`（header 22） | `Models/DashboardMetricSnapshot.swift`（同名派生属性）`Models/BatteryHardwareDetail.swift`（`qmax`）→ `feature:capacity.breakdown` |
| 其余 4 项关键指标 | `p.spec_other_title` `p.spec_other_sub` `insight.factor.balance` `insight.factor.resistance` `insight.factor.cycles` `hw.m.pack_voltage` `p.spec_metric` `p.good_range` `p.spec_*` | `detail.cellVoltages` `detail.resistance` `detail.cycleCount` `voltageVolts` `voltageHistoryText` | `Views/MetricReferenceSection.swift:5`（header 75） | `Models/BatteryHardwareDetail.swift:44,166` `Models/DashboardMetricSnapshot.swift:315` |
| 判断电池是不是老化 / 剩余时间为什么会跳（两张说明卡） | `p.aging_judge_title` `p.aging_judge_lead` `p.aging_judge_body` `p.aging_proof` `p.time_jump_title` `p.time_jump_lead` `p.time_jump_body` `p.time_jump_proof` | `detail.cycleCount` `longTermCapacityGap` `detail.chargeDeficitPerCycle` | `Views/ConsumerExplanationSection.swift:5`（卡片 17、34） | `Models/BatteryHardwareDetail.swift:150,166` `Models/DashboardMetricSnapshot.swift:173` |
| 完整硬件参数与逐项解释 | `p.geek` `p.hw_intro_title` `p.hw_search` `p.range` `hw.field` `p.system_data_metric` `hw.value` `hw.unit` `hw.meaning` `hw.rel` `hw.column.*` `hw.group.*` | `totalCount` `visibleCount` `hardwareDetail.architecture` `group.metrics.count` `metric.field/value/unit/meaning/referenceRange/valueStars/reliability` `showSystemFieldNames`；关闭时字段列和搜索仅使用可见友好内容 | `Views/CompleteHardwareDetailView.swift:67`（titleBar 134、表头 230） | `Views/CompleteHardwareMetricCatalog.swift:6` + `Services/SystemFieldDisplaySettings.swift#SystemFieldPresentation` —— **74 个字段 / 9 组**，group 定义在 `562-570` |
| 所有系统数据 · 四层核验台 | 界面外壳：`p.system_data_title` `p.system_data_source` `p.system_data_available` `p.system_data_anomaly` `p.system_data_search` `p.system_data_field` `p.system_data_metric` `p.system_data_value` `p.system_data_value_level` `p.system_tab_meaningful` `p.system_source_*`<br>**表格内容（464 行 × 6 列）不写在视图里**，来自 catalog 每条 field 的 `groupKey`/`unitKey`/`meaningKey`/`noteKey`/`reliabilityKey`/`recommendationKey` → `system.catalog.group.*`(17) `system.catalog.unit.*`(21) `system.catalog.meaning.*`(46) `system.catalog.note.*`(51) `system.catalog.reliability.*`(3) `system.catalog.recommendation.*`(4)，共 142 个新 key；另复用 5 个现成 key `system.group.capacity` `system.group.fault` `system.group.power` `system.group.raw` `system.reliability.private`（distinct 合计 147） | `snapshot.fields` `snapshot.fields.count` `availableCount` `anomalyCount` `visibleCount` `searchText` `gaugeReadAt` `isLive` `showSystemFieldNames`；关闭时字段路径、来源标签、帮助标题和搜索域均使用当前可见内容 | `Views/SystemDataWorkbenchView.swift:21` | `BatteryMonitor/Resources/SystemFieldCatalog.json` `Models/SystemDataSnapshot.swift` `Services/SystemFieldDisplaySettings.swift#SystemFieldPresentation` `Services/BatteryService.swift` |

### 九个 section 的装配顺序（`Views/FinalDashboardView.swift`，`LazyVStack` 起于 30）

| # | Section | 行号 |
|---|---|---|
| 1 | `RemainingTimeHeroSection` | 31 |
| 2 | `RuntimeBenchmarkSection`（条件 `snapshot.specification != nil`） | 33-39 |
| 3 | `PowerCenterSection` | 41-51 |
| 4 | `RemainingTimeHistorySection` | 53-57 |
| 5 | `CapacityBreakdownSection` | 59 |
| 6 | `MetricReferenceSection` | 60 |
| 7 | `ConsumerExplanationSection` | 61 |
| 8 | `CompleteHardwareDetailView` | 62 |
| 9 | `SystemDataWorkbenchView` | 63-70 |

---

