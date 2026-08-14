> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 窗口外壳

| 区域 | 文案 key | 动态变量 | 渲染位置 | 数据来源 |
|---|---|---|---|---|
| 侧边栏 `DashboardSidebar`（`DashboardDestination` 五成员 overview/technical/trends/diagnostics/settings） | `shell.overview` `shell.technical` `shell.trends` `shell.diagnostics` `shell.settings` `app.title` `shell.sidebar_subtitle` `shell.local_only` | `selection` `destination.title` `destination.symbol` `DashboardDestination.allCases` | `Views/DashboardShellView.swift:33-116`（枚举与标题 3-31） | `Views/ContentView.swift:4-11,26-29`（`DashboardNavigation.shared.destination`） |
| 页头组件 `DashboardPageHeader`（title/subtitle/trailing） | — | `title` `subtitle` `trailing` | `Views/DashboardShellView.swift:118-143` | 调用方传入 |
| 外观选择器 `AppearanceModePicker`（浅色/深色两段式，`showLabels` 控文字） | — | `appearance.mode` `AppearanceMode.selectableCases` `mode.title` `mode.symbol` `showLabels` | `Views/DashboardShellView.swift:145-184` | `Services/AppearanceSettings.swift:8,14,33,41,56,81` |
| 语言选择器 `LanguageSelectionMenu`（fullWidth / iconOnly 两形态） | `lang.system` `p.menu_language` | `localization.languages/currentName/isFollowingSystem/effectiveCode` | `Views/DashboardShellView.swift:186-241` | `Services/Localization.swift`（`L10n.shared`，取用点 `:191`） |
| 窗口内容路由 `ContentView`（侧边栏 + 分页 + `MetricHelpDrawer` 抽屉 + 外观桥接） | — | `navigation.destination` `selectedMetricHelp` `appeared` `appearance.mode` `batteryData.lastUpdated` `topProcesses` | `Views/ContentView.swift:13-82` | `Views/ContentView.swift:4-11`（`DashboardNavigation`） |

---

