> 属于 `UI-MAP.md` 的分片。回索引：[UI-MAP.md](../../UI-MAP.md)｜跨层链路：[FEATURE-MAP.md](../../FEATURE-MAP.md)

## 写新问号面板需要的结构

### `DashboardHelp` 的工具成员（不是面板，写新面板时会用到）

`Views/DashboardHelp.swift` —— `trendPoints` 读 `DashboardMetricSnapshot.trendRealtimeData`：有 10 秒原始点的区间优先原始点，较旧区间才用永久 3 分钟档案，避免同一批读数被重复加权。`Views/MetricHelpContent.swift` 的 `MetricHelpTrendRange` 对连续数值提供 10 分钟（默认，10 个 1 分钟桶）/1 小时（20 个 3 分钟桶）/24 小时（40 个 36 分钟桶），只显示已封闭桶；短缺口标为拟合，长缺口断线。帮助抽屉为每个点常驻显示按指标精度格式化的数值与单位，稳定/实测值不追加质量文字，预估与缺口拟合值统一追加 `E`，并在有 `E` 时于图下注明其代表预估值；10/20/40 点图用 Charts 自带滚动，两轴固定不动；X 轴给每个真实桶标一个时间并画竖向牵引线，末尾时间必须在；最高点标签向下、最低点向上且启用边界避让，悬停读数继续吸附真实桶。`.stateChanges` 则保留适配器事件时刻、在窗口起点补状态锚点且不做均值。`Services/BatteryService.swift` 每五分钟及正常退出时保存最近 24 小时原始点，同时把三分钟汇总按本地日期写入 `Application Support/BatteryMonitor/TelemetryHistory/YYYY-MM-DD.json`；历史日文件永久保留，界面只载入最近 24 小时。

### `MetricHelpContent` 结构（写新面板照这个形状）

稳定入口：`Views/MetricHelpContent.swift` 的 `MetricHelpContent`；纵向链路见 `feature:help.metric`。

- **必填**：`id`（面板唯一 ID，也是 drawer 刷新的比对键）、`title`、`summary`、`result`、`rawFields: [MetricRawField]`、`formula`、`substitution`（代入数字后的算式）、`source`
- **可选**：`readAt: MetricReadStamp?`（整卡共用读取时间）、`comparisonResults: [MetricHelpResult]`（并列对照，`runtime` 用了 3 个）、`adapterUsage: MetricAdapterUsage?`（当前充电器 + 规格阶梯 + 最近事件，仅 `adapterPower`）、`trend: MetricHelpTrend?`
- **配套**：`MetricHelpResult`、`MetricHelpTrend`（含 `.averaged` / `.stateChanges`）、`MetricHelpTrendPoint`、`MetricAdapterUsage`、`MetricAdapterHistoryEvent`

### 三个字段元数据类型各自负责什么

| 类型 | 位置 | 职责 |
|---|---|---|
| `MetricRawField` | `Views/MetricHelpModels.swift:72` | 一行底层字段：name/value/unit/explanation + `updateClass`（更新频率轴）+ `readAt`（本行独立时间，nil 回落卡片）+ `availability`（`.notProvidedOnAC` 等结构性无值）。`effectiveUpdateClass` 按名字把 `designcapacity` / `designcyclecount9c` / `packreserve` 自动降为 `.constant`；`localizedExplanation` 在 call site 没写说明时由 `MetricRawFieldExplanation.text(for:)`（`:114`，`p.raw_explain_*` 一整套）兜底。**`id` 故意不含 `readAt`**，避免每秒重建行、丢失文本选中 |
| `MetricReadStamp` | `Views/MetricHelpModels.swift:35` | 「读取时刻 + 来自哪只时钟」：`at`、`isGaugePublished`（电量计自己的 UpdateTime 还是我们的轮询）、`polledAt`、`interval`（观测到的电量计发布周期）。工厂 `.gauge(_:polledAt:interval:)` / `.ourRead(_:)`。**`==` 只比 `at` 和 `isGaugePublished`**，防止 `polledAt` 每次轮询都让下游"看起来变了" |
| `MetricFieldFreshness` | `Views/MetricHelpModels.swift:226` | 渲染字段下方那行「何时读取／多久刷新」。`gaugeRefreshSeconds = 60`；`text(for:cardReadAt:now:)` 按 `effectiveUpdateClass` 分支（`.untimed` 返回 nil、`.modelSpec`/`.constant` 静态措辞、`.eventDriven`/`.live` 给时间或倒计时）；`secondsUntilVisibleRefresh` 把电量计发布时刻投影到我们的轮询网格，让"0 秒"真的等于屏幕上数字会变。key：`p.field_read_at` `p.field_read_at_gauge` `p.field_read_at_gauge_due` `p.field_read_at_event` `p.field_read_at_unavailable` `p.field_spec_static` `p.field_constant` `p.field_age_seconds/minutes/hours` |

---


## 指标卡趋势折线硬规格（自 AGENTS.md 外迁）

- 指标卡 `?` 折线每点常驻“数值 + 单位”；稳定/实测不标质量，预估/短缺口拟合加 `E`，有 `E` 时图下注明其为预估。10/20/40 点横向滚动且标签不重叠。最高点标签向下、最低点向上并避让边界，不得裁切。悬停只吸附真实采样/封闭桶；精度和单位由 `MetricHelpTrend` 定义，View 不另写口径。电量帮助另将 `AppleRawCurrentCapacity` 与 `AppleRawMaxCapacity` 分成两张 mAh 趋势图。
- **X 轴逐桶标时 + 牵引线。** `trendXAxisTickDates` 给每个真实桶返回一个刻度，每个刻度同时画 `AxisGridLine`（`contrastOverlay(0.11)`）、`AxisTick` 和 8.5pt 等宽时间标签，`collisionResolution: .disabled` 保证不被静默隐藏，末尾时间必须在。等距桶序列全留；`.stateChanges` 是事件时刻不是网格，间距小于中位间距 55% 的刻度丢弃以免标签重叠。X 轴刻度必须与点画在同一映射上：用 `chartXScale(domain:)` 在两端各留 0.6 个中位间距，**不得**用 `chartXScale(range: .plotDimension(startPadding:endPadding:))`——range padding 只内缩 marks、不平移刻度标签，会让每个时间偏在自己点的右侧。
- **横向滚动只能用 Charts 自带的**：`chartScrollableAxes(.horizontal)` + `chartXVisibleDomain(length:)`（8.5 个中位间距；抽屉固定 470pt，y 轴槽后约 340pt 绘图区，8.5pt 等宽 `HH:mm` 宽 32pt，每桶窄于约 40pt 就开始碰撞）+ `chartScrollPosition(x:)`。**不得**用外层 `ScrollView` 包 `Chart` 再 `frame(width:)`：那样 y 轴刻度会随折线一起被滚出视口，八个桶就足以让图表失去标尺。滚动位置状态用 `Date?`，`nil` 表示跟随最新，新桶封闭时（`onChange(of: trend.points.last?.timestamp)`）复位为 `nil`，从而恢复旧的 trailing 锚点行为，同时不打断用户手动回看。
- 折线只画封闭桶均值，开放桶按设计排除，所以折线末点结构性落后当前值 1～2 分钟，且桶内均值会稀释桶中途才到的新读数（实测卡片 1,835 mA 对折线末点 918 mA，即 `(1835+0)/2`）。最新读数由 `MetricHelpTrend.currentValue` / `currentTimestamp` 承载，在 `Chart` 内、`ForEach` 外画成不参与桶 `series` 的菱形标记点，图下用 `p.help_current` 标明其为当前结果。它必须与卡片顶部 `latestText` 同源取数，必须纳入 `domain` 计算（`chartYScale` 是硬裁剪），且不得进入 `points`、悬停吸附集或 `trendXAxisTickDates`。末桶到菱形点之间只画一条 `series: Int.min`、无 annotation 的**虚线**短接（`currentLink`）：完全不连线会被读成图表断裂，实线则等于宣称当前值也是一个封闭桶均值——因此只能是虚线，且不得让它进入上述任一集合。`trendCard` 逐字段重建 `visibleTrend`，新增趋势字段必须在那里手工透传。
