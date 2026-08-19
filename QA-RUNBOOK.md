# BatteryMonitor QA 操作手册

> **唯一现行 QA 文档。** 其他审查报告只能作为历史证据，不能定义当前命令或安全边界。
>
> **分层阅读：** 只做静态检查（文档、脚本语法、`check-doc-maps.py`、语言包 `check`）时，读完下面
> 「硬边界速查」即可。要编译主 App、运行测试、启动验收、生成 QA 截图或执行发布验证，除速查外
> 还必须读完下方路由表命中的 `Docs/qa/` 分片。

## 硬边界速查

以下十条不可妥协，任何 QA 动作前先确认：

1. 全项目只有一个测试 App：`QATests/Run/UserTest/BatteryMonitor-UserTest.app`，Bundle ID `com.stephen.BatteryMonitor-UserTest`，`CFBundleExecutable=BatteryMonitor-UserTest` 全程不可变。
2. 不得创建第二个测试 App、时间戳副本或改名产物；不得替换正式主 App。
3. 可执行产物、DerivedData、日志、截图只进固定可见的 `QATests/Run/`；禁 `/tmp`、`/private/var/folders`、`mktemp` 随机目录、下载目录和隐藏目录。
4. 禁止执行未签名或 ad-hoc 签名产物；必须使用本机配置指定的 Apple Development 身份。
5. 执行前先 `codesign --verify --deep --strict`，再独立记录 `spctl --assess --type execute --verbose=4`。开发签名未公证时 `spctl rejected` 可记录后继续；`codesign` 失败或身份不匹配必须停止。
6. 安全软件实际弹窗或阻断时，记录路径、Bundle ID、Team ID、签名身份与 `spctl` 结果后停止并说明；不得点击「仍要运行」、模拟点击、关闭防护或移除隔离属性。
7. 只使用 `QATests/Run/` 下的隔离 HOME，不得读写用户真实的 `Application Support/BatteryMonitor`。
8. 禁止递归删除与批量扩大删除目标；每条删除命令只含一个已解析、已核实的明确文件路径，目录仅在确认为空后非递归移除。
9. 纯编译或本地验证通过不等于发布就绪；未经明确授权不改版本号、构建号、签名、Entitlements 或发布配置，不执行 Archive、公证上传、商店上传与公开发布。
10. `run-test-app.sh` 每个阶段开跑前自动执行 `python3 Scripts/check-doc-maps.py`，不通过即停在编译之前；不得为了跑测试而跳过或注释该门禁。详见 `Docs/qa/build-and-verify.md`。

## 渐进式路由：只打开命中的分片

正文已拆成 `Docs/qa/` 分片。速查十条对所有任务生效；下面按手上的线索只打开命中的一片，
不要默认通读四片。

| 手上的任务 | 打开这一片 |
|---|---|
| `QATests/` 三层目录职责、本机 `QAConfig.local.plist`、清理与不可再生材料 | `Docs/qa/directories.md` |
| 固定 UserTest 身份、自动化程序生命周期、阶段清单、锁与环境变量、执行期安全边界 | `Docs/qa/user-test.md` |
| 主 App 编译、`--preflight` / `--launch` 交互验收、本地化门禁、发布前本地验证 | `Docs/qa/build-and-verify.md` |
| 编译或启动验收后要报告哪些字段、archive 是否真的上传、QA 文档维护规则 | `Docs/qa/reporting.md` |

真正要执行构建、运行型测试、截图或发布验证时，除速查外还必须读完命中的那一片；
跨多片的任务（例如首次搭建本机 QA 后立刻跑发布验证）按上表逐片打开。

分片只是同一份 QA 手册的物理切分，不是第二份现行 QA 文档：路径、流程或签名口径变化时
改本文件与对应分片，不得新建其他现行 QA Markdown。
