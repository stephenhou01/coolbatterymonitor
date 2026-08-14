# BatteryMonitor 界面地图

**用途**：从「界面上看到的东西」反查代码。改 UI 前先查这里，不要派 agent 满项目找。

本文件不定义项目协作规则，只管一件事：**页面 → 区域 → 文案 key + 动态变量 → 渲染文件 + 数据来源**。跨层算法、状态、复用消费者和测试链路由 `FEATURE-MAP.md` 负责。

## 五种查法

| 你手上有什么 | 怎么查 |
|---|---|
| 任意语言的一句界面文案 | `python3 Localization/build-language-packs.py lookup-text "Stable estimate"` → 拿到 key、源文件和使用处 |
| 界面上的一块东西（"续航时间对照"） | `grep -rn "续航时间对照" UI-MAP.md Docs/ui/` → 拿到该区域全部 key、变量、渲染位置、数据来源 |
| 一个 key | `python3 Localization/build-language-packs.py find p.runtime_stable_label` → 拿到归属、译文和使用处；再 grep 本文件看区域 |
| 一个变量名 | `grep -rn "stableRuntimeMinutes" UI-MAP.md Docs/ui/` → 拿到它被哪些界面显示（改算法前先看会影响谁） |
| 一个跨层功能 | `grep "feature:runtime.comparison" FEATURE-MAP.md` → 拿到 UI、canonical owner、上游状态、复用、本地化和测试 |

**路径省略前缀** `BatteryMonitor/`（例：`Views/DashboardOverviewPage.swift`）。表内行号只作近似导航，稳定锚点是区域名、key、变量、文件和符号；定位后用 `rg -n` 确认。界面结构变动后必须回来更新。

查询 key 的页面归属、权威源文件和字面引用：

```bash
python3 Localization/build-language-packs.py find KEY
```

## 跨层功能入口

只在任务命中时打开 `FEATURE-MAP.md` 对应 ID：

| 界面概念 | Feature ID |
|---|---|
| 三套续航对照 | `feature:runtime.comparison` |
| 系统续航 / 拔电预测历史 | `feature:runtime.history` |
| 公开续航基准 | `feature:runtime.benchmark` |
| 当前整机功率 | `feature:power.current` |
| 协商上限 / 插拔与规格历史 | `feature:power.adapter-rating` |
| 电脑实时输入功率 | `feature:power.adapter-output` |
| 电池充电功率 | `feature:power.battery-charging` |
| 充电速度 | `feature:charging.speed` |
| 充电记录看板与会话状态机 | `feature:charging.history` |
| 能量流向 | `feature:power.flow` |
| 健康度口径 | `feature:capacity.health` |
| 容量拆解 | `feature:capacity.breakdown` |
| 完整硬件字段 | `feature:hardware.catalog` |
| 进程负载上下文 | `feature:process.load-context` |
| 四类洞察 | `feature:diagnostics.insights` |
| 四层系统核验台 | `feature:system.workbench` |
| 24 小时遥测历史 | `feature:telemetry.history` |
| 菜单栏指标 | `feature:menu.metrics` |
| 指标问号面板 | `feature:help.metric` |
| 运行时本地化 | `feature:localization.runtime` |

---
## 页面分片路由

**只打开命中的一片，不要通读。** 分片都在 `Docs/ui/`，每片 ≤ 3k token。

| 界面位置（可见名） | 分片 | 片内小节 |
|---|---|---|
| 总览页（侧边栏第 1 项） | `Docs/ui/overview.md` | 五列卡片 / 电池三组 / 充电器组 / 同组拖拽 |
| 技术参数页（第 2 项） | `Docs/ui/technical.md` | 九个 section 装配顺序（`FinalDashboardView`） |
| 趋势页（第 3 项） | `Docs/ui/trends.md` | 实时监控图可选指标（`RealtimeMonitorView.MetricType`） |
| 诊断页（第 4 项） | `Docs/ui/diagnostics.md` | 洞察卡 / 系统核验 |
| 设置页（第 5 项） | `Docs/ui/settings.md` | 外观与菜单栏偏好 |
| 窗口外壳 / 侧边栏 | `Docs/ui/shell.md` | 窗口壳层结构 |
| 菜单栏（状态项 + 弹出面板） | `Docs/ui/menubar.md` | `MenuBarMetric` / `MenuBarTrendMetric` 全部成员 |
| 问号帮助面板（横跨多页） | `Docs/ui/help.md` | `enum DashboardHelp` 各面板与触发点 |
| **写**新问号面板 | `Docs/ui/help-authoring.md` | `MetricHelpContent` 结构 / 三个字段元数据类型 |
| 遇到反常、口径不一致 | `Docs/ui/pitfalls.md` | 已知不一致与陷阱 |

## 维护约定

- **界面结构变了就回来改这张表**，否则它比没有更糟。
- 新增区域时按现有列顺序补一行：区域 / 文案 key / 动态变量 / 渲染位置 / 数据来源。**区域名用界面上的可见文字**，不用内部说法——这张表的用途就是从看到的东西反查代码。
- 补完 key 之后跑一次存在性校验（见顶部命令），不要把不存在的 key 写进来。
- 行号会随改动漂移。**只有区域名、key 名、变量名是稳定的锚点**；行号当近似值用，定位后靠 grep 符号确认。
- 新增或改名跨层 Feature ID 时同步更新 `FEATURE-MAP.md`，并运行 `python3 Scripts/check-doc-maps.py`。
