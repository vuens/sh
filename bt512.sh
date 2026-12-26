#!/usr/bin/env bash
# bt512.sh —— 小内存 VPS：让宝塔面板跳过「内存不足不允许安装 MySQL 5.6+」的检查
# 版本 2.0.0（2026-12-27）
# 相比 1.0：
#   1. 先查 root、先查文件，找不到就不再往下瞎 sed
#   2. 改之前自动备份 panelPlugin.py（带时间戳）
#   3. 一次 sed 完成注释，不会把同一行注释成 "##"
#   4. 注释后用 python 做语法校验，不通过自动回滚
#   5. 支持 --restore 用最近的备份还原；重启面板改用官方 bt 命令
set -o pipefail

PANEL_FILE="/www/server/panel/class/panelPlugin.py"
PATTERN="self\.check_mem_limit(versionInfo\['mem_limit'\])"
LINES_TO_COMMENT=6
TS="$(date +%Y%m%d-%H%M%S)"

say() { printf '%s\n' "$*"; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

need_root() { [ "$(id -u)" -eq 0 ] || die "需要 root 权限，请用 sudo bash $0"; }

restart_bt() {
    if command -v bt >/dev/null 2>&1; then
        bt restart && say "  宝塔面板已重启（bt restart）"
    elif systemctl restart bt >/dev/null 2>&1; then
        say "  宝塔面板已重启（systemctl restart bt）"
    elif service bt restart >/dev/null 2>&1; then
        say "  宝塔面板已重启（service bt restart）"
    else
        say "  警告：面板重启失败，请手动执行 bt restart"
    fi
}

pick_python() {
    if [ -x /www/server/panel/pyenv/bin/python ]; then
        PYTHON=/www/server/panel/pyenv/bin/python
    elif command -v python3 >/dev/null 2>&1; then
        PYTHON=python3
    elif command -v python >/dev/null 2>&1; then
        PYTHON=python
    else
        PYTHON=""
    fi
}

check_syntax() {
    [ -n "$PYTHON" ] || { say "  提示：没找到 python，跳过语法校验"; return 0; }
    "$PYTHON" -m py_compile "$PANEL_FILE" 2>/tmp/bt512_compile.err
}

restore_latest() {
    local latest
    latest="$(ls -1t "${PANEL_FILE}".bak.* 2>/dev/null | head -n 1)"
    [ -n "$latest" ] || die "没有找到任何备份（${PANEL_FILE}.bak.*）"
    cp -a "$latest" "$PANEL_FILE" && say "  已用 $latest 还原 $PANEL_FILE"
    restart_bt
}

do_patch() {
    [ -f "$PANEL_FILE" ] || die "找不到 $PANEL_FILE，这台机器上可能没装宝塔面板"

    local start_line
    start_line="$(grep -nE "$PATTERN" "$PANEL_FILE" | head -n 1 | cut -d: -f1)"
    [ -n "$start_line" ] || die "没在 $PANEL_FILE 里找到内存检查那一行，可能面板版本已改，脚本不再适用"

    # 已经是注释状态就直接提示，不重复处理
    if sed -n "${start_line}p" "$PANEL_FILE" | grep -qE '^\s*#'; then
        say "内存检查那行已经是注释状态（第 $start_line 行），无需再改。"
        return 0
    fi

    local backup="${PANEL_FILE}.bak.${TS}"
    cp -a "$PANEL_FILE" "$backup" && say "  已备份 -> $backup"

    # 一次性注释 [start, start+5] 区间；已经是 # 开头的行不再加 #
    sed -i "${start_line},$((start_line + LINES_TO_COMMENT - 1)){/^[[:space:]]*#/!s/^/#/}" "$PANEL_FILE"
    say "  已注释第 $start_line 行起共 $LINES_TO_COMMENT 行"

    if check_syntax; then
        say "  语法校验通过"
    else
        say "  语法校验失败，回滚中："
        sed -n '1,5p' /tmp/bt512_compile.err 2>/dev/null | sed 's/^/    /'
        cp -a "$backup" "$PANEL_FILE"
        say "  已还原为备份内容，面板未重启，请把上面的报错反馈给作者"
        exit 1
    fi

    rm -rf "$(dirname "$PANEL_FILE")/__pycache__/panelPlugin"* 2>/dev/null || true
    restart_bt
    say ""
    say "完成。现在回宝塔面板里安装 MySQL 5.6+ 试试，内存检查不会再拦你。"
    say "想撤销可以用：bash $0 --restore"
}

main() {
    need_root
    pick_python

    case "${1:-}" in
        -r|--restore) restore_latest ;;
        -h|--help)
            say "用法：bash bt512.sh            解除宝塔面板的低内存安装限制"
            say "      bash bt512.sh --restore  用最近的备份还原 panelPlugin.py"
            ;;
        *) do_patch ;;
    esac
}

main "$@"
