# QA 目录与本机配置

> 分片属于 `QA-RUNBOOK.md`，硬边界见该文件「硬边界速查」。

## 三层目录与权威关系

`QATests/` 分成三个用途明确的区域：

- `QATests/TestKit/` 受 Git 跟踪，保存测试入口、测试源码、稳定 fixture、公开配置示例和自动化脚本，是可复现测试定义的唯一权威。
- `QATests/Run/` 被 Git 忽略，只保存固定路径测试 App、DerivedData、隔离 HOME、日志和本次运行产物。这一层可再生，但仍禁止递归删除。
- `QATests/Personal/` 被 Git 忽略且**不可默认删除**，保存维护者签名配置、真实设备证据、归档、截图和翻译审计历史。

自动化程序必须直接编译当前 `BatteryMonitor/` 生产源码。TestKit 可以提供入口、harness、mock 和 fixture，但不得保存一份修改过的生产代码并把它当成正式 App 的验证结果。

## 本机配置

维护者把：

```text
QATests/TestKit/Config/QAConfig.example.plist
```

复制为：

```text
QATests/Personal/Config/QAConfig.local.plist
```

再填写预期项目根目录、Team ID 和 Apple Development 签名身份。该本机文件是具体路径与签名值的唯一权威：不得暂存、提交、写进公开 Markdown，脚本也不得硬编码它的值。

没有本机配置的公开仓库检出，只允许使用 `CODE_SIGNING_ALLOWED=NO` 做纯编译检查，并必须报告：**仅编译，未生成固定 UserTest、未签名、未运行验收。**


## 清理与不可再生材料

`QATests/Run/` 逻辑上可再生，但删除仍受速查第 8 条约束；优先使用可恢复方式（移入废纸篓而非删除）。

`QATests/Personal/` 绝不能作为缓存整体清理。尤其保留：

- `Evidence/Telemetry/` 中支撑 `PowerFlow.swift`、电量计节拍与适配器口径的原始采样；
- `Release/Archives/*.xcarchive` 与对应 dSYM；
- `Release/Screenshots/`；
- `Evidence/TranslationAudit/` 的审计工具、keep registry、catalog 映射和旧源证据。

同版本号可能存在不同二进制。判断 archive 是否真正上传，优先核对其中的
`Submissions/<UUID>`；Xcode 命令行上传可能不写该目录，此时必须保留对应的
`.xcdistributionlogs`，并同时确认 build upload ID、服务端无错误状态、
`Upload State: PROCESSING`（或后续完成状态）以及 Xcode 的 `Upload succeeded` 回执。

