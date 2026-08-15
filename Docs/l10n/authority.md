# 本地化权威、数据流与批量管理

> 分片属于 `LOCALIZATION.md`，硬规则见该文件「本地化硬规则速查」。

## 唯一权威与数据流

所有内置界面文案的唯一编辑权威是：

```text
Localization/Sources/**/*.json
```

源文件按“页面 → 页面区块”组织；跨页面复用文案放 `shared/`，结构化字段目录放 `catalogs/`。生成器把源文件转成 App 实际装载的十个语言包：

```text
Localization/Sources/**/*.json
              │
              ▼
Localization/build-language-packs.py
              │
              ▼
Localization/Languages/*.json
              │
       ┌──────┴──────┐
       ▼             ▼
   SwiftUI App     HTML 原型
```

`Localization/Languages/*.json` 是生成产物，不直接编辑。HTML 原型与 SwiftUI App 读取同一批生成语言包，不再维护 `EXTRA` / `APP_EXTRA`。

## 页面分类

```text
Sources/
├── app-shell/       侧边栏、页面入口和窗口级导航
├── overview/        总览：电池状态、能量流向、续航对照
├── technical/       技术参数页的九个区块
├── trends/          实时监控、进程、充放电历史
├── diagnostics/     洞察卡片和系统异常
├── settings/        外观、语言、刷新、隐私
├── menubar/         状态项和弹出面板
├── shared/          跨页面公共动作和帮助框架
└── catalogs/        系统字段等结构化数据目录
```

归属规则：

1. 以“哪个产品概念拥有这句话”为准，不以 HTML / App 的历史来源分类。
2. 帮助面板或菜单栏只是复用某个指标时，文案仍留在指标所属页面；只有公共帮助框架进入 `shared/help.json`。
3. 被多个页面真正共同拥有的动作、状态和辅助功能文案进入 `shared/core.json`。
4. `system.catalog.*` 固定归 `catalogs/system-fields.json`。
5. 页面移动时不批量重命名 key，只移动源条目；key 是稳定接口。


## 批量管理

页面文件就是天然批次。例如：

```text
Localization/Sources/trends/                 整个趋势页
Localization/Sources/technical/power-center.json
Localization/Sources/catalogs/system-fields.json
```

批量翻译或审校时只处理目标目录/文件，不需要加载其他页面。生成器最终统一检查：

- 语言集合是否恰好为十种；
- key 是否重复；
- 所有译文是否非空；
- C 格式符的位置、长度修饰符、类型和顺序；
- `{power}` 等命名占位符集合；
- 十个运行时语言包是否与源文件一致。

