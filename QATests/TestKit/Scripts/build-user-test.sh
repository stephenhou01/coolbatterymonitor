#!/bin/bash
# Build or install the one fixed, signed BatteryMonitor UserTest App.
#
# Default: build Debug into a fixed DerivedData directory, replace the fixed
# UserTest App, sign and verify it, but do not launch it.
#
# Existing build: --source-app /absolute/path/BatteryMonitor.app
# Optional launch: --launch
# Readiness check (gracefully stops the fixed UserTest App if needed): --preflight
set -euo pipefail

cd "$(dirname "$0")/../../.."
ROOT=$(pwd)
QATEST_ROOT="$ROOT/QATests"
TESTKIT="$QATEST_ROOT/TestKit"
RUN_ROOT="$QATEST_ROOT/Run"
DERIVED_DATA="$RUN_ROOT/UserTestBuild/DerivedData"
TARGET_APP="$RUN_ROOT/UserTest/BatteryMonitor-UserTest.app"
TEST_APP_NAME="BatteryMonitor-UserTest"
SOURCE_EXECUTABLE_NAME="BatteryMonitor"
TARGET_EXECUTABLE="$TARGET_APP/Contents/MacOS/$TEST_APP_NAME"
LOCK_DIR="$RUN_ROOT/UserTest/AutomationLock"
ENTITLEMENTS="$ROOT/BatteryMonitor/BatteryMonitor.entitlements"
SOURCE_BUNDLE_ID="com.stephen.BatteryMonitor"
BUNDLE_ID="com.stephen.BatteryMonitor-UserTest"
TEST_LOCALES=(de en es fr it ja ko pt zh-Hans zh-Hant)
TEAM_ID=""
SIGN_IDENTITY=""

configuration="Debug"
source_app=""
should_launch=false
preflight_only=false

usage() {
    cat <<'USAGE'
Usage:
  ./QATests/TestKit/Scripts/build-user-test.sh [--configuration Debug|Release] [--launch]
  ./QATests/TestKit/Scripts/build-user-test.sh --source-app /absolute/path/BatteryMonitor.app [--launch]
  ./QATests/TestKit/Scripts/build-user-test.sh --preflight

Options:
  --configuration NAME  Build configuration when no --source-app is supplied.
  --source-app PATH     Install an already-built BatteryMonitor.app without rebuilding.
  --launch              Launch the fixed UserTest App after all checks pass.
  --no-launch           Do not launch (the default; useful for release verification).
  --preflight           Check prerequisites and gracefully stop the fixed UserTest App if running.
USAGE
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --configuration)
            test "$#" -ge 2 || { echo "--configuration 缺少参数" >&2; exit 2; }
            configuration=$2
            shift 2
            ;;
        --source-app)
            test "$#" -ge 2 || { echo "--source-app 缺少参数" >&2; exit 2; }
            source_app=$2
            shift 2
            ;;
        --launch)
            should_launch=true
            shift
            ;;
        --no-launch)
            should_launch=false
            shift
            ;;
        --preflight)
            preflight_only=true
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "未知参数：$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

# 报告口径必须来自产物，不来自参数：--source-app 模式下 --configuration 从不参与构建，
# 只喂给收尾的展示行。传入 Debug 产物却不带该参数时，脚本会如实打印错误的构建类型。
# 因此在这里改为从产物路径推断，并忽略同时传入的 --configuration。
configuration_origin="参数"
if [ -n "$source_app" ]; then
    case "$source_app" in
        */Build/Products/Release*|*/Release/*)
            configuration="Release"
            configuration_origin="据产物路径"
            ;;
        */Build/Products/Debug*|*/Debug/*)
            configuration="Debug"
            configuration_origin="据产物路径"
            ;;
        *)
            # 无法从产物确认时保留参数值（下游只接受 Debug / Release），但在报告里
            # 明确标注未经产物证实，不把参数当成已核实的事实。
            configuration_origin="参数，未能从产物路径证实"
            ;;
    esac
fi

source "$TESTKIT/Scripts/lib-automation.sh"
source "$TESTKIT/Scripts/load-qa-config.sh"
load_battery_monitor_qa_config
TEAM_ID="$QA_TEAM_ID"
SIGN_IDENTITY="$QA_SIGN_IDENTITY"

case "$configuration" in
    Debug|Release) ;;
    *)
        echo "不支持的构建类型：${configuration}（仅支持 Debug / Release）" >&2
        exit 2
        ;;
esac

battery_monitor_require_tools \
    awk basename cat codesign date dirname ditto grep kill lipo mkdir mv open plutil ps rmdir \
    security shasum sleep spctl tr xcodebuild \
    || exit 1

lock_acquired=false
lock_is_held=${BATTERYMONITOR_AUTOMATION_LOCK_HELD:-0}
# 见 run-test-app.sh 同名哨兵：set -u 致命错误经 EXIT trap 后 $? 为 0，会被报成成功。
SCRIPT_COMPLETED=false

release_lock() {
    if [ "$lock_acquired" = true ]; then
        rmdir "$LOCK_DIR"
        lock_acquired=false
    fi
}

release_lock_on_exit() {
    local status=$?
    trap - EXIT
    release_lock
    if [ "$SCRIPT_COMPLETED" != true ] && [ "$status" -eq 0 ]; then
        echo "脚本未走到正常结尾却报告成功（通常是 set -u 未定义变量或被信号中断）；按失败处理。" >&2
        status=1
    fi
    exit "$status"
}

mkdir -p "$RUN_ROOT/UserTest"
if [ "$lock_is_held" = "1" ]; then
    test -d "$LOCK_DIR" || {
        echo "调用方声明已持有 UserTest 自动化锁，但锁目录不存在。" >&2
        exit 1
    }
else
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        echo "固定 UserTest 正由另一项构建或自动化测试使用；本次不并发替换。" >&2
        exit 1
    fi
    lock_acquired=true
    trap release_lock_on_exit EXIT
fi

running_pids() {
    battery_monitor_running_pids "$TARGET_EXECUTABLE"
}

stop_running_usertest() {
    battery_monitor_stop_process "$TARGET_EXECUTABLE" "固定 UserTest App" 0.25 20 || exit 1
}

preflight() {
    local pids

    test -d "$QATEST_ROOT" || {
        echo "固定 QATests 目录不存在：$QATEST_ROOT" >&2
        exit 1
    }
    test -d "$TESTKIT" || {
        echo "TestKit 目录不存在：$TESTKIT" >&2
        exit 1
    }
    test -f "$ENTITLEMENTS" || {
        echo "Entitlements 文件不存在：$ENTITLEMENTS" >&2
        exit 1
    }
    if ! security find-identity -v -p codesigning | grep -Fq "\"$SIGN_IDENTITY\""; then
        echo "缺少固定开发签名：$SIGN_IDENTITY" >&2
        exit 1
    fi

    stop_running_usertest
    mkdir -p "$RUN_ROOT/UserTest"

    echo "  固定 UserTest 路径空闲，签名身份可用"
}

preflight
if [ "$preflight_only" = true ]; then
    SCRIPT_COMPLETED=true
    exit 0
fi

marketing_version=$(awk -F '"' '/MARKETING_VERSION:/ {print $2; exit}' project.yml)
build_number=$(awk -F '"' '/CURRENT_PROJECT_VERSION:/ {print $2; exit}' project.yml)
test -n "$marketing_version"
test -n "$build_number"

if [ -z "$source_app" ]; then
    echo "▸ 编译 $configuration UserTest 源 App"
    mkdir -p "$DERIVED_DATA"
    settings=$(xcodebuild -project BatteryMonitor.xcodeproj -scheme BatteryMonitor \
        -configuration "$configuration" -destination 'generic/platform=macOS' \
        -derivedDataPath "$DERIVED_DATA" -showBuildSettings 2>/dev/null)
    built_products=$(awk -F ' = ' '/^[[:space:]]*BUILT_PRODUCTS_DIR = / {print $2; exit}' <<<"$settings")
    test -n "$built_products"

    xcodebuild -quiet -project BatteryMonitor.xcodeproj -scheme BatteryMonitor \
        -configuration "$configuration" -destination 'generic/platform=macOS' \
        -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO build
    source_app="$built_products/BatteryMonitor.app"
fi

if [[ "$source_app" != /* ]]; then
    source_app="$ROOT/$source_app"
fi
test -d "$source_app" || { echo "源 App 不存在：$source_app" >&2; exit 1; }
source_app=$(cd "$(dirname "$source_app")" && pwd)/$(basename "$source_app")
test "$source_app" != "$TARGET_APP" || {
    echo "--source-app 不能指向固定 UserTest App 自身" >&2
    exit 1
}

source_executable="$source_app/Contents/MacOS/$SOURCE_EXECUTABLE_NAME"
source_plist="$source_app/Contents/Info.plist"
test -x "$source_executable" || { echo "源 App 缺少可执行文件：$source_executable" >&2; exit 1; }
test -f "$source_plist" || { echo "源 App 缺少 Info.plist：$source_plist" >&2; exit 1; }

source_bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$source_plist")
source_marketing=$(plutil -extract CFBundleShortVersionString raw "$source_plist")
source_build=$(plutil -extract CFBundleVersion raw "$source_plist")
test "$source_bundle" = "$SOURCE_BUNDLE_ID" || { echo "源 App Bundle ID 不匹配：$source_bundle" >&2; exit 1; }
test "$source_marketing" = "$marketing_version" || { echo "源 App 版本不匹配：$source_marketing" >&2; exit 1; }
test "$source_build" = "$build_number" || { echo "源 App 构建号不匹配：$source_build" >&2; exit 1; }
source_archs=$(lipo -archs "$source_executable")

trash_root="$HOME/.Trash"
test -d "$trash_root" || { echo "废纸篓目录不存在：$trash_root" >&2; exit 1; }
replacement_stamp=$(date '+%Y%m%d-%H%M%S')
backup_app=""
replacement_complete=false

rollback_replacement() {
    local status=$?
    local failed_app

    if [ "$replacement_complete" = false ]; then
        set +e
        if [ -e "$TARGET_APP" ]; then
            failed_app="$trash_root/BatteryMonitor-UserTest-failed-${replacement_stamp}-$$.app"
            mv "$TARGET_APP" "$failed_app"
            echo "未完成的新 App 已移到废纸篓：$failed_app" >&2
        fi
        if [ -n "$backup_app" ] && [ -e "$backup_app" ] && [ ! -e "$TARGET_APP" ]; then
            mv "$backup_app" "$TARGET_APP"
            echo "已恢复替换前的固定 UserTest App。" >&2
        fi
        set -e
    fi
    release_lock
    return "$status"
}
trap rollback_replacement EXIT

# 增量跳过：源产物与已安装的固定 UserTest 完全对应时，跳过 45MB ditto、24 次 plist
# 重写与整包重签名。这个跳过在去掉 --deep 签名之后才成立——此前整包 CDHash 每次必变。
# 摘要必须覆盖整包内容而不只是主程序：Debug 下主程序只是 stub，而改文案只动
# Contents/Resources/Languages/*.json，只哈希 MacOS 会误判为「无变化」。
# 验证部分（codesign --verify、spctl、全部身份断言）一律照跑，只省重复的写操作。
target_plist="$TARGET_APP/Contents/Info.plist"
install_stamp="$RUN_ROOT/UserTest/install-stamp.txt"
source_digest=$(find "$source_app" -type f | sort | tr '\n' '\0' \
    | xargs -0 shasum -a 256 | shasum -a 256 | awk '{print $1}')
test -n "$source_digest"
identity_digest=$(printf '%s' "$SIGN_IDENTITY" | shasum -a 256 | awk '{print $1}' | cut -c1-16)
expected_stamp="v1 $source_digest $marketing_version $build_number $configuration $identity_digest"
skip_install=false
if [ -f "$install_stamp" ] \
    && [ "$(cat "$install_stamp")" = "$expected_stamp" ] \
    && [ -x "$TARGET_EXECUTABLE" ] \
    && [ -f "$TARGET_APP/Contents/Info.plist" ]; then
    skip_install=true
fi

if [ "$skip_install" = true ]; then
    echo "▸ 源产物与已安装固定 UserTest 一致，跳过复制、身份重写与重签名"
    echo "  依据：$install_stamp"
    # 跳过意味着没有进行中的替换：目标已处于期望状态。必须在此标记完成，
    # 否则 rollback_replacement 会把完好的 App 当作「未完成的新 App」移进废纸篓，
    # 而跳过路径没有 backup_app 可用于恢复。
    replacement_complete=true
else
    echo "▸ 原位更新固定 UserTest App"
    if [ -e "$TARGET_APP" ]; then
        backup_app="$trash_root/BatteryMonitor-UserTest-replaced-${replacement_stamp}-$$.app"
        test ! -e "$backup_app" || { echo "废纸篓备份目标已存在：$backup_app" >&2; exit 1; }
        mv "$TARGET_APP" "$backup_app"
    fi
    ditto "$source_app" "$TARGET_APP"

    echo "▸ 固定 UserTest 内部身份"
    copied_executable="$TARGET_APP/Contents/MacOS/$SOURCE_EXECUTABLE_NAME"
    test -x "$copied_executable" || { echo "复制后缺少源可执行文件：$copied_executable" >&2; exit 1; }
    test ! -e "$TARGET_EXECUTABLE" || { echo "目标测试可执行文件已意外存在：$TARGET_EXECUTABLE" >&2; exit 1; }
    mv "$copied_executable" "$TARGET_EXECUTABLE"
    # This is the one-time construction of a fresh fixed UserTest identity. Once
    # this script completes, run-test-app.sh may only read and assert this field;
    # automation is never allowed to replace CFBundleExecutable.
    plutil -replace CFBundleDisplayName -string "$TEST_APP_NAME" "$target_plist"
    plutil -replace CFBundleName -string "$TEST_APP_NAME" "$target_plist"
    plutil -replace CFBundleExecutable -string "$TEST_APP_NAME" "$target_plist"
    plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$target_plist"
    for locale in "${TEST_LOCALES[@]}"; do
        localized_plist="$TARGET_APP/Contents/Resources/$locale.lproj/InfoPlist.strings"
        test -f "$localized_plist" || { echo "UserTest 缺少 $locale InfoPlist.strings" >&2; exit 1; }
        /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $TEST_APP_NAME" "$localized_plist"
        /usr/libexec/PlistBuddy -c "Set :CFBundleName $TEST_APP_NAME" "$localized_plist"
    done

    echo "▸ 使用固定开发身份签名"
    # 不用 --deep 签名：Apple 只推荐 --deep 用于 verify，用于签名会让整包 CDHash 每次
    # 必变，run-test-app.sh 的 CDHash 基线因此永远无法跨运行复用。按 inside-out 顺序
    # 先签嵌套 Mach-O（Debug 构建有 __preview.dylib / BatteryMonitor.debug.dylib，
    # Release 静态链接通常一个都没有），再签 bundle 本身。
    nested_signed=0
    while IFS= read -r nested; do
        codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp=none "$nested"
        nested_signed=$((nested_signed + 1))
    done < <(find "$TARGET_APP/Contents" -type f \
        \( -name '*.dylib' -o -name '*.so' \) | sort)
    while IFS= read -r nested_bundle; do
        codesign --force --options runtime --sign "$SIGN_IDENTITY" --timestamp=none "$nested_bundle"
        nested_signed=$((nested_signed + 1))
    done < <(find "$TARGET_APP/Contents" -type d \
        \( -name '*.framework' -o -name '*.xpc' -o -name '*.appex' \) | sort)
    echo "  已单独签名的嵌套项：$nested_signed"
    codesign --force --options runtime \
        --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_IDENTITY" --timestamp=none "$TARGET_APP"
    printf '%s\n' "$expected_stamp" >"$install_stamp"
fi

echo "▸ 验证 Bundle、版本、架构和签名"
codesign --verify --deep --strict --verbose=2 "$TARGET_APP"
target_bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$TARGET_APP/Contents/Info.plist")
target_marketing=$(plutil -extract CFBundleShortVersionString raw "$TARGET_APP/Contents/Info.plist")
target_build=$(plutil -extract CFBundleVersion raw "$TARGET_APP/Contents/Info.plist")
target_archs=$(lipo -archs "$TARGET_EXECUTABLE")
signature_info=$(codesign -dv --verbose=4 "$TARGET_APP" 2>&1)
actual_team=$(awk -F= '/^TeamIdentifier=/{print $2; exit}' <<<"$signature_info")
actual_authority=$(awk -F= '/^Authority=/{print $2; exit}' <<<"$signature_info")
test "$target_bundle" = "$BUNDLE_ID"
test "$(plutil -extract CFBundleDisplayName raw "$target_plist")" = "$TEST_APP_NAME"
test "$(plutil -extract CFBundleName raw "$target_plist")" = "$TEST_APP_NAME"
test "$(plutil -extract CFBundleExecutable raw "$target_plist")" = "$TEST_APP_NAME"
test ! -e "$TARGET_APP/Contents/MacOS/$SOURCE_EXECUTABLE_NAME"
for locale in "${TEST_LOCALES[@]}"; do
    localized_plist="$TARGET_APP/Contents/Resources/$locale.lproj/InfoPlist.strings"
    test "$(plutil -extract CFBundleDisplayName raw "$localized_plist")" = "$TEST_APP_NAME"
    test "$(plutil -extract CFBundleName raw "$localized_plist")" = "$TEST_APP_NAME"
done
test "$target_marketing" = "$marketing_version"
test "$target_build" = "$build_number"
test "$target_archs" = "$source_archs"
test "$actual_team" = "$TEAM_ID"
test "$actual_authority" = "$SIGN_IDENTITY"
grep -E '^(Identifier|TeamIdentifier|CDHash)=' <<<"$signature_info"

echo "▸ 记录 Gatekeeper 评估"
assessment_status=0
assessment=$(spctl --assess --type execute --verbose=4 "$TARGET_APP" 2>&1) || assessment_status=$?
echo "$assessment"
if [ "$assessment_status" -ne 0 ]; then
    if ! grep -q 'rejected' <<<"$assessment"; then
        echo "spctl 返回了未经批准的异常结果；恢复旧 UserTest App。" >&2
        exit 1
    fi
    echo "  开发签名构建未公证；spctl rejected 已记录，不阻断固定 UserTest App。"
fi

replacement_complete=true
if [ "$lock_acquired" = true ]; then
    trap release_lock_on_exit EXIT
else
    trap - EXIT
fi

echo "  路径：$TARGET_APP"
echo "  构建：${configuration}（${configuration_origin}） $target_marketing ($target_build)"
echo "  架构：$target_archs"
echo "  签名：$actual_authority / Team $actual_team"
if [ -n "$backup_app" ]; then
    echo "  旧 App 已移到废纸篓，可恢复：$backup_app"
fi

if [ "$should_launch" = true ]; then
    echo "▸ 启动固定 UserTest App"
    open -n "$TARGET_APP"
    launched_pids=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        launched_pids=$(running_pids)
        [ -n "$launched_pids" ] && break
        sleep 0.2
    done
    if [ -z "$launched_pids" ]; then
        echo "固定 App 已编译、签名并更新，但未检测到启动进程；运行验收可能受安全软件阻断。" >&2
        exit 1
    fi
    echo "  已启动固定 UserTest App（PID: $(echo "$launched_pids" | tr '\n' ' ')）"
else
    echo "  未启动 App（--no-launch）"
fi

echo "✅ 固定 BatteryMonitor UserTest App 已更新并验证"
SCRIPT_COMPLETED=true
