# System field catalog、其他文案体系与验证

> 分片属于 `LOCALIZATION.md`，硬规则见该文件「本地化硬规则速查」。

## System field catalog

`BatteryMonitor/Resources/SystemFieldCatalog.json` 的 `group` / `unit` / `meaning` / `reliability` / `recommendation` / `note` 通过对应 `*Key` 从语言包取译文。

- `system.catalog.*` 的十种译文统一维护在 `Localization/Sources/catalogs/system-fields.json`。
- 新增字段、修改 catalog 中文原值或新增映射时，同时更新 `Scripts/system-field-catalog-keys.json`，再运行：

  ```bash
  python3 Scripts/generate-system-field-catalog.py \
    /absolute/path/to/workbook-data.json \
    BatteryMonitor/Resources/SystemFieldCatalog.json
  ```

  `workbook-data.json` 是外部 artifact-tool 导出，不在公开仓库中。没有获得该明确输入时，不得猜测来源、不得直接改生成后的 catalog 来伪装成可重建流程；应停止 catalog 结构修改并向用户索取导出文件。普通文案修改不需要这个外部输入。
- 生成器遇到未映射的中文原值必须拒绝写文件并非零退出。
- catalog 的中文原值必须保留；它们同时是 zh-Hans 文案，也是 `isMeaningfulByDefault` 和 `SystemFieldValueConversion` 的令牌比对输入。

## 其他文案体系

- Finder、Dock 和菜单栏显示名称由 `BatteryMonitor/*.lproj/InfoPlist.strings` 管理，不走页面源文件流程。
- 外部覆盖语言包仍按 key 合并，内置语言包逐项回退；不得用不完整的外部包替换整个内置包。


## 验证

文案修改的最小验证：

```bash
python3 Localization/build-language-packs.py check
./QATests/TestKit/Scripts/run-test-app.sh l10n
```

第二条命令属于维护者本机运行型测试，需要被 Git 忽略的
`QATests/Personal/Config/QAConfig.local.plist`；没有本机 QA 配置的公开仓库检出只运行第一条静态检查。
固定路径、签名和运行边界以 `QA-RUNBOOK.md` 速查九条与命中的 `Docs/qa/` 分片为准。

发布前完整验证：

```bash
./Scripts/verify-release-app.sh
```

必须根据命令实际退出码报告结果；单独抽取某个检查段通过，不等于整个脚本通过。
