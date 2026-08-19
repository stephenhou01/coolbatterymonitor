# 主 App 编译、交互验收与发布验证

> 分片属于 `QA-RUNBOOK.md`，硬边界见该文件「硬边界速查」。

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

源产物与已安装的固定 UserTest 完全对应时，构建脚本跳过 45MB 复制、24 次 plist 重写与
整包重签名，只保留验证：`codesign --verify`、`spctl` 与全部身份断言一律照跑。判据是
`QATests/Run/UserTest/install-stamp.txt` 里记录的「源 App 整包内容摘要 + 版本号 + 构建号 +
配置 + 签名身份摘要」。摘要必须覆盖整包：Debug 下主程序只是 stub，而改文案只动
`Contents/Resources/Languages/*.json`，只哈希主程序会误判为无变化。删除该 stamp 会强制
下一次完整重装，任何字段不符也一样。

只改文档、只做静态检查或脚本语法检查、以及 TestKit 自身夹具编译，不触发 UserTest 更新。完成 App 源码编辑并成功构建后，维护者机器应使用 `--launch` 启动固定 App；`spctl rejected` 本身不阻断，安全软件实际阻止启动时必须如实报告。

### 静态门禁前置于全部运行型阶段

`run-test-app.sh` 任何阶段开跑前，先自动执行 `python3 Scripts/check-doc-maps.py`，不通过就以 `exit 1` 停在编译之前，日志第一行即为原因。几十毫秒，不触发构建，因此不必也不该手动跳过。

它挂在这里而不是只靠「改入口规则或地图后手动运行」，是因为有一类漂移只在源码里看得出来、却由纯 Swift 改动引入。例：趋势卡漏传 `MetricHelpTrend.currentValue` 时，卡片顶部是最新读数而折线末点仍是上一个封闭桶的均值（实测 1,835 mA 对 918 mA、11.51 W 对 5.4 W）。运行型断言守不住这类遗漏——它只能遍历一份手写的面板名单，名单外的卡照样漏；而漏传的人通常一行文档都不碰。

新增趋势卡必须传 `currentValue`；确实没有「更新的瞬时值」的折线（窗口平均、窗口速率、状态阶梯）加进 `Scripts/check-doc-maps.py` 的 `TREND_WITHOUT_CURRENT_MARK` 并写明理由。该豁免名单自带腐烂检查：其中的函数名不存在时同样报错。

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

发布验证必须复用固定 TestKit 入口，DerivedData 与 `build-user-test.sh` 共用
`QATests/Run/UserTestBuild/DerivedData`，两个脚本之间复用 xcodebuild 增量缓存，
同一份配置不再编进两个互不相通的缓存。它不会执行 Archive、公证上传、App Store 上传或公开发布，也不代表已经具备上传就绪的全新 Archive。

仓库脚本不得依赖宿主 App、交互 shell 或 Homebrew 注入的 `rg`；安全和发布关卡使用系统自带 `grep -E`。报告验证结果前必须核对整条命令的当次退出码和当次日志，不能用旧日志、抽出的局部检查或历史 `exit 0` 代替。

