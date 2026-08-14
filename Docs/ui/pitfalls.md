> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 已知不一致与陷阱

改到这些地方之前先看这一节。

| 问题 | 位置 | 说明 |
|---|---|---|
| `MenuBarPresentation` **不只服务菜单栏** | `Views/DashboardOverviewPage.swift:62` | 总览页电量大字和十六卡里的电池电量复用 `presentation.percentText`，系统充满时间复用本地化时长格式，充电功率复用 `DashboardMetricSnapshot` 的共享格式器；其余卡片按总览语境直接格式化。改 presentation 不等于全看板都会同步变化 |
| 趋势序列不经过 presentation | `Views/MenuBarDashboardView.swift:608-616` | presentation 只提供菜单栏标量出口，sparkline 直接读 `batteryService.realtimeData` / `runtimeSamples`，属结构性绕过 |
| 进程数据不经过 presentation | `Views/MenuBarDashboardView.swift:676` | `LNum("%.1f%% CPU", process.cpuPercent)` 直接取 `ProcessMonitorService` |
| 界面可见标题 ≠ 项目内部说法 | 技术参数页九个 section | 文件地图记的是"顶部剩余时间主卡""容量拆解"，界面上写的是"还能用多久""你买的容量去哪了"。**按界面文字搜项目内部说法可能搜不到**，用本文件 |
| `runtime` 有两个同名成员 | `Views/DashboardHelp.swift:169` vs `Views/DashboardHelp+Runtime.swift:5` | 一个是面板 `runtime(_ s:)`，一个是格式化工具 `runtime(minutes:)` |
| 四层核验台的搜索只匹配**当前可见内容** | `Views/SystemDataWorkbenchView.swift` | “显示系统字段名称”关闭时搜索域不含 `path`/`source` 或含底层标识的说明，只含值、当前语言的友好名称/说明、分组、单位和可靠性；开启时恢复原始字段路径与数据源搜索。catalog 中文原值仍只供 `isMeaningfulByDefault` 与 `SystemFieldValueConversion` 做令牌比对 |
| catalog 的中文原值**不是死数据，不许删** | `BatteryMonitor/Resources/SystemFieldCatalog.json` | `group`/`unit`/`meaning` 等中文原值同时是 zh-Hans 文案与上述两处令牌比对的输入。删掉原值只留 `*Key`，界面照常显示，但「默认有用」筛选和单位换算会静默失效。`Scripts/verify-release-app.sh` 有两条耦合守卫专防这件事 |

准确表述：**`MenuBarPresentation` 是菜单栏电池标量取值与格式化的唯一出口**（`percentText` `runtimeText` `healthText` `powerText` `temperatureText` `chargingPowerText` `chargeSpeedText` + `value(for:)` / `statusValue(for:)`）。总览页仅复用 `percentText` 和共享的充电功率格式器；趋势序列、进程数据和总览其余指标不经过它。

---

