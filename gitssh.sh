#!/usr/bin/env bash
# gitssh.sh —— 快速配置 Git 的 SSH 免密连接（GitHub / Gitee）
# 版本 2.0.0（2026-12-27）
# 相比 1.0：
#   1. 可选配置 GitHub、Gitee 或两者都要
#   2. 默认生成 ed25519 密钥（比 RSA 短、快，GitHub/Gitee 都支持），已有密钥不覆盖，先问
#   3. 剪贴板兼容 xclip / wl-copy（Wayland）/ pbcopy（macOS）
#   4. 交互输入改用 read -r -p，空值会重新问
#   5. 最后按选择分别测 ssh -T，并给出明确的成功/失败判读
set -o pipefail

say() { printf '%s\n' "$*"; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }

need_git() {
    command -v git >/dev/null 2>&1 || die "没找到 git，请先安装：apt install git / yum install git"
}

ask_nonempty() {
    # $1 提示，$2 结果变量名
    local prompt="$1" var="$2" val=""
    while [ -z "$val" ]; do
        read -r -p "$prompt" val
        [ -n "$val" ] || say "  不能为空，请重新输入。"
    done
    printf -v "$var" '%s' "$val"
}

copy_clipboard() {
    local file="$1"
    if command -v xclip >/dev/null 2>&1; then
        xclip -selection clipboard < "$file" && { say "  公钥已复制到剪贴板（xclip）"; return 0; }
    fi
    if command -v wl-copy >/dev/null 2>&1; then
        wl-copy < "$file" && { say "  公钥已复制到剪贴板（wl-copy）"; return 0; }
    fi
    if command -v pbcopy >/dev/null 2>&1; then
        pbcopy < "$file" && { say "  公钥已复制到剪贴板（pbcopy）"; return 0; }
    fi
    say "  没有可用的剪贴板工具，请手动复制下面的公钥："
    say ""
    cat "$file"
    say ""
    return 1
}

gen_key() {
    local key="$1"
    if [ -f "$key" ]; then
        say "  已存在密钥：$key"
        local reuse
        read -r -p "  直接复用这个密钥？(Y/n): " reuse
        case "$reuse" in
            n|N) die "已取消。如需换新密钥，请先备份并删除 $key 与 ${key}.pub" ;;
        esac
        return 0
    fi
    say "  生成 ed25519 密钥（一路回车即可，可设 passphrase）..."
    ssh-keygen -t ed25519 -C "$email" -f "$key" || die "ssh-keygen 失败"
}

start_agent() {
    if [ -z "${SSH_AGENT_PID:-}" ] || ! ssh-add -l >/dev/null 2>&1; then
        eval "$(ssh-agent -s)" >/dev/null
    fi
    ssh-add "$key_file" >/dev/null 2>&1 && say "  私钥已加入 ssh-agent" \
        || say "  提示：私钥加入 ssh-agent 失败（可能设了 passphrase），推送时按提示输入即可"
}

show_guide() {
    local host="$1"
    case "$host" in
        github)
            say "  GitHub：头像 → Settings → SSH and GPG keys → New SSH key"
            say "          Title 随便写（如 my-vps），Key 里粘贴公钥，Key type 保持 Authentication Key，点 Add SSH key"
            ;;
        gitee)
            say "  Gitee：头像 → 设置 → SSH 公钥 → 添加公钥"
            say "         标题随便写，把公钥整段粘进去，点确定"
            ;;
    esac
}

test_conn() {
    local host="$1" target
    case "$host" in
        github) target="git@github.com" ;;
        gitee)  target="git@gitee.com" ;;
    esac
    say ""
    say "  测试 $host（首次会问是否信任主机，输入 yes 回车）..."
    local out
    out="$(ssh -o StrictHostKeyChecking=accept-new -T "$target" 2>&1)"
    printf '%s\n' "$out" | sed 's/^/    /'
    if printf '%s' "$out" | grep -qiE 'successfully authenticated|Hi .*You.ve successfully|Welcome to Gitee'; then
        say "  ✓ $host 连接成功"
    else
        say "  ✗ $host 连接未通过，检查公钥是否已加到对应站点"
    fi
}

main() {
    need_git
    say "本脚本用于快速配置 Git 的 SSH 免密连接。"
    say ""
    say "要配置哪个站点？"
    say "  1. GitHub"
    say "  2. Gitee"
    say "  3. 两个都要"
    local choice
    read -r -p "请输入选项 (1/2/3，默认 3): " choice
    [ -n "$choice" ] || choice=3

    local hosts=()
    case "$choice" in
        1) hosts=(github) ;;
        2) hosts=(gitee) ;;
        3) hosts=(github gitee) ;;
        *) die "无效选项" ;;
    esac

    say ""
    ask_nonempty "请输入 Git 用户名（提交记录里显示的名字）: " git_username
    ask_nonempty "请输入 Git 邮箱: " git_email
    git config --global user.name "$git_username"
    git config --global user.email "$git_email"
    email="$git_email"
    say "  已写入全局配置：$git_username <$git_email>"

    mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    key_file="$HOME/.ssh/id_ed25519"

    say ""
    gen_key "$key_file"
    start_agent

    say ""
    say "公钥内容（$( [ -f "${key_file}.pub" ] && echo "${key_file}.pub" )）："
    copy_clipboard "${key_file}.pub" || true

    local h
    for h in "${hosts[@]}"; do
        say ""
        show_guide "$h"
    done

    say ""
    read -r -p "在网页上添加完公钥后按回车继续测试连接..." _

    for h in "${hosts[@]}"; do
        test_conn "$h"
    done

    say ""
    say "全部完成。以后 git clone/push 用 SSH 地址即可，例如："
    say "  git clone git@github.com:<用户名>/<仓库>.git"
    say "  git clone git@gitee.com:<用户名>/<仓库>.git"
}

main "$@"
