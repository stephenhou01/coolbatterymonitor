> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 菜单栏（状态项 + 弹出面板）

| 区域 | 文案 key | 动态变量 | 渲染位置 | 数据来源 |
|---|---|---|---|---|
| 状态项 label `MenuBarStatusLabel` | —（纯格式化，文案来自 `metric.title` / `timeTitle`） | `percentText` `secondaryMetric` `statusValue` `chargeSpeed` `localization.effectiveCode`（切换语言时重建状态项文字） | `Views/MenuBarStatusItem.swift:3-21` | `Views/MenuBarPresentation.swift:99-129`；`Services/Localization.swift` |
| 状态项时间标题 / 来源说明（`timeTitle` `sourceText`） | `p.menu_unplug` `p.menu_time` `p.menu_direct` `p.menu_forecast` `p.menu_waiting` `p.menu_unplug_short` | `isForecast` `runtimeMinutes` `isOnAC` `unplugEstimateMinutes` `timeRemainingMinutes` | `Views/MenuBarDashboardView.swift:158` | `Views/MenuBarPresentation.swift:33-46` |
| 顶部状态栏配置卡 `MenuBarTopStatusConfigurationView` | `menu.config.second_metric` `menu.config.status_hint` `menu.config.metric_choice` | `secondaryMetric` `choicePreviewText` `compact` | `Views/MenuBarStatusItem.swift:19-141` | `Services/MenuBarSettings.swift:104-132` |
| 面板头部 + 电量条 + 底部入口 | `app.title` `p.menu_close` `p.menu_quit` `p.system_charge` `p.menu_open` `p.menu_settings` `p.refresh_now` `p.pause_refresh` | `percentText` `chargeFraction` `sourceText` `isLiveRefreshEnabled` | `Views/MenuBarDashboardView.swift:128-252,683-741` | `Views/MenuBarPresentation.swift:25-54` |
| 弹出面板指标行 `metricValueRow` | `menu.config.title` `menu.config.empty` `menu.metric.runtime` `menu.metric.power` `menu.metric.temperature` `menu.metric.cycles` `menu.metric.health` `menu.metric.current` `menu.metric.charge_power` `menu.metric.charge_speed` | `visibleMetrics` `metric.icon` `presentation.title(for:)` `presentation.value(for:)` | `Views/MenuBarDashboardView.swift:254-368` | `Views/MenuBarPresentation.swift:83-98` |
| 趋势区 `trendSection` / `trendRow` / `MenuSparkline` | `shell.dynamic_trends` `shell.last_minutes` `menu.config.restore_defaults` `shell.instant_power` `p.menu_time` `shell.current` `menu.config.drag_to_reorder` | `visibleTrendMetrics` `trendValues` `trendValue` `trendColor` `realtimeData` `runtimeSamples` | `Views/MenuBarDashboardView.swift:456-601,818-850` | `Views/MenuBarDashboardView.swift:608-626` + `Services/BatteryService.swift:10,15` |
| 进程区 `processSection` | `shell.top_processes` `shell.cpu_context` `menu.process.none` `p.process_collecting` | `topProcesses` `hasSampled` `displayName` `cpuPercent` `energyImpact` | `Views/MenuBarDashboardView.swift:638-686,781-820` | `Views/MenuBarDashboardView.swift:668-676`（直连 `ProcessMonitorService`） |
| 指标编辑（自定义 / 隐藏 / 添加更多） | `menu.config.customize` `menu.config.hide` `menu.config.add_more` `menu.config.manage_in_dashboard` `menu.config.empty` | `isCustomizing` `setVisible` `setTrendVisible` `showMetricSettings` | `Views/MenuBarDashboardView.swift:261-299,318-334,414-441` | `Services/MenuBarSettings.swift:134-176,201-207` |
| 拖拽排序（指标行 + 趋势行手势） | `menu.config.drag_to_reorder` | `draggedMetric` `dragOriginIndex` `draggedTrendMetric` `trendDragOriginIndex` `customizableMetricRowHeight`(44) | `Views/MenuBarDashboardView.swift:335-350,374-412,532-547,568-601` | `Services/MenuBarSettings.swift:145-165,178-190` |

### `MenuBarMetric` 全部成员（`Services/MenuBarSettings.swift:7-57`）

| 成员 | 文案 key | 取值来源 | 格式化位置 |
|---|---|---|---|
| `runtime` | `menu.metric.runtime`（标题被 `presentation.title(for:)` 覆盖为 `p.menu_time` / `p.menu_unplug`） | `timeRemainingMinutes`（放电）／ `unplugEstimateMinutes`（AC，`Models/BatteryData.swift:109`） | `MenuBarPresentation.durationText` `:138`；状态项前缀 `p.menu_unplug_short` `:105` |
| `power` | `menu.metric.power` | `currentPowerWatts`（`Models/BatteryData.swift:55`） | `powerText` `:57` ／ 状态项 `LNum("%.1fW")` `:109` |
| `temperature` | `menu.metric.temperature` | `temperatureCelsius`（`Models/BatteryData.swift:60`） | `temperatureText` `:58` ／ `:111` |
| `cycles` | `menu.metric.cycles` | `cycleCount`（`Models/BatteryData.swift:57`） | `cycleCount.formatted()` `:92` ／ `"\(cycleCount)×"` `:113` |
| `health` | `menu.metric.health` | `systemHealthPercent ?? maxCapacityPercent`（`Models/BatteryData.swift:78` / `:58`） | `healthPercent` + `healthText` `:52-56` ／ `:115` |
| `current` | `menu.metric.current` | `amperage`（mA，`Models/BatteryData.swift:53`） | `LNum("%.2f A", amperage/1000)` `:94` ／ `:117` |
| `chargingPower` | `menu.metric.charge_power` | `DashboardMetricSnapshot(data:realtimeData:[])`（`MenuBarPresentation.swift:63-65`） | `DashboardMetricSnapshot.chargingPowerText` `Models/DashboardMetricSnapshot.swift:133` ／ `chargingPowerCompactText` `:140` |
| `chargeSpeed` | `menu.metric.charge_speed` | `BatteryService.chargeSpeed`（`Services/BatteryService.swift:24`）经 `ChargeSpeedEstimate.gainPercent(overMinutes:)`（`Models/ChargeSpeedEstimate.swift:69`） | `chargeSpeedText(separator:)` `:74-81`；horizons 5/10 分钟定义在 `:70` |

### `MenuBarTrendMetric` 全部成员（`Services/MenuBarSettings.swift:62-87`）

| 成员 | 文案 key | sparkline 序列 | 右侧数值 |
|---|---|---|---|
| `power` | `shell.instant_power` | `realtimeData.suffix(32).map(\.power)` | `presentation.powerText`（`MenuBarDashboardView.swift:606` / `:617`） |
| `runtime` | `p.menu_time` | `runtimeSamples.suffix(32).map(\.minutesRemaining)` | `presentation.runtimeText`（`:608` / `:619`） |
| `current` | `shell.current` | `realtimeData.suffix(32).map(\.amperage)` | **本地** `LNum("%.2f A", Double(data.amperage)/1000)`（`:610` / `:621`） |

---

