# 取数、批量改动与验证成本

> 横切所有域的工作方法，不属于 `Docs/ui`、`Docs/feature`、`Docs/qa` 任何一片，因此不进 `SHARD_DIRS`。
> 每条都来自本仓库实测的浪费，带真实数字，方便判断值不值得照做。

## 1. 分析留在命令里，只 print 结论

跨进上下文的必须是结论，不是让模型去看的原始数据。筛选、聚合、比对、算差值全部在 `python3 -c` / `awk` 内完成。

实测反例：为了得出「折线末桶均值 917.5 稀释了刚到的 1835」这一个事实，打印了 1503 行历史点，约 11,600 token。正确写法是一行：

```bash
python3 -c "...; print(f'末桶均值={mean} 当前值={cur} 差={cur-mean}')"
```

推论：`for x in pts: print(...)` 几乎总是错的。只有需要人眼判断异常模式时才打印明细，且必须先切片。

## 2. 时序 JSON 只用切片，禁止按 `HH:MM:SS` 过滤

`realtime_history.json` 混多天样本（实测 1922 点跨数日）。按时间**字符串**比较会把每一天的该时段全部命中，这是上面那次 1503 行的直接原因。

```python
pts[-14:]                                  # 对
[x for x in pts if t(x['timestamp'])>='16:38:00']   # 错：跨天全中
```

需要时间范围就比较原始 `timestamp` 数值。

## 3. 同模式改 N 处：先数总数，再用锚点一次取全

**先数**。改动前一条命令确定 N，禁止靠「感觉都改了」：

```bash
rg -c 'MetricHelpTrend\(' BatteryMonitor/Views/DashboardHelp*.swift
```

实测代价：漏数这一步，趋势卡的 `currentValue` 只改了 4 处而实际有 17 处，遗漏的 13 处里就包含总览「当前功率」卡，用户第二次看到同一个 bug，又花一整轮修。**省 token 和保正确性在这里是同一件事。**

**再用锚点取全**。锚点是在所有目标位置都出现、非目标位置不出现、且不依赖行号的字符串：

```bash
rg -n -B 3 'waitingText: trendWaiting\(\)' <文件...>
```

一条命令 59 行，同时给出：17 处行号、每处前 3 行（够做 `Edit` 的 `old_string`）、哪些已经改过。替代了实际发生的 8 次 `sed` 定位、约 292 行。

选锚点的要点：**插入点在结构尾部时，锚点取尾部那一行**。用 `trend: MetricHelpTrend(`（构造开头）当锚点，还得再往下翻 10–15 行才到插入点，等于没省。

找锚点的方法：看一个已改好的样本，问「插入的内容紧邻什么不变的东西」。`rg -n -A 2 '已改字段名'` 一眼就能看出来。

附带收益：同一份输出能直接判断 `old_string` 要多长才唯一。实测 `baselineAtZero: false` + `waitingText:` 在 `Docs` 同一文件里重复 3 次，必须把各自的 `points:` 闭包一起带进 `old_string`，这从那 59 行里看得出来，不必逐个试错。

## 4. 定位符号用 `rg`，不猜行号区间

`rg -n '符号' -A N` 起步。只有要写 `Edit`、需要逐字原文时才 `Read`，且限定命中行 ±15 行。

实测反例：找 `data.amperage` 的赋值处读了 160 行（`rg -n 'data\.amperage =' -A 2` 足够）；找采样间隔读了 70 行没找到值，最后还是靠 `rg -n 'liveRefreshInterval'` 拿到。同一文件来回 `Read` 四段（`MetricHelpView.swift` 的 :100/:213/:488/:512）本可合成一条 alternation。

## 5. 写断言前先核 fixture 的实际值

一次完整 `mainmetrics` 要重编译主 App、重签名、跑 600+ 断言。写出必然失败的断言，代价远超几千 token 的读取。

实测反例：给温度卡加 `currentValue != nil` 断言时没核 fixture，而 `wholeMacInputData.temperatureCelsius` 是 `0`（`0℃` 是解析失败哨兵值，折线本身也用 `> 0` 滤掉），断言必然红。一条 `rg -n 'temperatureCelsius' QATests/TestKit/Sources/MainMetrics/main.swift` 就能提前发现。

## 6. 不要 `cd`，先确认 `pwd`

Bash 工具的工作目录在调用之间**持久**。一条 `cd BatteryMonitor/Views && rg ...` 会让后续所有相对路径命令都在错目录下执行。用绝对路径，或 `rg` 的路径参数。

实测反例：`cd` 之后 `Scripts/check-doc-maps.py` 报 not found，被误判成入口规则里那条「注入的 `rg` 遵守 `.gitignore` 所以看不见某些文件」的已知陷阱，实际只是走错了目录。**手上有现成解释框架时更要先验证 `pwd`**，这是入口规则的第一条。

## 7. subagent 按问题数控制，不按 token 数嘱咐

在 prompt 里写「控制在 1500 token 内」约束不住：实测三份报告都超到 2000–2500，且 subagent 内部为回答问题读的文件不可见但计费，很可能是报告本身的数倍。

有效做法：**派出前先数问题**。超过 4 个就说明骨架事实没取够——先用 2–3 条 `rg` 把「在哪个文件、哪个函数、有没有 exhaustive switch」取好写进任务描述，只把判断题留给它。

实测：一轮探索问了 15 个问题，真正决定实现的只有 6 个（渲染层位置、`trendCard` 全量重建、`domain` 硬裁剪、唯一 exhaustive switch、持久化 `try?` 会清空整份历史、拟合值放哪）；其余 9 个要么没用上，要么一条 `rg` 就有。

## 验证

本文件不在 `SHARD_DIRS` 内，`Scripts/check-doc-maps.py` 不检查它的体量与可达性，但改动后仍应跑一次确认没有连带破坏：

```bash
python3 Scripts/check-doc-maps.py
```
