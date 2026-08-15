# QA 交付报告口径与维护规则

> 分片属于 `QA-RUNBOOK.md`，硬边界见该文件「硬边界速查」。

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


## 维护规则

- QA 路径、自动化程序或配置结构变化时，只更新 `QA-RUNBOOK.md`、命中的 `Docs/qa/` 分片和对应脚本；不得再创建第二份现行 QA Markdown。
- `README.md`、`README.zh-CN.md` 和 `LOCALIZATION.md` 只保留最小命令并链接 `QA-RUNBOOK.md`，不复制完整流程。
- 修改 QA 手册（`QA-RUNBOOK.md` 或任一 `Docs/qa/` 分片）、地图或入口规则后运行 `python3 Scripts/check-doc-maps.py`。
