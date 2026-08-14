> 属于 `FEATURE-MAP.md` 的分片。回索引：[FEATURE-MAP.md](../../FEATURE-MAP.md)｜界面反查：[UI-MAP.md](../../UI-MAP.md)

## 续航与历史

| Feature ID | UI 入口 | 权威计算 / 选择 | 采集、状态、持久化 | 复用消费者 | 本地化源 | 测试入口 |
|---|---|---|---|---|---|---|
| `feature:runtime.comparison` | `BatteryMonitor/Views/DashboardOverviewPage.swift#DashboardOverviewPage`；`BatteryMonitor/Views/RemainingTimeHeroSection.swift#RemainingTimeHeroSection` | `BatteryMonitor/Models/DashboardMetricSnapshot.swift#systemRuntimeMinutes`、`#stableRuntimeMinutes`、`#currentLoadRuntimeMinutes`、`#displayedRuntimeMinutes` | `BatteryMonitor/Services/BatteryService+Hardware.swift#parseHardwareDetail` 提供系统值与原始功率；`BatteryMonitor/Services/BatteryService.swift#realtimeData` 提供稳健窗口 | 总览、技术页、菜单栏、帮助抽屉、实时趋势 | `Localization/Sources/overview/runtime-comparison.json`；`technical/remaining-time.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift`；`QATests/TestKit/Sources/Snapshots/OverviewMetricSnapshotHarness.swift` |
| `feature:runtime.history` | `BatteryMonitor/Views/RemainingTimeHistorySection.swift#RemainingTimeHistorySection`；`BatteryMonitor/Views/DashboardTrendsPage.swift#DashboardTrendsPage` | `BatteryMonitor/Models/RuntimeSample.swift#isValid` 与 `#minimumSamplingInterval` | `BatteryMonitor/Services/BatteryService.swift#runtimeSamples`、`#saveRuntimeHistoryIfNeeded` | 技术页历史图、趋势页汇总、续航帮助 | `Localization/Sources/technical/runtime-history.json`；`trends/realtime-monitor.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |
| `feature:runtime.benchmark` | `BatteryMonitor/Views/RuntimeBenchmarkSection.swift#RuntimeBenchmarkSection` | `BatteryMonitor/Models/BatteryModelSpecification.swift#BatteryModelSpecification` | 当前机型和电池快照来自 `BatteryService` | 技术页、续航帮助 | `Localization/Sources/technical/runtime-benchmark.json`；`shared/help.json` | `QATests/TestKit/Sources/MainMetrics/main.swift` |

