#!/bin/bash
# BatteryMonitor 唯一的本机运行型自动化测试入口。
#
# 整个项目只有一个测试 App。自动化可执行文件位于固定可见目录，文件名同样始终是
# BatteryMonitor-UserTest；它不写入 App 包，也不改变主程序、签名或 Bundle 入口：
#   QATests/Run/UserTest/BatteryMonitor-UserTest.app
#   QATests/Run/UserTest/Automation/BatteryMonitor-UserTest
#
# 用法：
#   ./QATests/TestKit/Scripts/run-test-app.sh all
#   ./QATests/TestKit/Scripts/run-test-app.sh icon
#   ./QATests/TestKit/Scripts/run-test-app.sh mainmetrics
#   ./QATests/TestKit/Scripts/run-test-app.sh history
#   ./QATests/TestKit/Scripts/run-test-app.sh l10n
#   ./QATests/TestKit/Scripts/run-test-app.sh snapshot
set -euo pipefail

cd "$(dirname "$0")/../../.."
ROOT=$(pwd)
TESTKIT="$ROOT/QATests/TestKit"
RUN_ROOT="$ROOT/QATests/Run"
BUILD="$RUN_ROOT/UserTest"
APP="$BUILD/BatteryMonitor-UserTest.app"
LOCK_DIR="$BUILD/AutomationLock"
TEST_APP_NAME="BatteryMonitor-UserTest"
MAIN_EXECUTABLE_NAME="$TEST_APP_NAME"
MAIN_EXECUTABLE="$APP/Contents/MacOS/$MAIN_EXECUTABLE_NAME"
AUTOMATION_DIR="$BUILD/Automation"
EXECUTABLE="$AUTOMATION_DIR/$TEST_APP_NAME"
INFO_PLIST="$APP/Contents/Info.plist"
LOGS="$BUILD/AutomationLogs"
TEST_HOME="$BUILD/AutomationTestHome"
OVERRIDE="$TEST_HOME/Library/Application Support/BatteryMonitor/Languages"
RESOURCES="$APP/Contents/Resources"
TEST_RESOURCE_ROOT="$RESOURCES"
TEST_FIXTURE_ROOT="$TESTKIT/Fixtures"
ICON_MAIN="$TESTKIT/Sources/Icon/main.swift"
MAIN_METRICS_MAIN="$TESTKIT/Sources/MainMetrics/main.swift"
HISTORY_MAIN="$TESTKIT/Sources/HistoryReplay/main.swift"
L10N_MAIN="$TESTKIT/Sources/Localization/main.swift"
SNAPSHOT_MAIN="$TESTKIT/Sources/Snapshots/OverviewMetricSnapshotHarness.swift"
BUNDLE_ID="com.stephen.BatteryMonitor-UserTest"
TEST_LOCALES=(de en es fr it ja ko pt zh-Hans zh-Hant)
BUILD_USER_TEST="$TESTKIT/Scripts/build-user-test.sh"
TEAM_ID=""
SIGN_IDENTITY=""
TARGET_TRIPLE="$(uname -m)-apple-macos14"
PHASE=${1:-all}
REUSE_USER_TEST=${BATTERYMONITOR_REUSE_USER_TEST:-0}
IDENTITY_PLIST_HASH=""
IDENTITY_MAIN_EXECUTABLE_HASH=""
IDENTITY_APP_CDHASH=""
IDENTITY_APP_SIGNATURE_INFO=""

case "$PHASE" in
    all|icon|mainmetrics|history|l10n|snapshot) ;;
    *)
        echo "未知测试阶段：${PHASE}（可用：all / icon / mainmetrics / history / l10n / snapshot）" >&2
        exit 2
        ;;
esac

for tool in swiftc codesign spctl plutil grep python3 tee awk find mkdir ps rmdir shasum sleep unlink; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "缺少工具：$tool" >&2
        exit 1
    fi
done

source "$TESTKIT/Scripts/load-qa-config.sh"
load_battery_monitor_qa_config
TEAM_ID="$QA_TEAM_ID"
SIGN_IDENTITY="$QA_SIGN_IDENTITY"
lock_acquired=false

release_lock() {
    if [ "$lock_acquired" = true ]; then
        rmdir "$LOCK_DIR"
        lock_acquired=false
    fi
}

release_lock_on_exit() {
    local status=$?
    trap - EXIT INT TERM
    release_lock
    exit "$status"
}

mkdir -p "$BUILD"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "固定 UserTest 正由另一项自动化测试使用；本次不并发修改，请稍后重试。" >&2
    exit 1
fi
lock_acquired=true
trap release_lock_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

remove_file_if_present() {
    local path=$1
    if [ -e "$path" ] || [ -L "$path" ]; then
        unlink "$path"
    fi
}

assert_fixed_identity() {
    local checkpoint=${1:-unknown}
    local actual_bundle actual_display_name actual_bundle_name actual_executable
    local current_hash current_main_hash current_signature_info current_cdhash

    test -f "$INFO_PLIST" || {
        echo "固定身份[$checkpoint]：Info.plist 不存在" >&2
        return 1
    }
    test -x "$MAIN_EXECUTABLE" || {
        echo "固定身份[$checkpoint]：主程序不存在或不可执行：$MAIN_EXECUTABLE" >&2
        return 1
    }

    actual_bundle=$(plutil -extract CFBundleIdentifier raw "$INFO_PLIST")
    actual_display_name=$(plutil -extract CFBundleDisplayName raw "$INFO_PLIST")
    actual_bundle_name=$(plutil -extract CFBundleName raw "$INFO_PLIST")
    actual_executable=$(plutil -extract CFBundleExecutable raw "$INFO_PLIST")
    test "$actual_bundle" = "$BUNDLE_ID" || {
        echo "固定身份[$checkpoint]：Bundle ID 漂移为 $actual_bundle" >&2
        return 1
    }
    test "$actual_display_name" = "$TEST_APP_NAME" || {
        echo "固定身份[$checkpoint]：显示名漂移为 $actual_display_name" >&2
        return 1
    }
    test "$actual_bundle_name" = "$TEST_APP_NAME" || {
        echo "固定身份[$checkpoint]：Bundle Name 漂移为 $actual_bundle_name" >&2
        return 1
    }
    test "$actual_executable" = "$MAIN_EXECUTABLE_NAME" || {
        echo "固定身份[$checkpoint]：CFBundleExecutable 漂移为 $actual_executable" >&2
        return 1
    }

    for locale in "${TEST_LOCALES[@]}"; do
        localized_plist="$RESOURCES/$locale.lproj/InfoPlist.strings"
        test -f "$localized_plist" || {
            echo "固定身份[$checkpoint]：缺少 $locale InfoPlist.strings" >&2
            return 1
        }
        test "$(plutil -extract CFBundleDisplayName raw "$localized_plist")" = "$TEST_APP_NAME" || {
            echo "固定身份[$checkpoint]：$locale 显示名发生漂移" >&2
            return 1
        }
        test "$(plutil -extract CFBundleName raw "$localized_plist")" = "$TEST_APP_NAME" || {
            echo "固定身份[$checkpoint]：$locale Bundle Name 发生漂移" >&2
            return 1
        }
    done

    current_hash=$(shasum -a 256 "$INFO_PLIST" | awk '{print $1}')
    if [ -n "$IDENTITY_PLIST_HASH" ] && [ "$current_hash" != "$IDENTITY_PLIST_HASH" ]; then
        echo "固定身份[$checkpoint]：Info.plist 内容在自动化期间被改写" >&2
        return 1
    fi
    current_main_hash=$(shasum -a 256 "$MAIN_EXECUTABLE" | awk '{print $1}')
    if [ -n "$IDENTITY_MAIN_EXECUTABLE_HASH" ] \
        && [ "$current_main_hash" != "$IDENTITY_MAIN_EXECUTABLE_HASH" ]; then
        echo "固定身份[$checkpoint]：主程序内容在自动化期间被改写" >&2
        return 1
    fi
    current_signature_info=$(codesign -dv --verbose=4 "$APP" 2>&1)
    current_cdhash=$(awk -F= '/^CDHash=/{print $2; exit}' <<<"$current_signature_info")
    test -n "$current_cdhash" || {
        echo "固定身份[$checkpoint]：无法读取 App CDHash" >&2
        return 1
    }
    if [ -n "$IDENTITY_APP_CDHASH" ] && [ "$current_cdhash" != "$IDENTITY_APP_CDHASH" ]; then
        echo "固定身份[$checkpoint]：App 签名 CDHash 在自动化期间发生变化" >&2
        return 1
    fi
    test "$(basename "$EXECUTABLE")" = "$TEST_APP_NAME" || {
        echo "固定身份[$checkpoint]：自动化程序名称不是 $TEST_APP_NAME" >&2
        return 1
    }
    echo "  固定身份[$checkpoint]：$actual_display_name / $actual_bundle / $actual_executable"
}

if [ "$PHASE" != "history" ]; then
    python3 Localization/build-language-packs.py check
fi

if [ "$REUSE_USER_TEST" = "1" ]; then
    BATTERYMONITOR_AUTOMATION_LOCK_HELD=1 "$BUILD_USER_TEST" --preflight
else
    BATTERYMONITOR_AUTOMATION_LOCK_HELD=1 \
        "$BUILD_USER_TEST" --configuration Debug --no-launch
fi

assert_fixed_identity "自动化开始"
IDENTITY_PLIST_HASH=$(shasum -a 256 "$INFO_PLIST" | awk '{print $1}')
IDENTITY_MAIN_EXECUTABLE_HASH=$(shasum -a 256 "$MAIN_EXECUTABLE" | awk '{print $1}')
IDENTITY_APP_SIGNATURE_INFO=$(codesign -dv --verbose=4 "$APP" 2>&1)
IDENTITY_APP_CDHASH=$(awk -F= '/^CDHash=/{print $2; exit}' <<<"$IDENTITY_APP_SIGNATURE_INFO")
test -n "$IDENTITY_APP_CDHASH"
assert_fixed_identity "身份基线锁定"
mkdir -p "$LOGS" "$OVERRIDE" "$AUTOMATION_DIR"

running_pids() {
    ps -axo pid=,command= | awk -v expected="$EXECUTABLE" '
        {
            pid = $1
            sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", $0)
            if ($0 == expected || index($0, expected " ") == 1) print pid
        }
    '
}

stop_automation_executable() {
    local pids pid attempt
    pids=$(running_pids)
    if [ -z "$pids" ]; then
        return 0
    fi

    echo "▸ 关闭旧 BatteryMonitor-UserTest 自动化程序"
    for pid in $pids; do
        kill "$pid" 2>/dev/null || true
    done

    for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        if [ -z "$(running_pids)" ]; then
            return 0
        fi
        sleep 0.1
    done

    echo "BatteryMonitor-UserTest 自动化程序未能正常退出；停止后续测试。" >&2
    return 1
}

prepare_fixed_app() {
    assert_fixed_identity "阶段清理前"
    stop_automation_executable
    remove_file_if_present "$EXECUTABLE"
    assert_fixed_identity "阶段清理后"
}

sign_and_verify_automation_executable() {
    local actual_team actual_authority assessment signature_info

    assert_fixed_identity "签名前"
    test -x "$EXECUTABLE" || {
        echo "固定自动化程序不存在：$EXECUTABLE" >&2
        return 1
    }
    codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp=none "$EXECUTABLE"
    codesign --verify --strict --verbose=2 "$EXECUTABLE"
    signature_info=$(codesign -dv --verbose=4 "$EXECUTABLE" 2>&1)
    actual_team=$(awk -F= '/^TeamIdentifier=/{print $2; exit}' <<<"$signature_info")
    actual_authority=$(awk -F= '/^Authority=/{print $2; exit}' <<<"$signature_info")
    test "$actual_team" = "$TEAM_ID"
    test "$actual_authority" = "$SIGN_IDENTITY"
    assert_fixed_identity "签名后"
    codesign --verify --deep --strict --verbose=2 "$APP"
    grep -E '^(Identifier|TeamIdentifier|CDHash)=' <<<"$signature_info"

    echo "▸ 记录固定名称自动化程序信任评估"
    if assessment=$(spctl --assess --type execute --verbose=4 "$EXECUTABLE" 2>&1); then
        echo "$assessment"
    else
        echo "$assessment"
        if ! grep -q 'rejected' <<<"$assessment"; then
            echo "固定名称自动化程序 spctl 返回了未经批准的异常结果；停止执行。" >&2
            return 1
        fi
        echo "  BatteryMonitor-UserTest 使用开发签名且未公证；spctl rejected 为预期结果。"
    fi
}

sign_and_verify() {
    echo "▸ 签名固定名称 BatteryMonitor-UserTest 自动化程序"
    sign_and_verify_automation_executable
}

cleanup_on_exit() {
    local status=${1:-1}
    local cleanup_status=0
    trap - EXIT INT TERM
    set +e
    stop_automation_executable || cleanup_status=$?
    if [ "$cleanup_status" -eq 0 ]; then
        remove_file_if_present "$EXECUTABLE"
        assert_fixed_identity "自动化结束" || cleanup_status=$?
    fi
    set -e
    if [ "$status" -eq 0 ] && [ "$cleanup_status" -ne 0 ]; then
        status=$cleanup_status
    fi
    release_lock
    exit "$status"
}

trap 'cleanup_on_exit $?' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

run_logged() {
    local name=$1
    shift
    local log="$LOGS/${name}.log"
    local status

    assert_fixed_identity "运行 $name 前"
    echo "▸ 运行 BatteryMonitor-UserTest 自动化阶段：${name}"
    set +e
    "$@" 2>&1 | tee "$log"
    status=${PIPESTATUS[0]}
    set -e
    if [ "$status" -ne 0 ]; then
        echo "$name 失败（exit ${status}），日志：$log" >&2
        return "$status"
    fi
    assert_fixed_identity "运行 $name 后"
    if [ -n "$(running_pids)" ]; then
        echo "$name 结束后测试 App 仍在运行；停止后续覆盖。" >&2
        return 1
    fi
    echo "  ${name} 通过，BatteryMonitor-UserTest 自动化程序已退出"
}

build_icon_phase() {
    prepare_fixed_app
    echo "▸ 编译 AppIcon 透明度测试（固定名称 BatteryMonitor-UserTest）"
    swiftc -O -target "$TARGET_TRIPLE" \
        -framework CoreGraphics -framework ImageIO \
        -o "$EXECUTABLE" \
        "$ICON_MAIN"
    sign_and_verify
}

run_icon_phase() {
    build_icon_phase
    run_logged "icon" env \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        "$EXECUTABLE" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_16.png" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_32.png" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_64.png" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_128.png" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_256.png" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_512.png" \
        "$ROOT/BatteryMonitor/Assets.xcassets/AppIcon.appiconset/icon_1024.png"
}

build_main_metrics_phase() {
    local swift_sources=()
    local swift_source

    prepare_fixed_app

    while IFS= read -r -d '' swift_source; do
        swift_sources+=("$swift_source")
    done < <(find "$ROOT/BatteryMonitor" -name "*.swift" ! -name "BatteryMonitorApp.swift" -print0)
    test "${#swift_sources[@]}" -gt 0

    echo "▸ 编译 MainMetrics 测试（固定名称 BatteryMonitor-UserTest）"
    swiftc -O -D BATTERYMONITOR_TESTKIT -target "$TARGET_TRIPLE" \
        -framework IOKit -framework AppKit -framework SwiftUI -framework Charts \
        -o "$EXECUTABLE" \
        "${swift_sources[@]}" \
        "$MAIN_METRICS_MAIN"
    sign_and_verify
}

run_main_metrics_phase() {
    build_main_metrics_phase
    run_logged "mainmetrics" env \
        HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        "$EXECUTABLE"
}

build_history_phase() {
    local swift_sources=()
    local swift_source

    prepare_fixed_app
    while IFS= read -r -d '' swift_source; do
        swift_sources+=("$swift_source")
    done < <(find "$ROOT/BatteryMonitor" -name "*.swift" ! -name "BatteryMonitorApp.swift" -print0)
    test "${#swift_sources[@]}" -gt 0

    echo "▸ 编译历史原始数据回放（固定名称 BatteryMonitor-UserTest）"
    swiftc -O -D BATTERYMONITOR_TESTKIT -target "$TARGET_TRIPLE" \
        -framework IOKit -framework AppKit -framework SwiftUI -framework Charts \
        -o "$EXECUTABLE" \
        "${swift_sources[@]}" \
        "$HISTORY_MAIN"
    sign_and_verify
}

run_history_phase() {
    build_history_phase
    run_logged "history" env HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        "$EXECUTABLE" "$ROOT"
}

build_l10n_phase() {
    prepare_fixed_app

    echo "▸ 编译本地化测试（固定名称 BatteryMonitor-UserTest）"
    swiftc -O -D BATTERYMONITOR_TESTKIT -target "$TARGET_TRIPLE" \
        -o "$EXECUTABLE" \
        "$ROOT/BatteryMonitor/Services/Localization.swift" \
        "$L10N_MAIN"
    sign_and_verify
}

write_l10n_overrides() {
    python3 - "$ROOT/Localization/Languages" "$OVERRIDE" <<'PY'
import json, sys
src, dst = sys.argv[1], sys.argv[2]

def meta(code, name, order):
    return {"_meta": {"code": code, "name": name, "order": order}, "strings": {}}

d = meta("de", "Deutsch", 60)
d["strings"]["app.title"] = "ÜBERSCHRIEBEN-OK"
d["strings"]["stat.health"] = "HEALTH-OVERRIDE"
json.dump(d, open(f"{dst}/de.json", "w", encoding="utf-8"), ensure_ascii=False, indent=2)

d = meta("en", "English", 10)
d["strings"]["app.title"] = "EXTERNAL-EN-OK"
d["strings"]["status.charging"] = "BROKEN-EN %d W · %d W"
json.dump(d, open(f"{dst}/en.json", "w", encoding="utf-8"), ensure_ascii=False, indent=2)

d = meta("it", "Italiano", 90)
d["strings"]["status.charging"] = "ROTTO %d W · %d W"
d["strings"]["app.title"] = "IT-OVERRIDE-OK"
json.dump(d, open(f"{dst}/it.json", "w", encoding="utf-8"), ensure_ascii=False, indent=2)

d = json.load(open(f"{src}/pt.json", encoding="utf-8"))
d["strings"]["app.title"] = "OVERSIZED-PT-SHOULD-NOT-LOAD"
d["padding"] = "x" * (2 * 1024 * 1024)
json.dump(d, open(f"{dst}/pt.json", "w", encoding="utf-8"), ensure_ascii=False)
PY
}

run_l10n_phase() {
    remove_file_if_present "$OVERRIDE/de.json"
    remove_file_if_present "$OVERRIDE/en.json"
    remove_file_if_present "$OVERRIDE/it.json"
    remove_file_if_present "$OVERRIDE/pt.json"
    build_l10n_phase
    run_logged "l10n-phase1" env \
        HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        "$EXECUTABLE"

    echo "▸ 写入隔离的外部语言包 fixture"
    write_l10n_overrides
    run_logged "l10n-phase2" env \
        HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" PHASE=2 \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        "$EXECUTABLE"
}

build_snapshot_phase() {
    local swift_sources=()
    local swift_source

    prepare_fixed_app

    while IFS= read -r -d '' swift_source; do
        swift_sources+=("$swift_source")
    done < <(find "$ROOT/BatteryMonitor" -name "*.swift" ! -name "BatteryMonitorApp.swift" -print0)
    test "${#swift_sources[@]}" -gt 0

    echo "▸ 编译总览视觉快照（固定名称 BatteryMonitor-UserTest）"
    swiftc -O -D BATTERYMONITOR_TESTKIT -target "$TARGET_TRIPLE" \
        -framework IOKit -framework AppKit -framework SwiftUI -framework Charts \
        -o "$EXECUTABLE" \
        "${swift_sources[@]}" \
        "$SNAPSHOT_MAIN"
    sign_and_verify
}

run_snapshot_phase() {
    local output_dir="$ROOT/QATests/Run/Snapshots"
    local output="$output_dir/charging-momentum-dark.png"
    mkdir -p "$output_dir"
    build_snapshot_phase
    run_logged "snapshot" env \
        HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        SNAPSHOT_LANGUAGE="zh-Hans" SNAPSHOT_CHARGING_MOMENTUM="1" \
        "$EXECUTABLE" dark "$output"
    echo "  快照：$output"
}

case "$PHASE" in
    icon) run_icon_phase ;;
    mainmetrics) run_main_metrics_phase ;;
    history) run_history_phase ;;
    l10n) run_l10n_phase ;;
    snapshot) run_snapshot_phase ;;
    all)
        run_icon_phase
        run_main_metrics_phase
        run_history_phase
        run_l10n_phase
        ;;
esac

echo
echo "✅ BatteryMonitor-UserTest 自动化测试通过（${PHASE}）；同名自动化程序将清理，主 App 保留"
