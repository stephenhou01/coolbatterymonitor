> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 设置页（侧边栏第 5 项）

| 区域 | 文案 key | 动态变量 | 渲染位置 | 数据来源 |
|---|---|---|---|---|
| 页头 | `shell.settings` `shell.settings_subtitle` | — | `Views/DashboardSettingsPage.swift:11-14` | `Views/DashboardShellView.swift:12-20` |
| 外观模式设置行（只提供浅色/深色） | `shell.appearance` | `appearance.mode` `AppearanceMode.selectableCases` `mode.title` `mode.symbol` | `Views/DashboardSettingsPage.swift:15-17` | `Services/AppearanceSettings.swift:8,14,33,41,56,81` |
| 语言设置行 | `p.menu_language` `lang.system` | `localization.currentName/languages/isFollowingSystem/effectiveCode` | `Views/DashboardSettingsPage.swift:18-21` | `Services/Localization.swift`（`L10n.shared`） |
| 高级显示：系统字段名称开关（默认关闭） | `settings.system_field_names` `settings.system_field_names_note` | `systemFieldDisplay.showSystemFieldNames` | `Views/DashboardSettingsPage.swift` | `Services/SystemFieldDisplaySettings.swift` → `feature:settings.system-field-names` |
| 实时更新开关 | `shell.live_refresh` `p.live_10s` `p.live_paused` | `isLiveRefreshEnabled` `setLiveRefreshEnabled` | `Views/DashboardSettingsPage.swift:23-34`（`setLiveRefresh` 154-157） | `Services/BatteryService.swift` |
| 隐私说明条 | `shell.privacy_note` | —（静态文案，无数据源） | `Views/DashboardSettingsPage.swift:35-43` | — |
| 菜单栏面板指标勾选（顶部状态配置 + 动态趋势两组开关） | `menu.config.title` `menu.config.manage_in_dashboard` `shell.dynamic_trends` | `visibleMetrics` `visibleTrendMetrics` `MenuBarMetric.allCases` `MenuBarTrendMetric.allCases` `metric.title` `metric.symbol` `batteryData` `chargeSpeed` | `Views/DashboardSettingsPage.swift:52-137`（调用 22） | `Services/MenuBarSettings.swift:7,19,62,69,105-106,134,167` |

---

