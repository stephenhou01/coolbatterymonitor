# BatteryMonitor 纵向功能链地图

**用途**：已知“界面上看到的功能”或准备修改一个数字/交互时，用稳定的 `feature:<id>` 一次找到 UI、算法权威、采集/状态、复用消费者、本地化源和测试入口。

只读当前任务命中的一行，再打开其中列出的具体文件；不要默认通读全部地图。已知界面区域先查 `UI-MAP.md`，已知文件职责先查 `CODE-MAP.md`。

## 阅读约定

- `文件#符号` 是稳定锚点，不依赖会漂移的行号；用 `rg -n '符号' 文件` 精确定位。
- **权威计算**只能有一个。View 可以选择和格式化，不能复制业务公式。
- **复用消费者**用于判断修改影响面；动权威计算前至少检查这一列。
- **本地化源**是 `Localization/Sources/` 下的编辑范围，生成包不得直接修改。
- 表中测试只列最接近的入口；完整运行、安全和签名规则只见 `QA-RUNBOOK.md`。

## 分片路由

**认准 Feature ID，只打开一片。** 分片在 `Docs/feature/`，每片 ≤ 3k token。
不确定 ID 在哪片：`grep -rn "feature:charging.speed" Docs/feature/`

| 分片 | 覆盖的 Feature ID |
|---|---|
| `Docs/feature/runtime.md` | `feature:runtime.comparison` `feature:runtime.history` `feature:runtime.benchmark` |
| `Docs/feature/power.md` | `feature:power.current` `feature:power.adapter-rating` `feature:power.adapter-output` `feature:power.battery-charging` `feature:charging.speed` `feature:charging.history` `feature:power.flow` |
| `Docs/feature/capacity.md` | `feature:capacity.health` `feature:capacity.state-of-charge` `feature:capacity.discharge-rate` `feature:power.system-load-average` `feature:capacity.breakdown` `feature:hardware.catalog` |
| `Docs/feature/diagnostics.md` | `feature:process.load-context` `feature:diagnostics.insights` `feature:system.workbench` `feature:telemetry.history` |
| `Docs/feature/shell-l10n.md` | `feature:menu.metrics` `feature:overview.metric-order` `feature:settings.system-field-names` `feature:help.metric` `feature:localization.runtime` |

充电链路的产品口径（连接判据、epoch、置信度、Benchmark 门槛）见 `Docs/feature/power.md` 末尾的「已确认的充电链路产品规则」。

## 修改顺序

1. 在 `UI-MAP.md` 找到界面区域及 `feature:<id>`。
2. 只打开命中的分片并只读命中行，先打开“权威计算 / 选择”，再按需要打开上游状态和 UI。
3. 修改前检查“复用消费者”；同一公式不得在另一个 View 或 Presentation 重新实现。
4. 用户可见文案先读 `LOCALIZATION.md` 速查五条与命中的 `Docs/l10n/` 分片，先查 key/译文再改源文件。
5. 按“测试入口”选择最小验证；运行 App 前读 `QA-RUNBOOK.md` 速查十条与命中的 `Docs/qa/` 分片。

## 维护约定

- 新增跨层功能时使用小写点分 ID，例如 `feature:charging.efficiency`；ID 一旦被 `UI-MAP.md` 引用就不要随意改名。
- 权威算法、上游状态、复用消费者或测试入口变化时更新对应一行；不要加入精确行号。
- `UI-MAP.md` 及其 `Docs/ui/` 分片只保存界面区域和 Feature ID，不复制本表的纵向链路。新增 Feature ID 时必须同时写进对应 `Docs/feature/` 分片和顶层分片路由表。
- 修改地图后运行 `python3 Scripts/check-doc-maps.py`。
