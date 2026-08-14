# BatteryMonitor QA 操作手册

> **唯一现行 QA 文档。** 任何编译主 App、运行测试、启动验收、生成 QA 截图或执行发布验证之前，必须完整阅读本文件。其他审查报告只能作为历史证据，不能定义当前命令或安全边界。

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

## 全局安全边界

- 新编译的测试 App、二进制、DerivedData、日志、截图和 QA 产物只能进入固定、可见的 `QATests/Run/`。
- 禁止把可执行产物放进 `.build/`、其他隐藏目录、`/tmp`、`/private/var/folders`、`mktemp` 随机目录或下载目录。
- 测试 App、Bundle ID 和可执行文件必须使用稳定、能体现 BatteryMonitor 与测试用途的名称；禁止 `T.app`、单字母程序和随机名称。
- macOS 测试 App 或二进制必须使用配置指定的有效 Apple Development 身份；禁止执行未签名或 ad-hoc 签名产物。
- 每次执行前必须先通过 `codesign --verify --deep --strict`，并独立记录 `spctl --assess --type execute --verbose=4`。
- 固定开发构建未公证时，`spctl rejected` 可以记录后继续；`codesign` 失败、`spctl` 返回非预期错误，或路径、Bundle ID、Team ID、签名身份不匹配时必须停止。
- 云壳或其他安全软件实际弹窗或阻断时，不得自动点击、模拟点击、关闭软件、移除安全属性或绕过防护。
- 自动化脚本不得读取或改写用户真实的 `Application Support/BatteryMonitor` 数据，只能使用 `QATests/Run/` 下的隔离 HOME。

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

可把 `all` 换成 `icon`、`mainmetrics`、`history`、`l10n` 或 `snapshot`。`snapshot`
使用当前生产视图与固定充电 fixture，把可再生画面写入 `QATests/Run/Snapshots/`；
`history` 使用当前生产
`PowerAssessmentResolver` 逐帧回放本机 `QATests/Run/Telemetry/` 内保留的历史原始数据，
报告写入 `QATests/Run/Telemetry/PowerMeasurementBacktest/`；原始数据缺失时应如实失败，
不把历史数据复制进公开 TestKit。`history` 不读取语言包，因此不重复执行本地化门禁；
`all`、`icon`、`mainmetrics` 和 `l10n` 仍在执行前检查本地化。

每个阶段必须：

1. 先取得 UserTest 独占锁；主 App 构建、替换和自动化程序同一时间只允许一个，冲突时停止而不是并发覆盖；
2. 正常关闭固定 UserTest 与旧自动化程序；
3. 保持固定 App 包完全不变，把该阶段新编译的自动化程序写到 `QATests/Run/UserTest/Automation/BatteryMonitor-UserTest`；它与主程序同名但位于 App 外，绝不能成为 `CFBundleExecutable`；
4. 自动化程序单独签名，并核对 App 固定路径、显示名、Bundle Name、Bundle ID、`CFBundleExecutable`、主程序哈希、App CDHash、Team ID 及 `Info.plist` 基线哈希；
5. 依次执行 `codesign` 与 `spctl`；
6. 运行阶段测试；
7. 无论成功、失败、中断或脚本退出，都关闭并逐项移除 App 外的自动化程序，再确认 App 签名及全部身份基线未变并释放锁。

自动化不得覆盖 `Contents/MacOS/BatteryMonitor-UserTest`，也不得读取或改写真实用户数据。
App 外的同名自动化程序使用有效 Apple Development 签名和隔离 HOME，但不继承主 App Entitlements；
它只能通过自身明确路径直接执行，不能通过 `open` 或 Bundle 入口启动。清理后必须
验证 UserTest 原签名仍然有效；测试前、中、后任一固定身份
断言失败都必须立即停止，不能尝试把未知入口“修回去”后继续测试。

### 主 App 编译与交互验收

配置了本机 QA 的维护者机器，只要 BatteryMonitor 主 App 编译成功，就必须通过唯一脚本把该次构建原位更新到固定 UserTest；不能只留下 DerivedData 内产物，也不得创建时间戳副本。

脚本自己编译并更新，但不启动：

```bash
./QATests/TestKit/Scripts/build-user-test.sh --configuration Debug --no-launch
```

安装刚构建的 App 并启动交互验收：

```bash
./QATests/TestKit/Scripts/build-user-test.sh \
  --source-app /absolute/path/to/BatteryMonitor.app \
  --configuration Debug \
  --launch
```

编译前只读预检：

```bash
./QATests/TestKit/Scripts/build-user-test.sh --preflight
```

预检只允许精确识别固定 UserTest 可执行路径，发送正常退出信号并最多等待 5 秒；仍未退出就停止，不得升级成强制结束，也不得误停 App 外自动化程序或其他命令行进程。

只改文档、只做静态检查或脚本语法检查、以及 TestKit 自身夹具编译，不触发 UserTest 更新。完成 App 源码编辑并成功构建后，维护者机器应使用 `--launch` 启动固定 App；`spctl rejected` 本身不阻断，安全软件实际阻止启动时必须如实报告。

## 本地化与发布验证

文案修改的静态检查：

```bash
python3 Localization/build-language-packs.py check
python3 Scripts/check-doc-maps.py
```

文案修改的运行型检查：

```bash
./QATests/TestKit/Scripts/run-test-app.sh l10n
```

发布前本地完整验证：

```bash
./Scripts/verify-release-app.sh
```

发布验证必须复用固定 TestKit 入口，DerivedData 位于 `QATests/Run/ReleaseCheck/`。它不会执行 Archive、公证上传、App Store 上传或公开发布，也不代表已经具备上传就绪的全新 Archive。

仓库脚本不得依赖宿主 App、交互 shell 或 Homebrew 注入的 `rg`；安全和发布关卡使用系统自带 `grep -E`。报告验证结果前必须核对整条命令的当次退出码和当次日志，不能用旧日志、抽出的局部检查或历史 `exit 0` 代替。

## 交付报告

主 App 编译或启动验收后，必须分别报告：

- 固定 UserTest 的绝对路径；
- Debug 或 Release；
- 实际架构；
- `codesign` 结果；
- `spctl` 结果；
- 是否成功启动，以及运行中的可执行文件是否来自固定 UserTest；
- 是否替换正式主程序——正常答案应是“没有，只更新 QATests 内的固定测试 App”。

只有固定 App 已成功启动，或已明确记录安全软件的实际运行阻断时，才能写“已完成运行验收”或“运行验收受阻”。纯编译通过不能写成已经运行验证。

## 清理与不可再生材料

`QATests/Run/` 逻辑上可再生，但仓库仍禁止递归删除和批量扩大删除目标。清理时必须解析明确路径，逐项处理；优先使用可恢复方式。

`QATests/Personal/` 绝不能作为缓存整体清理。尤其保留：

- `Evidence/Telemetry/` 中支撑 `PowerFlow.swift`、电量计节拍与适配器口径的原始采样；
- `Release/Archives/*.xcarchive` 与对应 dSYM；
- `Release/Screenshots/`；
- `Evidence/TranslationAudit/` 的审计工具、keep registry、catalog 映射和旧源证据。

同版本号可能存在不同二进制。判断 archive 是否真正上传，优先核对其中的
`Submissions/<UUID>`；Xcode 命令行上传可能不写该目录，此时必须保留对应的
`.xcdistributionlogs`，并同时确认 build upload ID、服务端无错误状态、
`Upload State: PROCESSING`（或后续完成状态）以及 Xcode 的 `Upload succeeded` 回执。

## 维护规则

- QA 路径、自动化程序或配置结构变化时，只更新本文件和对应脚本；不得再创建第二份现行 QA Markdown。
- `README.md`、`README.zh-CN.md` 和 `LOCALIZATION.md` 只保留最小命令并链接本文件，不复制完整流程。
- 修改本文件、地图或入口规则后运行 `python3 Scripts/check-doc-maps.py`。
