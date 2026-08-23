#!/bin/bash
# BatteryMonitor 唯一的本机运行型自动化测试入口。
#
# 整个项目只有一个测试 App。自动化可执行文件位于固定可见目录，文件名同样始终是
# BatteryMonitor-UserTest：
#   QATests/Run/UserTest/BatteryMonitor-UserTest.app
#   QATests/Run/UserTest/Automation/BatteryMonitor-UserTest
#
# 本脚本自身只写 App 外的自动化程序，不写入 App 包；但它默认会先调用
# build-user-test.sh 重新构建并原位更新固定 UserTest（重写身份、整包重签名）。
# 只想复用现有固定 App、跳过主 App 构建时设 BATTERYMONITOR_REUSE_USER_TEST=1，
# 此时只做只读预检。
#
# 用法：
#   ./QATests/TestKit/Scripts/run-test-app.sh all          # icon + mainmetrics + history + l10n
#   ./QATests/TestKit/Scripts/run-test-app.sh icon
#   ./QATests/TestKit/Scripts/run-test-app.sh mainmetrics
#   ./QATests/TestKit/Scripts/run-test-app.sh history
#   ./QATests/TestKit/Scripts/run-test-app.sh l10n
#   ./QATests/TestKit/Scripts/run-test-app.sh snapshot          # 产物生成型，不含在 all 内
#   ./QATests/TestKit/Scripts/run-test-app.sh snapshot-menubar  # 菜单栏视觉快照，同样不含在 all 内
#
# 环境变量：
#   BATTERYMONITOR_REUSE_USER_TEST=1  复用现有固定 UserTest，不重新构建主 App
#   BATTERYMONITOR_TEST_VERBOSE=1     把编译与运行日志同时打到终端（默认只落盘）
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
# 两个 harness 都是 @main，不能编进同一个二进制，因此菜单栏快照是独立阶段。
MENUBAR_SNAPSHOT_MAIN="$TESTKIT/Sources/Snapshots/MenuBarSnapshotHarness.swift"
BUNDLE_ID="com.stephen.BatteryMonitor-UserTest"
TEST_LOCALES=(de en es fr it ja ko pt zh-Hans zh-Hant)
BUILD_USER_TEST="$TESTKIT/Scripts/build-user-test.sh"
TEAM_ID=""
SIGN_IDENTITY=""
TARGET_TRIPLE="$(uname -m)-apple-macos14"
PHASE=${1:-all}
REUSE_USER_TEST=${BATTERYMONITOR_REUSE_USER_TEST:-0}
VERBOSE=${BATTERYMONITOR_TEST_VERBOSE:-0}
# 只供在同一次流程里已经执行过本地化门禁的编排脚本设置（verify-release-app.sh）。
# 单独运行本脚本时不要设置：门禁是本地化改动的静态防线，默认必须跑。
L10N_GATE_DONE=${BATTERYMONITOR_L10N_GATE_DONE:-0}
LOCK_OWNER_FILE="$LOCK_DIR/owner"
IDENTITY_PLIST_HASH=""
IDENTITY_MAIN_EXECUTABLE_HASH=""
IDENTITY_APP_CDHASH=""
IDENTITY_APP_SIGNATURE_INFO=""
IDENTITY_LOCALIZED_DIGEST=""
IDENTITY_MACOS_DIGEST=""
EXECUTED_PHASES=()
# 正常完成哨兵。实测：bash 在 set -u 未定义变量这类致命错误下进入 EXIT trap 时 $? 为 0，
# trap 里 exit "$status" 会把失败伪装成成功（set -e 的普通命令失败能正确传播，这一类不能）。
# 因此收尾必须同时确认脚本真的走到了结尾。
SCRIPT_COMPLETED=false

case "$PHASE" in
    all|icon|mainmetrics|history|l10n|snapshot|snapshot-menubar) ;;
    *)
        echo "未知测试阶段：${PHASE}（可用：all / icon / mainmetrics / history / l10n / snapshot / snapshot-menubar）" >&2
        exit 2
        ;;
esac

# 共享函数必须先 source：下面的工具预检就用它。
source "$TESTKIT/Scripts/lib-automation.sh"

battery_monitor_require_tools \
    swiftc codesign spctl plutil grep python3 tee tail awk find mkdir ps rmdir shasum sleep unlink \
    || exit 1

# 源码级静态门禁。几十毫秒、不触发任何构建，但必须在编译前跑，改坏了就别浪费
# 一次完整编译。
#
# 挂在这里而不是只让人「改文档后手动运行」，是因为它拦的一类漂移只在源码里看得
# 出来：趋势卡漏传 currentValue 时，最新读数只停在卡片顶部而折线末点是旧的桶均
# 值（实测 1,835mA 对 918mA、11.51W 对 5.4W）。运行型断言守不住这类遗漏——它只
# 能遍历一份手写的面板名单，名单外的卡照样漏。而漏传的人通常一行文档都不碰，
# 原先那条「改文档后运行」的规则等于把守卫放在他不会经过的门后面。
echo "▸ 源码与文档静态门禁（check-doc-maps）"
if ! python3 "$ROOT/Scripts/check-doc-maps.py"; then
    echo "静态门禁未通过，未进入构建阶段。" >&2
    exit 1
fi

source "$TESTKIT/Scripts/load-qa-config.sh"
load_battery_monitor_qa_config
TEAM_ID="$QA_TEAM_ID"
SIGN_IDENTITY="$QA_SIGN_IDENTITY"
lock_acquired=false

release_lock() {
    if [ "$lock_acquired" = true ]; then
        # 锁自身的清理不得中断收尾流程：rmdir 失败时如实报告并继续，
        # 否则 cleanup_on_exit 会在此中止、后续 exit 不再执行，锁将永久残留。
        if [ -f "$LOCK_OWNER_FILE" ]; then
            unlink "$LOCK_OWNER_FILE" 2>/dev/null || true
        fi
        if ! rmdir "$LOCK_DIR" 2>/dev/null; then
            echo "警告：未能移除固定 UserTest 锁目录，请手工检查：$LOCK_DIR" >&2
        fi
        lock_acquired=false
    fi
}

release_lock_on_exit() {
    local status=$?
    trap - EXIT INT TERM
    release_lock
    # 这段 trap 覆盖门禁、主 App 构建与基线锁定，同样不能让 set -u 致命错误报成成功。
    if [ "$SCRIPT_COMPLETED" != true ] && [ "$status" -eq 0 ]; then
        echo "脚本未走到正常结尾却报告成功（通常是 set -u 未定义变量或被信号中断）；按失败处理。" >&2
        status=1
    fi
    exit "$status"
}

# 锁目录残留（进程被强杀、掉电、rmdir 失败）不应让后续所有运行永久失败。
# 只有在记录的持有者进程确实不存在时才接管；PID 仍存活时保持失败。
lock_is_stale() {
    local owner_pid
    test -d "$LOCK_DIR" || return 1
    if [ ! -f "$LOCK_OWNER_FILE" ]; then
        return 0
    fi
    owner_pid=$(awk 'NR==1{print $1}' "$LOCK_OWNER_FILE" 2>/dev/null || true)
    case "$owner_pid" in
        ''|*[!0-9]*) return 0 ;;
    esac
    if kill -0 "$owner_pid" 2>/dev/null; then
        return 1
    fi
    return 0
}

mkdir -p "$BUILD"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    if lock_is_stale; then
        echo "▸ 固定 UserTest 锁无活动持有者，按残留接管：$LOCK_DIR"
        if [ -f "$LOCK_OWNER_FILE" ]; then
            unlink "$LOCK_OWNER_FILE"
        fi
        rmdir "$LOCK_DIR" 2>/dev/null || true
    fi
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        # 变量必须写成 ${...}：紧跟全角括号时 bash 会把多字节首字节并入变量名，
        # 在 set -u 下报 unbound variable。
        echo "固定 UserTest 正由另一项自动化测试使用（锁：${LOCK_DIR}）；本次不并发修改，请稍后重试。" >&2
        exit 1
    fi
fi
lock_acquired=true
printf '%s\n' "$$" >"$LOCK_OWNER_FILE"
trap release_lock_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

remove_file_if_present() {
    local path=$1
    if [ -e "$path" ] || [ -L "$path" ]; then
        unlink "$path"
    fi
}

# l10n 阶段故意写入的外部语言包覆盖（含一个 2MB padding 的超大 pt.json）只是该阶段的
# fixture。此前只在阶段入口清理、出口不清，残留会被后续 mainmetrics / history 继承
# （它们共享同一个隔离 HOME），形成阶段间的隐式顺序依赖。这里逐项清理明确路径。
L10N_OVERRIDE_LOCALES=(de en it pt)

remove_l10n_overrides() {
    local locale
    for locale in "${L10N_OVERRIDE_LOCALES[@]}"; do
        remove_file_if_present "$OVERRIDE/$locale.json"
    done
}

# Contents/MacOS 全目录指纹。只哈希主程序不够：Debug 构建下主程序只是 124KB stub，
# 真正 40MB 量级的 BatteryMonitor.debug.dylib / __preview.dylib 此前完全没被直接哈希，
# 仅间接依赖 App CDHash。这里把该目录下所有文件纳入基线。
macos_identity_digest() {
    find "$APP/Contents/MacOS" -type f | sort | tr '\n' '\0' \
        | xargs -0 shasum -a 256 | awk '{printf "%s ", $1}'
}

# 十种 InfoPlist.strings 的合并指纹：基线用 20 次 plutil 逐项断言，
# 基线锁定之后的阶段间校验只比这一个指纹，等价地拦住漂移但省掉每次 20 次进程。
localized_identity_digest() {
    local locale
    local paths=()
    for locale in "${TEST_LOCALES[@]}"; do
        paths+=("$RESOURCES/$locale.lproj/InfoPlist.strings")
    done
    # 只用一个 shasum 进程：直接把十个哈希拼成一行做指纹，不再二次哈希。
    shasum -a 256 "${paths[@]}" | awk '{printf "%s ", $1}'
}

# mode=full  完整断言（plist 四项 + 十语言逐项 + 哈希/CDHash），用于基线锁定与收尾。
# mode=quick 只比基线指纹（Info.plist 哈希、主程序哈希、App CDHash、十语言合并指纹），
#            用于阶段之间的高频校验；基线尚未锁定时自动降级为 full。
assert_fixed_identity() {
    local checkpoint=${1:-unknown}
    local mode=${2:-full}
    local actual_bundle actual_display_name actual_bundle_name actual_executable
    local current_hash current_main_hash current_signature_info current_cdhash
    local current_localized_digest current_macos_digest

    test -f "$INFO_PLIST" || {
        echo "固定身份[$checkpoint]：Info.plist 不存在" >&2
        return 1
    }
    test -x "$MAIN_EXECUTABLE" || {
        echo "固定身份[$checkpoint]：主程序不存在或不可执行：$MAIN_EXECUTABLE" >&2
        return 1
    }

    if [ "$mode" = quick ] && [ -z "$IDENTITY_PLIST_HASH" ]; then
        mode=full
    fi

    if [ "$mode" = quick ]; then
        current_hash=$(shasum -a 256 "$INFO_PLIST" | awk '{print $1}')
        test "$current_hash" = "$IDENTITY_PLIST_HASH" || {
            echo "固定身份[$checkpoint]：Info.plist 内容在自动化期间被改写" >&2
            return 1
        }
        current_main_hash=$(shasum -a 256 "$MAIN_EXECUTABLE" | awk '{print $1}')
        test "$current_main_hash" = "$IDENTITY_MAIN_EXECUTABLE_HASH" || {
            echo "固定身份[$checkpoint]：主程序内容在自动化期间被改写" >&2
            return 1
        }
        current_macos_digest=$(macos_identity_digest) || {
            echo "固定身份[$checkpoint]：无法读取 Contents/MacOS" >&2
            return 1
        }
        test "$current_macos_digest" = "$IDENTITY_MACOS_DIGEST" || {
            echo "固定身份[$checkpoint]：Contents/MacOS 内容（含嵌套 dylib）在自动化期间发生变化" >&2
            return 1
        }
        current_localized_digest=$(localized_identity_digest) || {
            echo "固定身份[$checkpoint]：无法读取十种 InfoPlist.strings" >&2
            return 1
        }
        test "$current_localized_digest" = "$IDENTITY_LOCALIZED_DIGEST" || {
            echo "固定身份[$checkpoint]：本地化显示名文件在自动化期间发生漂移" >&2
            return 1
        }
        current_signature_info=$(codesign -dv --verbose=4 "$APP" 2>&1)
        current_cdhash=$(awk -F= '/^CDHash=/{print $2; exit}' <<<"$current_signature_info")
        test "$current_cdhash" = "$IDENTITY_APP_CDHASH" || {
            echo "固定身份[$checkpoint]：App 签名 CDHash 在自动化期间发生变化" >&2
            return 1
        }
        test "$(basename "$EXECUTABLE")" = "$TEST_APP_NAME" || {
            echo "固定身份[$checkpoint]：自动化程序名称不是 $TEST_APP_NAME" >&2
            return 1
        }
        if [ "$VERBOSE" = "1" ]; then
            echo "  固定身份[$checkpoint]：基线指纹一致"
        fi
        return 0
    fi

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
    # 收尾的完整断言必须至少覆盖 quick 的全部检测面，否则收尾比阶段间更弱。
    # App CDHash 读的是签名中存储的值，替换 bundle 内的 dylib 并不会改变它，
    # 所以 Contents/MacOS 指纹是不可替代的独立检测。
    if [ -n "$IDENTITY_MACOS_DIGEST" ]; then
        current_macos_digest=$(macos_identity_digest) || {
            echo "固定身份[$checkpoint]：无法读取 Contents/MacOS" >&2
            return 1
        }
        if [ "$current_macos_digest" != "$IDENTITY_MACOS_DIGEST" ]; then
            echo "固定身份[$checkpoint]：Contents/MacOS 内容（含嵌套 dylib）在自动化期间发生变化" >&2
            return 1
        fi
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

# 阶段之间的高频校验入口：只比基线指纹，不重复 24 次 plutil。
assert_fixed_identity_quick() {
    assert_fixed_identity "$1" quick
}

if [ "$PHASE" != "history" ] && [ "$L10N_GATE_DONE" != "1" ]; then
    python3 Localization/build-language-packs.py check
elif [ "$L10N_GATE_DONE" = "1" ]; then
    echo "  本地化门禁已由外层流程执行，本阶段不重复。"
fi

if [ "$REUSE_USER_TEST" = "1" ]; then
    BATTERYMONITOR_AUTOMATION_LOCK_HELD=1 "$BUILD_USER_TEST" --preflight
else
    BATTERYMONITOR_AUTOMATION_LOCK_HELD=1 \
        "$BUILD_USER_TEST" --configuration Debug --no-launch
fi

# 基线赋值前不再重复一次完整断言：那次调用发生在基线变量仍为空时，
# 其哈希/CDHash 比较分支全部被空值守卫跳过，只是把下面这次断言的
# plist 与十语言检查提前跑了一遍。基线锁定这一次即为首次完整校验。
IDENTITY_PLIST_HASH=$(shasum -a 256 "$INFO_PLIST" | awk '{print $1}')
IDENTITY_MAIN_EXECUTABLE_HASH=$(shasum -a 256 "$MAIN_EXECUTABLE" | awk '{print $1}')
IDENTITY_APP_SIGNATURE_INFO=$(codesign -dv --verbose=4 "$APP" 2>&1)
IDENTITY_APP_CDHASH=$(awk -F= '/^CDHash=/{print $2; exit}' <<<"$IDENTITY_APP_SIGNATURE_INFO")
test -n "$IDENTITY_APP_CDHASH"
IDENTITY_LOCALIZED_DIGEST=$(localized_identity_digest)
test -n "$IDENTITY_LOCALIZED_DIGEST"
IDENTITY_MACOS_DIGEST=$(macos_identity_digest)
test -n "$IDENTITY_MACOS_DIGEST"
assert_fixed_identity "身份基线锁定" full
mkdir -p "$LOGS" "$OVERRIDE" "$AUTOMATION_DIR"

running_pids() {
    battery_monitor_running_pids "$EXECUTABLE"
}

stop_automation_executable() {
    battery_monitor_stop_process "$EXECUTABLE" "BatteryMonitor-UserTest 自动化程序" 0.1 20
}

prepare_fixed_app() {
    assert_fixed_identity_quick "阶段清理前"
    stop_automation_executable
    remove_file_if_present "$EXECUTABLE"
    assert_fixed_identity_quick "阶段清理后"
}

sign_and_verify_automation_executable() {
    local actual_team actual_authority assessment signature_info

    assert_fixed_identity_quick "签名前"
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
    assert_fixed_identity_quick "签名后"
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
    # QA-RUNBOOK 要求无论成功、失败、中断还是脚本退出，都必须移除 App 外的自动化程序。
    # 停止失败时更需要移除，否则残留的可执行文件会留在磁盘上；移除失败单独计入退出码。
    remove_file_if_present "$EXECUTABLE" || {
        echo "清理失败：未能移除 App 外自动化程序：$EXECUTABLE" >&2
        cleanup_status=1
    }
    remove_l10n_overrides
    assert_fixed_identity "自动化结束" full || cleanup_status=$?
    set -e
    if [ "$SCRIPT_COMPLETED" != true ] && [ "$status" -eq 0 ]; then
        echo "脚本未走到正常结尾却报告成功（通常是 set -u 未定义变量或被信号中断）；按失败处理。" >&2
        status=1
    fi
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

    assert_fixed_identity_quick "运行 $name 前"
    echo "▸ 运行 BatteryMonitor-UserTest 自动化阶段：${name}"
    set +e
    if [ "$VERBOSE" = "1" ]; then
        "$@" 2>&1 | tee "$log"
        status=${PIPESTATUS[0]}
    else
        # 默认只落盘：阶段日志本来就写在 AutomationLogs 下，再全量打屏是纯重复。
        # 失败时回放尾部，保证不看日志文件也能定位。
        "$@" >"$log" 2>&1
        status=$?
    fi
    set -e
    if [ "$status" -ne 0 ]; then
        echo "$name 失败（exit ${status}），日志：$log" >&2
        echo "--- ${name} 日志尾部 ---" >&2
        # 回放失败不得改写真实退出码：日志文件缺失时 tail 非零会在 set -e 下
        # 抢在 return 之前终止函数，把编译/运行的真实 exit code 换成 1。
        tail -n 40 "$log" >&2 2>/dev/null || true
        echo "--- 日志尾部结束 ---" >&2
        return "$status"
    fi
    assert_fixed_identity_quick "运行 $name 后"
    if [ -n "$(running_pids)" ]; then
        echo "$name 结束后测试 App 仍在运行；停止后续覆盖。" >&2
        return 1
    fi
    echo "  ${name} 通过，BatteryMonitor-UserTest 自动化程序已退出"
}

# 编译输出（Swift 警告、诊断）默认落盘到 AutomationLogs/<阶段>-build.log，
# 失败时回放尾部。之前整个 App 的编译诊断每阶段原样打屏且没有落盘副本。
compile_logged() {
    local name=$1
    shift
    local log="$LOGS/${name}-build.log"
    local status

    set +e
    if [ "$VERBOSE" = "1" ]; then
        "$@" 2>&1 | tee "$log"
        status=${PIPESTATUS[0]}
    else
        "$@" >"$log" 2>&1
        status=$?
    fi
    set -e
    if [ "$status" -ne 0 ]; then
        echo "${name} 编译失败（exit ${status}），日志：$log" >&2
        echo "--- ${name} 编译日志尾部 ---" >&2
        tail -n 40 "$log" >&2 2>/dev/null || true
        echo "--- 日志尾部结束 ---" >&2
        return "$status"
    fi
    if [ -s "$log" ] && [ "$VERBOSE" != "1" ]; then
        echo "  编译诊断已写入：$log"
    fi
}

build_icon_phase() {
    prepare_fixed_app
    echo "▸ 编译 AppIcon 透明度测试（固定名称 BatteryMonitor-UserTest）"
    compile_logged "icon" \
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
    compile_logged "mainmetrics" \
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
    compile_logged "history" \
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
    compile_logged "l10n" \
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
    remove_l10n_overrides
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
    # 阶段结束即清理投毒 fixture，不把污染的语言覆盖留给后续阶段或后续运行。
    remove_l10n_overrides
    echo "  l10n 外部语言包 fixture 已清理"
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
    compile_logged "snapshot" \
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

    # 帮助抽屉折线是唯一一处「点、数值标签、X 轴刻度和牵引线必须互相对齐」的图表，
    # 而断言只能验刻度集合、验不了像素。固定再出一张问号面板快照供人工比对。
    local help_output="$output_dir/help-trend-dark.png"
    run_logged "snapshot" env \
        HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        SNAPSHOT_LANGUAGE="zh-Hans" SNAPSHOT_HEIGHT="760" \
        "$EXECUTABLE" dark "$help_output" 13
    echo "  快照：$help_output"
}

build_menubar_snapshot_phase() {
    local swift_sources=()
    local swift_source

    prepare_fixed_app

    while IFS= read -r -d '' swift_source; do
        swift_sources+=("$swift_source")
    done < <(find "$ROOT/BatteryMonitor" -name "*.swift" ! -name "BatteryMonitorApp.swift" -print0)
    test "${#swift_sources[@]}" -gt 0

    echo "▸ 编译菜单栏视觉快照（固定名称 BatteryMonitor-UserTest）"
    compile_logged "snapshot-menubar" \
        swiftc -O -D BATTERYMONITOR_TESTKIT -target "$TARGET_TRIPLE" \
        -framework IOKit -framework AppKit -framework SwiftUI -framework Charts \
        -o "$EXECUTABLE" \
        "${swift_sources[@]}" \
        "$MENUBAR_SNAPSHOT_MAIN"
    sign_and_verify
}

run_menubar_snapshot_phase() {
    local output_dir="$ROOT/QATests/Run/Snapshots"
    local output="$output_dir/menubar-dark.png"
    mkdir -p "$output_dir"
    build_menubar_snapshot_phase
    run_logged "snapshot-menubar" env \
        HOME="$TEST_HOME" CFFIXED_USER_HOME="$TEST_HOME" \
        BATTERYMONITOR_TEST_RESOURCE_ROOT="$TEST_RESOURCE_ROOT" \
        BATTERYMONITOR_TEST_FIXTURE_ROOT="$TEST_FIXTURE_ROOT" \
        SNAPSHOT_LANGUAGE="zh-Hans" \
        "$EXECUTABLE" dark "$output"
    echo "  快照：$output"
}

run_phase_named() {
    case "$1" in
        icon) run_icon_phase ;;
        mainmetrics) run_main_metrics_phase ;;
        history) run_history_phase ;;
        l10n) run_l10n_phase ;;
        snapshot) run_snapshot_phase ;;
        snapshot-menubar) run_menubar_snapshot_phase ;;
        *)
            echo "内部错误：未实现的阶段 $1" >&2
            return 2
            ;;
    esac
    EXECUTED_PHASES+=("$1")
}

# all 只包含断言型阶段。snapshot 是产物生成型（写 PNG 供人工比对），
# 每次多一次全项目编译且结果需要人看，因此不并入 all，需要时单独运行。
if [ "$PHASE" = all ]; then
    run_phase_named icon
    run_phase_named mainmetrics
    run_phase_named history
    run_phase_named l10n
else
    run_phase_named "$PHASE"
fi

echo
echo "✅ BatteryMonitor-UserTest 自动化测试通过（${PHASE}）"
echo "   实际执行阶段：${EXECUTED_PHASES[*]}"
if [ "$PHASE" = all ]; then
    echo "   未包含：snapshot / snapshot-menubar（产物生成型，需单独运行）"
fi
echo "   同名自动化程序将清理，主 App 保留"
SCRIPT_COMPLETED=true
