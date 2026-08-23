# 唯一固定 UserTest 与自动化生命周期

> 分片属于 `QA-RUNBOOK.md`，硬边界见该文件「硬边界速查」。

## 全局安全边界

速查第 3–7 条即全部执行期安全边界，此处只补充命名与目录细节：

- 测试 App、Bundle ID 和可执行文件必须使用稳定、能体现 BatteryMonitor 与测试用途的名称；禁止 `T.app`、单字母程序和随机名称。
- 禁止把可执行产物放进 `.build/` 或项目内其他隐藏目录。
- `spctl` 返回非预期错误，或路径、Bundle ID、Team ID、签名身份任一不匹配时必须停止，不得「修回去」后继续。

## 唯一固定 UserTest：所有测试共用

整个项目只允许存在一个测试 App：

```text
QATests/Run/UserTest/BatteryMonitor-UserTest.app
显示名 / Bundle Name: BatteryMonitor-UserTest
Bundle ID: com.stephen.BatteryMonitor-UserTest
主可执行文件: Contents/MacOS/BatteryMonitor-UserTest
```

主 App 编译、自动化测试与交互验收全部复用这个固定 App。不得创建时间戳测试 App
或其他第二测试 App。每次从正式构建复制后，构建脚本必须立即重写上述三项身份，并把
十种 `.lproj/InfoPlist.strings` 的 `CFBundleDisplayName` / `CFBundleName` 全部固定为
`BatteryMonitor-UserTest`；不得继承正式 App 的本地化名称。

构建脚本完成上述固定身份后，`Info.plist` 与其中的 `CFBundleExecutable` 就是整个
自动化生命周期的不可变基线。测试前、自动化程序存在时、执行前后及清理后都必须
保持 `CFBundleExecutable=BatteryMonitor-UserTest`；禁止任何测试脚本用 `plutil`、
`PlistBuddy` 或其他方式临时切换、删除或重建 Bundle 入口。

### 自动化测试入口

唯一运行型测试命令：

```bash
./QATests/TestKit/Scripts/run-test-app.sh all
```

可把 `all` 换成 `icon`、`mainmetrics`、`history`、`l10n`、`snapshot` 或 `snapshot-menubar`。

`all` 只包含四个断言型阶段：`icon`、`mainmetrics`、`history`、`l10n`。**`snapshot` 与
`snapshot-menubar` 不在 `all` 内**，因为它们是产物生成型阶段（写 PNG 供人工比对），需要时
单独运行；脚本收尾会打印实际执行的阶段名，不得把 `all` 通过表述为快照阶段也已通过。

`snapshot` 使用当前生产视图与固定充电 fixture，把可再生画面写入 `QATests/Run/Snapshots/`：
`charging-momentum-dark.png` 是总览页，`help-trend-dark.png` 是第 13 号问号面板（瞬时电池电流）
的帮助抽屉。后者存在的理由是折线里「圆点、数值标签、X 轴刻度、竖向牵引线」必须互相对齐，
而断言只能验刻度集合、验不了像素；harness 的 adapter fixture 因此按 20 秒间隔铺满十一分钟，
保证默认 10 分钟档能画出接近满宽的桶数，两分钟的 fixture 永远暴露不出拥挤与错位。
`snapshot-menubar` 用同一目录输出 `menubar-dark.png`。两个 harness 都是 `@main`，不能编进
同一个二进制，所以必须是两个阶段；新增快照 harness 时照此加独立阶段，不要让 harness 文件
留在仓库里却没有任何阶段编译它。

`history` 使用当前生产
`PowerAssessmentResolver` 逐帧回放本机 `QATests/Run/Telemetry/` 内保留的历史原始数据，
报告写入 `QATests/Run/Telemetry/PowerMeasurementBacktest/`；原始数据缺失时应如实失败，
不把历史数据复制进公开 TestKit。`history` 不读取语言包，因此不重复执行本地化门禁；
`all`、`icon`、`mainmetrics` 和 `l10n` 仍在执行前检查本地化。

以下环境变量只控制成本与调用约定，不改变任何断言强度：

- `BATTERYMONITOR_REUSE_USER_TEST=1`：复用现有固定 UserTest，把主 App 构建降级为只读预检。
  只验证 TestKit 自身逻辑、或固定 App 刚由本次流程更新过时使用；改了 App 源码后不要用它，
  否则测的是旧包。`Scripts/verify-release-app.sh` 的三个运行型阶段都走这条通道。
- `BATTERYMONITOR_TEST_VERBOSE=1`：把编译与运行日志同时打到终端。默认只落盘到
  `QATests/Run/UserTest/AutomationLogs/<阶段>.log` 与 `<阶段>-build.log`，失败时自动回放
  尾部 40 行并给出日志路径。报告结果时引用当次日志文件，不靠终端回滚。
- `BATTERYMONITOR_L10N_GATE_DONE=1`：跳过本阶段的本地化门禁。**只允许在同一次流程里已经
  执行过该门禁的编排脚本内部设置**（目前只有 `Scripts/verify-release-app.sh`，它在自己开头
  跑过一次；此前一次发布验证会重复跑 4 次）。手工运行阶段时不要设置：门禁是本地化改动的
  静态防线。
- `BATTERYMONITOR_AUTOMATION_LOCK_HELD=1`：调用方声明已持有 UserTest 独占锁，供
  `run-test-app.sh` 调用 `build-user-test.sh` 时传递，避免自锁。锁目录不存在时直接失败，
  不允许用它绕过锁。

每个阶段必须：

1. 先取得 UserTest 独占锁；主 App 构建、替换和自动化程序同一时间只允许一个，冲突时停止而不是并发覆盖。锁目录记录持有者 PID：持有者仍存活时必须失败退出，只有持有者进程确实不存在（强杀、掉电、上次收尾未能移除）时才按残留接管，不得无条件删锁；
2. 正常关闭固定 UserTest 与旧自动化程序；
3. 保持固定 App 包完全不变，把该阶段新编译的自动化程序写到 `QATests/Run/UserTest/Automation/BatteryMonitor-UserTest`；它与主程序同名但位于 App 外，绝不能成为 `CFBundleExecutable`；
4. 自动化程序单独签名，并核对 App 固定路径、显示名、Bundle Name、Bundle ID、`CFBundleExecutable`、十种 `InfoPlist.strings`、主程序哈希、App CDHash、Team ID 及 `Info.plist` 基线哈希。完整核对在基线锁定与收尾各执行一次；两者之间的高频检查点比对基线指纹（`Info.plist` 哈希、主程序哈希、`Contents/MacOS` 全目录指纹、App CDHash、十种 `InfoPlist.strings` 合并指纹），覆盖同样的漂移面，但不重复逐项 `plutil`。`Contents/MacOS` 必须整目录入基线：Debug 下主程序只是 stub，真正 40MB 量级的 dylib 只哈希主程序覆盖不到，而 `codesign -dv` 读的是签名中存储的 CDHash，换掉包内 dylib 并不会改变它。完整核对与高频检查点的检测面必须一致，不得让收尾比阶段间更弱；
5. 依次执行 `codesign` 与 `spctl`；
6. 运行阶段测试；
7. 无论成功、失败、中断或脚本退出，都关闭并逐项移除 App 外的自动化程序与该阶段写入的 fixture 覆盖（含 l10n 的外部语言包），再确认 App 签名及全部身份基线未变并释放锁。停止进程失败时更要移除产物，不得因停不掉就跳过清理。

自动化不得覆盖 `Contents/MacOS/BatteryMonitor-UserTest`，也不得读取或改写真实用户数据。
App 外的同名自动化程序使用有效 Apple Development 签名和隔离 HOME，但不继承主 App Entitlements；
它只能通过自身明确路径直接执行，不能通过 `open` 或 Bundle 入口启动。清理后必须
验证 UserTest 原签名仍然有效；测试前、中、后任一固定身份
断言失败都必须立即停止，不能尝试把未知入口“修回去”后继续测试。

