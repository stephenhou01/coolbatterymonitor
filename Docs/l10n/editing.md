# 改文案、加 key 与格式符

> 分片属于 `LOCALIZATION.md`，硬规则见该文件「本地化硬规则速查」。

## 修改已有 key

1. 用 `find` 定位唯一源文件。
2. 只修改该源文件中对应 key 的十种译文。
3. 生成运行时语言包：

```bash
python3 Localization/build-language-packs.py write
```

4. 检查源与产物无漂移：

```bash
python3 Localization/build-language-packs.py check
```

旧命令 `python3 Localization/sync-prototype-strings.py` 仅作为兼容入口保留，会转发到新的 `write` 命令；新流程不要再依赖旧文件名。

## 新增或移动 key

- 新 key 使用点分命名，放进对应页面/区块源文件。
- 十种语言必须全部提供非空值，英文定义格式符和命名占位符契约。
- Swift 中通过 `L()` / `LNum()` 读取，不把翻译正文写入 Swift。不得给 `dashboardText`、`hardwareText` 或其他包装器增加 `fallback:` 参数或位置式正文；缺 key 时补 `Localization/Sources/`，不能在 Swift 调用点兜底。
- HTML 原型需要新 key 时也加入对应产品页面源文件，不新建“HTML 专属字典”。
- key 改归属时，从旧源文件完整移动到新源文件；生成器会拒绝重复 key 和语言缺失。


## 百分号与格式符

源文件和生成语言包使用同一套最终表示：

- 字面百分号写 `%%`；
- 真实格式符写 `%@`、`%d`、`%.1f` 等；
- `{power}` 等命名占位符在所有语言中必须保持一致。

不再存在“Python 字典写单 `%`、JSON 写双 `%%`”的两套规则。格式符写错时，生成器会在写入语言包前失败；运行时 `Localization.swift` 仍保留第二层防护。

