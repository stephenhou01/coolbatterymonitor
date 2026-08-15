# 查 key 与从界面文案反查代码

> 分片属于 `LOCALIZATION.md`，硬规则见该文件「本地化硬规则速查」。

## 查询 key

手上已有 key 时，不要满项目猜测归属，使用：

```bash
python3 Localization/build-language-packs.py find p.trend_fitted
```

它会返回：

- 所属页面/区块；
- 权威源文件；
- 简体中文和英文译文；
- Swift、测试、HTML、`UI-MAP.md` 中发现的字面引用。

按子串查询会返回多个匹配项。查看全部分类及数量：

```bash
python3 Localization/build-language-packs.py list
```

## 从界面文案反查代码

手上只有界面里看到的中文、英文或其他内置语言文案时，先运行：

```bash
python3 Localization/build-language-packs.py lookup-text "Stable estimate"
```

它会对十种语言做 Unicode、大小写、空白和字面百分号归一化查询，并按“完全匹配 → 前缀匹配 → 子串匹配”返回：

- 稳定 key；
- 命中的语言与译文；
- 权威页面源文件；
- Swift、TestKit、HTML 和 `UI-MAP.md` 中发现的字面引用。

结果太多时限定语言或数量：

```bash
python3 Localization/build-language-packs.py lookup-text "power" --language en --limit 10
```

拿到 key 和使用处后，只打开命中的 `UI-MAP.md` 区域、`FEATURE-MAP.md` 功能链与具体代码文件；不要为找一句话通读十个生成语言包。

