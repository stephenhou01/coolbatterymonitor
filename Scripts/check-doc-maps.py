#!/usr/bin/env python3
"""Validate progressive-disclosure docs, feature anchors, and current QA paths."""

from collections import Counter
import json
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parent.parent

REQUIRED_PATHS = (
    "AGENTS.md",
    "CLAUDE.md",
    "CODE-MAP.md",
    "FEATURE-MAP.md",
    "UI-MAP.md",
    "LOCALIZATION.md",
    "QA-RUNBOOK.md",
    "QATests/TestKit/Config/QAConfig.example.plist",
    "QATests/TestKit/Scripts/build-user-test.sh",
    "QATests/TestKit/Scripts/load-qa-config.sh",
    "QATests/TestKit/Scripts/run-test-app.sh",
    "QATests/TestKit/Sources/Icon/main.swift",
    "QATests/TestKit/Sources/MainMetrics/main.swift",
    "QATests/TestKit/Sources/Localization/main.swift",
    "Scripts/verify-release-app.sh",
)

DOCS_REQUIRING_RUNBOOK_LINK = (
    "AGENTS.md",
    "README.md",
    "README.zh-CN.md",
    "LOCALIZATION.md",
)

ACTIVE_TEXT = (
    "AGENTS.md",
    "CODE-MAP.md",
    "FEATURE-MAP.md",
    "UI-MAP.md",
    "QA-RUNBOOK.md",
    "README.md",
    "README.zh-CN.md",
    "LOCALIZATION.md",
    "PRODUCT-SCREENSHOTS.md",
    "Tools/README.md",
    "Scripts/verify-release-app.sh",
    "QATests/TestKit/Scripts/build-user-test.sh",
    "QATests/TestKit/Scripts/load-qa-config.sh",
    "QATests/TestKit/Scripts/run-test-app.sh",
)

STALE_REFERENCES = (
    "QATests/BuildValidation/AutomationHost",
    "QATests/BuildValidation/ReleaseCheck",
    "QATests/BatteryMonitor-UserTest.app",
    "QATests/QAConfig.local.plist",
    "./QATests/run-fixed-qa.sh",
    "./Scripts/run-test-app.sh",
    "./Scripts/build-user-test.sh",
    "./Scripts/verify-release.sh",
    '"$ROOT/Scripts/load-qa-config.sh"',
    "Tests/InsightTests.swift",
    "Tests/L10nTests.swift",
    "Tests/IconAlphaCheck.swift",
    "/tmp/icon_gen",
)

ENTRY_MAX_LINES = 100
ENTRY_MAX_BYTES = 12_000

# 渐进式披露：顶层地图只保留路由表，正文放分片。
# 上限按 ≈3k token 折算（中文 UTF-8 约 3 字节/字）。
SHARD_DIRS = {
    "UI-MAP.md": "Docs/ui",
    "FEATURE-MAP.md": "Docs/feature",
    # QA 手册同样按渐进式披露拆分：QA-RUNBOOK.md 只留硬边界速查与路由表，
    # 正文在 Docs/qa/。纳入此表后分片自动获得体量、路由可达性与过期路径三项检查。
    "QA-RUNBOOK.md": "Docs/qa",
    # 本地化手册同样分层：LOCALIZATION.md 只留硬规则速查与路由，正文在 Docs/l10n/。
    "LOCALIZATION.md": "Docs/l10n",
    # 截图手册同样分层；此前它完全不在任何检查列表里，正文不受过期路径扫描。
    "PRODUCT-SCREENSHOTS.md": "Docs/screenshots",
}
SHARD_MAX_BYTES = 13_000
INDEX_MAX_BYTES = 6_000

ROUTER_REFERENCES = (
    "UI-MAP.md",
    "FEATURE-MAP.md",
    "CODE-MAP.md",
    "LOCALIZATION.md",
    "QA-RUNBOOK.md",
    "lookup-text",
)
FEATURE_TOKEN = re.compile(r"feature:[a-z0-9]+(?:[.-][a-z0-9]+)*")
FEATURE_ROW = re.compile(r"^\|\s*`(feature:[a-z0-9]+(?:[.-][a-z0-9]+)*)`\s*\|", re.MULTILINE)
FEATURE_ANCHOR = re.compile(r"([A-Za-z0-9_./+-]+\.swift)#([A-Za-z_][A-Za-z0-9_]*)")
INLINE_CODE = re.compile(r"`([^`\n]+)`")
DOC_CODE_PATH = re.compile(
    r"`((?:BatteryMonitor/)?(?:Models|Services|Views|Theme|Resources)/"
    r"[^`:#\s]+\.(?:swift|json))(?::[^`]*)?`"
)
LOCALIZATION_KEY = re.compile(
    r"(?:p|hw|shell|menu|system|appearance|insight|stat|rt|hist|proc|condition|"
    r"app|lang|tip|gauge|status)\.[A-Za-z0-9_.-]+"
)
UI_NON_LOCALIZATION_TOKENS = {"appearance.mode"}

# 这些折线的显示值本身就是窗口聚合或状态时间线，不存在「更晚的瞬时值」，
# 硬加当前值标记点等于凭空编一个数。加进来必须写明理由。
TREND_WITHOUT_CURRENT_MARK = {
    "averagePower",   # 10/30 分钟平均功率：卡片值就是窗口结果
    "dischargeRate",  # 容量放电速度：同上，窗口测得的速率
    "adapterPower",   # 充电器规格阶梯：状态时间线，不是数值序列
}
LOCALIZATION_SCOPE_PREFIXES = (
    "app-shell/",
    "overview/",
    "technical/",
    "trends/",
    "diagnostics/",
    "settings/",
    "menubar/",
    "shared/",
    "catalogs/",
)


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


def shard_paths(index_name: str) -> list[Path]:
    directory = ROOT / SHARD_DIRS[index_name]
    if not directory.is_dir():
        return []
    return sorted(directory.glob("*.md"))


def map_text(index_name: str) -> str:
    """索引 + 全部分片的合并文本；既有校验逻辑照旧消费全量正文。"""
    parts = [read(index_name)]
    parts.extend(path.read_text(encoding="utf-8") for path in shard_paths(index_name))
    return "\n".join(parts)


def resolve_doc_path(raw_path: str) -> Path:
    candidate = ROOT / raw_path
    if candidate.exists():
        return candidate
    if raw_path.startswith(("Models/", "Services/", "Views/", "Theme/", "Resources/")):
        return ROOT / "BatteryMonitor" / raw_path
    return candidate


def add_missing_path_failures(failures: list[str]) -> None:
    for relative in REQUIRED_PATHS:
        if not (ROOT / relative).is_file():
            failures.append(f"missing required file: {relative}")


def check_entry_size(failures: list[str]) -> None:
    agents = read("AGENTS.md")
    claude = read("CLAUDE.md")
    if agents != claude:
        failures.append("CLAUDE.md must resolve to the same thin router as AGENTS.md")
    line_count = len(agents.splitlines())
    byte_count = len(agents.encode("utf-8"))
    if line_count > ENTRY_MAX_LINES:
        failures.append(f"AGENTS.md is no longer thin: {line_count} lines > {ENTRY_MAX_LINES}")
    if byte_count > ENTRY_MAX_BYTES:
        failures.append(f"AGENTS.md is no longer thin: {byte_count} bytes > {ENTRY_MAX_BYTES}")
    for required in ROUTER_REFERENCES:
        if required not in agents:
            failures.append(f"AGENTS.md router is missing required entry: {required}")


def check_active_references(failures: list[str]) -> None:
    for relative in DOCS_REQUIRING_RUNBOOK_LINK:
        if "QA-RUNBOOK.md" not in read(relative):
            failures.append(f"{relative} does not link QA-RUNBOOK.md")

    active_files = list(ACTIVE_TEXT)
    for index_name in SHARD_DIRS:
        active_files.extend(path.relative_to(ROOT).as_posix() for path in shard_paths(index_name))
    for relative in active_files:
        path = ROOT / relative
        if not path.is_file():
            continue
        content = path.read_text(encoding="utf-8")
        for stale in STALE_REFERENCES:
            if stale in content:
                failures.append(f"{relative} still references stale path: {stale}")

    if (ROOT / "QATests" / "TestKit" / "README.md").exists():
        failures.append("QATests/TestKit/README.md duplicates the single QA-RUNBOOK.md")

    gitignore = read(".gitignore")
    for required_rule in ("QATests/Run/", "QATests/Personal/"):
        if required_rule not in gitignore:
            failures.append(f".gitignore is missing: {required_rule}")
    if re.search(r"^QATests/\s*$", gitignore, re.MULTILINE):
        failures.append(".gitignore still ignores the whole QATests tree")


def check_shards(failures: list[str]) -> int:
    shard_total = 0
    for index_name, directory in SHARD_DIRS.items():
        index_text = read(index_name)
        index_bytes = len(index_text.encode("utf-8"))
        if index_bytes > INDEX_MAX_BYTES:
            failures.append(
                f"{index_name} 不再是瘦索引：{index_bytes} 字节 > {INDEX_MAX_BYTES}，把正文移进 {directory}/"
            )
        paths = shard_paths(index_name)
        if not paths:
            failures.append(f"{index_name} 缺少分片目录或分片为空：{directory}/")
            continue
        shard_total += len(paths)
        for path in paths:
            relative = path.relative_to(ROOT).as_posix()
            size = len(path.read_text(encoding="utf-8").encode("utf-8"))
            if size > SHARD_MAX_BYTES:
                failures.append(
                    f"分片超过 ≈3k token 上限，必须再拆：{relative} {size} 字节 > {SHARD_MAX_BYTES}"
                )
            if relative not in index_text:
                failures.append(f"分片没有被 {index_name} 路由表链接，将永远查不到：{relative}")
        pattern = re.compile(rf"({re.escape(directory)}/[A-Za-z0-9_.-]+\.md)")
        for referenced in sorted(set(pattern.findall(index_text))):
            if not (ROOT / referenced).is_file():
                failures.append(f"{index_name} 路由表指向不存在的分片：{referenced}")
    return shard_total


def check_code_map(failures: list[str]) -> int:
    code_map = read("CODE-MAP.md")
    ui_map = map_text("UI-MAP.md")
    production_files = sorted((ROOT / "BatteryMonitor").rglob("*.swift"))
    coverage_text = code_map + "\n" + ui_map
    for path in production_files:
        if path.name not in coverage_text:
            failures.append(f"production Swift file is absent from maps: {path.relative_to(ROOT)}")

    for raw_path in sorted(set(DOC_CODE_PATH.findall(code_map + "\n" + ui_map))):
        if not resolve_doc_path(raw_path).is_file():
            failures.append(f"map references missing code/resource file: {raw_path}")
    return len(production_files)


def check_feature_map(failures: list[str]) -> tuple[int, int, int]:
    feature_map = map_text("FEATURE-MAP.md")
    ui_map = map_text("UI-MAP.md")
    definitions = FEATURE_ROW.findall(feature_map)
    counts = Counter(definitions)
    for feature_id, count in sorted(counts.items()):
        if count != 1:
            failures.append(f"Feature ID must have exactly one row: {feature_id} ({count})")

    defined = set(definitions)
    referenced = set(FEATURE_TOKEN.findall(ui_map))
    for feature_id in sorted(referenced - defined):
        failures.append(f"UI-MAP.md references undefined Feature ID: {feature_id}")
    for feature_id in sorted(defined - referenced):
        failures.append(f"FEATURE-MAP.md row is not reachable from UI-MAP.md: {feature_id}")

    # 逐文件扫描锚点，保证报错里的文件名和行号仍然可直接跳转。
    anchors: set[tuple[str, str]] = set()
    feature_sources: list[tuple[str, str]] = [("FEATURE-MAP.md", read("FEATURE-MAP.md"))]
    feature_sources.extend(
        (path.relative_to(ROOT).as_posix(), path.read_text(encoding="utf-8"))
        for path in shard_paths("FEATURE-MAP.md")
    )
    for source_name, source_text in feature_sources:
        for line_number, line in enumerate(source_text.splitlines(), 1):
            current_path = None
            for token in INLINE_CODE.findall(line):
                full_anchor = FEATURE_ANCHOR.fullmatch(token)
                if full_anchor:
                    current_path, symbol = full_anchor.groups()
                    anchors.add((current_path, symbol))
                    continue
                inherited = re.fullmatch(r"#([A-Za-z_][A-Za-z0-9_]*)", token)
                if inherited:
                    if current_path is None:
                        failures.append(
                            f"orphan inherited feature symbol at {source_name}:{line_number}: {token}"
                        )
                    else:
                        anchors.add((current_path, inherited.group(1)))

    sorted_anchors = sorted(anchors)
    for raw_path, symbol in sorted_anchors:
        path = resolve_doc_path(raw_path)
        if not path.is_file():
            failures.append(f"feature anchor path does not exist: {raw_path}#{symbol}")
            continue
        if symbol not in path.read_text(encoding="utf-8"):
            failures.append(f"feature anchor symbol does not exist: {raw_path}#{symbol}")

    file_references: set[str] = set()
    for token in INLINE_CODE.findall(feature_map):
        if "#" in token or "*" in token or " " in token:
            continue
        if token.startswith(LOCALIZATION_SCOPE_PREFIXES) and token.endswith(".json"):
            file_references.add(f"Localization/Sources/{token}")
        elif token.startswith(("Localization/", "QATests/", "Scripts/")) and token.endswith(
            (".json", ".swift", ".py", ".sh")
        ):
            file_references.add(token)
    for relative in sorted(file_references):
        if not (ROOT / relative).is_file():
            failures.append(f"FEATURE-MAP.md references missing support file: {relative}")
    return len(definitions), len(sorted_anchors), len(file_references)


def check_ui_localization_keys(failures: list[str]) -> int:
    authority_keys: set[str] = set()
    for path in sorted((ROOT / "Localization" / "Sources").rglob("*.json")):
        if path.name == "manifest.json":
            continue
        payload = json.loads(path.read_text(encoding="utf-8"))
        strings = payload.get("strings")
        if not isinstance(strings, dict):
            failures.append(f"localization source has no strings object: {path.relative_to(ROOT)}")
            continue
        authority_keys.update(strings)

    ui_tokens = {
        token
        for token in INLINE_CODE.findall(map_text("UI-MAP.md"))
        if LOCALIZATION_KEY.fullmatch(token)
    } - UI_NON_LOCALIZATION_TOKENS
    for key in sorted(ui_tokens - authority_keys):
        failures.append(f"UI-MAP.md references missing localization key: {key}")
    return len(ui_tokens)


def check_trend_current_marks(failures: list[str]) -> int:
    """每张折线都要带 `currentValue` 当前值标记点。

    折线只画已封闭的分桶均值，当前那个未完成的桶按设计被丢弃，所以刚读到的值
    不在线上。实测代价：卡片顶部 1,835 mA 而折线末点 918 mA（即 (1835+0)/2），
    以及顶部 11.51 W 而末点 5.4 W。两个数字都对，却互相矛盾，因为不是同一个
    测量。修法是让 `MetricHelpTrend.currentValue` 承载最新读数。

    之所以要脚本来查而不是靠人记：这个字段第一次加的时候只覆盖了 4 处，另外
    11 处漏掉了——而当时的单元测试也只点名验证了其中一张卡，跟着一起漏。手写
    的面板名单同样会腐烂。这里直接对源码数，谁新增一张折线卡忘了传就当场拦住。
    """
    views = ROOT / "BatteryMonitor/Views"
    seen_functions: set[str] = set()
    total = 0
    for path in sorted(views.glob("DashboardHelp*.swift")):
        lines = path.read_text(encoding="utf-8").splitlines()
        starts = [i for i, line in enumerate(lines) if "MetricHelpTrend(" in line]
        for order, index in enumerate(starts):
            total += 1
            # 只看到下一个构造点为止：否则 `additionalTrends` 里的相邻折线会
            # 互相顶包，前一个缺标记也会被后一个的 currentValue 蒙过去。
            stop = starts[order + 1] if order + 1 < len(starts) else len(lines)
            block = lines[index + 1 : min(stop, index + 40)]
            owner = "<file scope>"
            for line in reversed(lines[:index]):
                match = re.search(r"func (\w+)", line)
                if match:
                    owner = match.group(1)
                    break
            seen_functions.add(owner)
            if any("currentValue:" in line for line in block):
                continue
            if owner in TREND_WITHOUT_CURRENT_MARK:
                continue
            failures.append(
                "折线缺少 currentValue 当前值标记点，最新读数会只停在卡片顶部："
                f"{path.relative_to(ROOT)}:{index + 1} 的 {owner}()。"
                "该折线确实没有「更新的瞬时值」时，把函数名加进 "
                "TREND_WITHOUT_CURRENT_MARK 并说明理由"
            )
    # 豁免名单会腐烂：函数改名或删除后，这条豁免就在无声地放行别的东西。
    for allowed in sorted(TREND_WITHOUT_CURRENT_MARK):
        if allowed not in seen_functions:
            failures.append(
                f"TREND_WITHOUT_CURRENT_MARK 豁免的 {allowed}() 已不存在，请删掉这条豁免"
            )
    return total


def main() -> None:
    failures: list[str] = []
    add_missing_path_failures(failures)
    if failures:
        for failure in failures:
            print(f"ERROR: {failure}")
        raise SystemExit(1)

    check_entry_size(failures)
    shard_count = check_shards(failures)
    check_active_references(failures)
    swift_count = check_code_map(failures)
    feature_count, anchor_count, feature_file_count = check_feature_map(failures)
    ui_key_count = check_ui_localization_keys(failures)
    trend_count = check_trend_current_marks(failures)

    if failures:
        for failure in failures:
            print(f"ERROR: {failure}")
        raise SystemExit(1)

    print(
        "渐进式文档检查通过："
        f"{shard_count} 个地图分片均在 3k token 内且可从路由表到达，"
        f"{swift_count} 个生产 Swift 文件已入图，"
        f"{feature_count} 个 Feature ID 可从 UI 到达，"
        f"{anchor_count} 个代码符号锚点可解析，"
        f"{feature_file_count} 个功能链支持文件存在，"
        f"{ui_key_count} 个 UI key 存在，"
        f"{trend_count} 条折线的当前值标记点齐备；QA 路径无漂移"
    )


if __name__ == "__main__":
    main()
