# BatteryMonitor 本地化操作手册

**用途**：修改用户可见文案、语言包、`InfoPlist.strings` 或 system field catalog 前，先完整阅读本文件。

> **分层阅读：** 下面「本地化硬规则速查」五条对所有文案改动生效，是权威表述。
> 具体命令、页面分类、反查方法与验证步骤在 `Docs/l10n/` 分片，按路由表只打开命中的一片。

## 本地化硬规则速查

1. `Localization/Sources/**/*.json` 是十种内置译文的唯一编辑权威；`Localization/Languages/*.json` 是生成物，不直接修改。
2. Swift 文案只通过 `L()` / `LNum()` 或只接收 key 的包装器读取；不得写翻译正文、fallback 正文，也不得在缺 key 时返回 Swift 字符串。
3. 每个源条目必须有十种非空译文，并保持 C 格式符与 `{name}` 占位符兼容；字面百分号写 `%%`。
4. 外部语言包只能逐 key 覆盖，内置包逐项回退；十种译文物理相邻，改中文时顺手补齐全部十种，不留空值。
5. Finder、Dock 与菜单栏显示名称由 `.lproj/InfoPlist.strings` 管理，不走 JSON 语言包。

改任何用户可见文案、语言包或 system field catalog 后，必须运行 `python3 Localization/build-language-packs.py check`。运行型验证（`run-test-app.sh l10n`）的固定路径、签名与安全边界以 `QA-RUNBOOK.md` 速查九条与命中的 `Docs/qa/` 分片为准，本文件不复制。

## 渐进式路由：只打开命中的分片

| 手上的任务 | 打开这一片 |
|---|---|
| 不知道文案在哪、要按界面文字反查 key 或使用处 | `Docs/l10n/lookup.md` |
| 改已有 key 的译文、新增或移动 key、处理百分号与格式符 | `Docs/l10n/editing.md` |
| 想搞清 Sources/Languages 数据流、页面分类归属、批量改名或迁移 | `Docs/l10n/authority.md` |
| 动 system field catalog、`.lproj` 显示名等其他文案体系，或要知道完整验证步骤 | `Docs/l10n/catalog.md` |

分片是同一份手册的物理切分，不是第二份现行本地化文档：规则变化时改本文件与对应分片。
