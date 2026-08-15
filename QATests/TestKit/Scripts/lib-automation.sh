#!/bin/bash
# BatteryMonitor QA 脚本共享函数。只被 source，不单独执行。
#
# 存在理由：run-test-app.sh 与 build-user-test.sh 曾各自维护一份进程查找、优雅停止
# 与工具预检。副本已经语义漂移——两份 running_pids 的匹配范围不同，两处停止逻辑的
# 超时也不同（2 秒 vs 5 秒），于是「测试 App 是否在运行」这一个问题有两个不同答案。
# 这类分歧最终会让两个脚本对同一状态给出相反结论，所以统一放在这里。
#
# 本文件不写 App 包、不改 Bundle 入口、不删除任何东西；调用方负责决定失败时
# return 还是 exit。

# 按可执行路径查找进程。匹配精确命令行与「路径 + 空格 + 参数」两种形式：
# 自动化程序常带参数运行（例如 icon 阶段传七个 PNG 路径），只做精确匹配会漏检，
# 而漏检会让调用方误判路径空闲，进而覆盖一个正在运行的目标。
battery_monitor_running_pids() {
    local expected=$1
    test -n "$expected" || return 0
    ps -axo pid=,command= | awk -v expected="$expected" '
        {
            pid = $1
            sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "", $0)
            if ($0 == expected || index($0, expected " ") == 1) print pid
        }
    '
}

# 发送正常退出信号并轮询等待。绝不升级为强制结束：测试 App 会写持久化数据，
# SIGKILL 可能留下损坏状态。
#   $1 可执行路径  $2 日志用名称  $3 轮询间隔秒（默认 0.25）  $4 轮询次数（默认 20）
# 返回 0 表示已无该进程；返回 1 表示仍在运行，由调用方决定如何处理。
battery_monitor_stop_process() {
    local expected=$1
    local label=${2:-$1}
    local interval=${3:-0.25}
    local attempts=${4:-20}
    local pids pid remaining i

    pids=$(battery_monitor_running_pids "$expected")
    if [ -z "$pids" ]; then
        return 0
    fi

    echo "▸ 正常退出 ${label}（PID: $(echo "$pids" | tr '\n' ' ')）"
    while IFS= read -r pid; do
        [ -n "$pid" ] || continue
        kill -TERM "$pid" 2>/dev/null || true
    done <<<"$pids"

    i=0
    while [ "$i" -lt "$attempts" ]; do
        remaining=$(battery_monitor_running_pids "$expected")
        if [ -z "$remaining" ]; then
            echo "  ${label} 已退出"
            return 0
        fi
        sleep "$interval"
        i=$((i + 1))
    done

    remaining=$(battery_monitor_running_pids "$expected")
    echo "${label} 收到正常退出信号后仍在运行（PID: $(echo "$remaining" | tr '\n' ' ')）。" >&2
    echo "为避免数据损坏，脚本不会强制结束；请人工退出后重试。" >&2
    return 1
}

# 工具预检。两个脚本需要的工具集本来就不同，共享的是检查方式而不是清单。
battery_monitor_require_tools() {
    local tool
    local missing=0
    for tool in "$@"; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            echo "缺少工具：$tool" >&2
            missing=1
        fi
    done
    return "$missing"
}

# 十种 .lproj/InfoPlist.strings 的显示名断言。原先在两个脚本里各有一份副本。
#   $1 Resources 目录  $2 期望名称  $3.. locale 列表
battery_monitor_assert_localized_names() {
    local resources=$1
    local expected=$2
    shift 2
    local locale localized_plist

    for locale in "$@"; do
        localized_plist="$resources/$locale.lproj/InfoPlist.strings"
        test -f "$localized_plist" || {
            echo "缺少 $locale InfoPlist.strings：$localized_plist" >&2
            return 1
        }
        test "$(plutil -extract CFBundleDisplayName raw "$localized_plist")" = "$expected" || {
            echo "$locale CFBundleDisplayName 发生漂移" >&2
            return 1
        }
        test "$(plutil -extract CFBundleName raw "$localized_plist")" = "$expected" || {
            echo "$locale CFBundleName 发生漂移" >&2
            return 1
        }
    done
}
