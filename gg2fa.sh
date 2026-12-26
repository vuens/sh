#!/usr/bin/env bash
# gg2fa.sh —— Linux：给 SSH 登录加 Google 二次验证（TOTP）
# 版本 2.1.0（2026-12-27）
# 说明：原 dg2fa.sh（Debian 专用）已合并进本脚本，一套逻辑适配 Debian / Ubuntu / CentOS / Rocky / Alma 等
#       apt 系用 systemd-timesyncd，RHEL 系用 chrony，不再依赖已废弃的 ntpdate。
# 安全要点：
#   1. 先查 root；包管理器按 apt / dnf / yum 自动选择
#   2. sshd 改动写 /etc/ssh/sshd_config.d/ 下的独立文件，改完 sshd -t 校验，失败自动回滚
#   3. PAM 用 nullok，没配过令牌的用户仍可用密码登录，不会把自己锁在门外
#   4. 所有改动前自动备份（带时间戳），重复执行幂等
set -o pipefail

SSHD_CONFIG="/etc/ssh/sshd_config"
SSHD_DROPIN="/etc/ssh/sshd_config.d/99-2fa-google-auth.conf"
PAM_FILE="/etc/pam.d/sshd"
PAM_LINE="auth required pam_google_authenticator.so nullok"
TS="$(date +%Y%m%d-%H%M%S)"

say() { printf '%s\n' "$*"; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }
need_root() { [ "$(id -u)" -eq 0 ] || die "需要 root 权限，请用 sudo -i 后重跑，或 sudo bash $0"; }

detect_os() {
    OS_ID="unknown"
    OS_LIKE=""
    if [ -f /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID="${ID:-unknown}"
        OS_LIKE="${ID_LIKE:-}"
    elif [ -f /etc/centos-release ]; then
        OS_ID="centos"
    fi
    case "$OS_ID $OS_LIKE" in
        *debian*|*ubuntu*) PKG="apt" ;;
        *fedora*|*rhel*|*centos*|*rocky*|*almalinux*)
            if command -v dnf >/dev/null 2>&1; then PKG="dnf"; else PKG="yum"; fi ;;
        *)
            if command -v apt-get >/dev/null 2>&1; then PKG="apt"
            elif command -v dnf >/dev/null 2>&1; then PKG="dnf"
            elif command -v yum >/dev/null 2>&1; then PKG="yum"
            else PKG="unknown"; fi ;;
    esac
    say "检测到系统：$OS_ID（包管理器：$PKG）"
}

backup_file() {
    local f="$1"
    [ -f "$f" ] || return 0
    cp -a "$f" "${f}.bak.${TS}" && say "  已备份 $f -> ${f}.bak.${TS}"
}

restart_ssh() {
    if systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null; then
        say "  SSH 服务已重启"
        return 0
    fi
    if service ssh restart 2>/dev/null || service sshd restart 2>/dev/null; then
        say "  SSH 服务已重启（service）"
        return 0
    fi
    say "  警告：SSH 重启失败，请手动检查 systemctl status ssh"
    return 1
}

use_dropin() {
    grep -qE '^\s*Include\s+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_CONFIG" 2>/dev/null
}

install_pkg() {
    case "$PKG" in
        apt)
            apt-get update -y || say "  警告：apt-get update 失败，继续尝试安装"
            if ! dpkg -s systemd-timesyncd >/dev/null 2>&1; then
                DEBIAN_FRONTEND=noninteractive apt-get install -y systemd-timesyncd || true
            fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y libpam-google-authenticator
            ;;
        dnf)
            dnf install -y epel-release >/dev/null 2>&1 || true
            dnf install -y google-authenticator
            ;;
        yum)
            yum install -y epel-release >/dev/null 2>&1 || true
            yum install -y google-authenticator
            ;;
        *)
            return 1 ;;
    esac
}

remove_pkg() {
    case "$PKG" in
        apt) DEBIAN_FRONTEND=noninteractive apt-get remove --purge -y libpam-google-authenticator ;;
        dnf) dnf remove -y google-authenticator ;;
        yum) yum remove -y google-authenticator ;;
    esac
}

set_hostname() {
    local new_hostname
    read -r -p "修改主机名，方便区分记忆（直接回车跳过）: " new_hostname
    [ -n "$new_hostname" ] || { say "  跳过修改主机名"; return 0; }
    hostnamectl set-hostname "$new_hostname" || say "  警告：hostnamectl 执行失败"
    if grep -qE "^127\.0\.0\.1\s+$new_hostname\b" /etc/hosts; then
        say "  /etc/hosts 已有该主机名记录，跳过"
    else
        backup_file /etc/hosts
        printf '127.0.0.1       %s\n' "$new_hostname" >> /etc/hosts
        say "  已写入 /etc/hosts"
    fi
    say "  主机名修改完成：$new_hostname"
}

setup_time() {
    local response
    read -r -p "是否修改时区为上海并配置时间同步？(Y/n，默认 y): " response
    case "$response" in
        n|N) say "  跳过时区与时间同步"; return 0 ;;
    esac

    ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
    say "  时区已设为 Asia/Shanghai"

    if ! command -v timedatectl >/dev/null 2>&1; then
        say "  当前系统没有 timedatectl，跳过时间同步配置"
        return 0
    fi

    if [ "$PKG" = "apt" ]; then
        systemctl enable --now systemd-timesyncd 2>/dev/null || say "  警告：systemd-timesyncd 启用失败"
        if [ -f /etc/systemd/timesyncd.conf ]; then
            backup_file /etc/systemd/timesyncd.conf
            cat > /etc/systemd/timesyncd.conf <<'EOF'
[Time]
NTP=ntp.aliyun.com ntp1.aliyun.com ntp.tencent.com cn.pool.ntp.org
FallbackNTP=time.windows.com time.apple.com
EOF
            systemctl restart systemd-timesyncd 2>/dev/null || say "  警告：timesyncd 重启失败"
            say "  已写入国内 NTP 服务器并重启 timesyncd"
        fi
    else
        if command -v chronyd >/dev/null 2>&1; then
            systemctl enable --now chronyd 2>/dev/null || say "  警告：chronyd 启用失败"
            say "  chronyd 已启用"
        else
            say "  未找到 chronyd，尝试安装..."
            case "$PKG" in
                dnf) dnf install -y chrony && systemctl enable --now chronyd ;;
                yum) yum install -y chrony && systemctl enable --now chronyd ;;
            esac || say "  警告：chrony 安装失败，请手动处理时间同步"
        fi
    fi

    # 老版本 gg2fa/dg2fa 会往 crontab 里塞 ntpdate，新系统已无该命令，这里清掉
    if crontab -l 2>/dev/null | grep -q 'ntpdate'; then
        backup_file /var/spool/cron/root
        (crontab -l 2>/dev/null | grep -v 'ntpdate') | crontab - 2>/dev/null \
            && say "  已清理 crontab 里的 ntpdate 定时任务" \
            || say "  提示：crontab 里仍残留 ntpdate 任务，可手动 crontab -e 删除"
    fi

    timedatectl set-local-rtc 0 2>/dev/null || true
    say "  当前时间：$(date)"
    timedatectl status 2>/dev/null | sed 's/^/  /' || true
}

install_2fa() {
    say ""
    say "== 开始安装 Google Authenticator =="
    say "注意：配置完成后请【另开一个终端】测试登录，确认能进再关闭当前会话。"
    say "      建议同时保留 VPS 控制台 / VNC 作为兜底。"
    say ""

    set_hostname
    setup_time

    say ""
    say "安装 libpam-google-authenticator..."
    if ! install_pkg; then
        die "无法安装 libpam-google-authenticator（未识别的系统或源不可用），已停止（ssh 配置未改动）"
    fi
    command -v google-authenticator >/dev/null 2>&1 \
        || die "安装后仍找不到 google-authenticator，已停止（ssh 配置未改动）"

    say ""
    say "接下来是 google-authenticator 的交互配置，建议这样回答："
    say "  1) 基于时间的令牌（time-based） -> y，然后用验证器 App 扫码"
    say "  2) 在用户目录更新验证文件      -> y"
    say "  3) 禁止同一口令重复使用        -> y"
    say "  4) 延长口令有效期（时间窗口）  -> n（时间同步正常就别开）"
    say "  5) 限制尝试次数                -> y"
    say ""
    google-authenticator || die "google-authenticator 未正常结束，已停止（ssh 配置未改动）"

    say ""
    say "改写 PAM 配置..."
    backup_file "$PAM_FILE"
    # 先删掉旧脚本可能留下的同类行，再追加一次，保证幂等
    sed -i '/pam_google_authenticator\.so/d' "$PAM_FILE" 2>/dev/null || true
    printf '%s\n' "$PAM_LINE" >> "$PAM_FILE"
    say "  已写入：$PAM_LINE"

    say ""
    say "改写 sshd 配置..."
    backup_file "$SSHD_CONFIG"
    if use_dropin; then
        mkdir -p /etc/ssh/sshd_config.d
        backup_file "$SSHD_DROPIN"
        cat > "$SSHD_DROPIN" <<'EOF'
# 由 gg2fa.sh 生成：启用键盘交互认证以支持 Google Authenticator
KbdInteractiveAuthentication yes
UsePAM yes
EOF
        say "  已写入 $SSHD_DROPIN"
    else
        # 老系统没有 Include：退回改主配置，只动这个开关
        sed -i -E 's/^[#[:space:]]*KbdInteractiveAuthentication[[:space:]]+.*/KbdInteractiveAuthentication yes/' "$SSHD_CONFIG"
        grep -qE '^\s*KbdInteractiveAuthentication\s+yes' "$SSHD_CONFIG" \
            || printf 'KbdInteractiveAuthentication yes\n' >> "$SSHD_CONFIG"
        say "  已在 $SSHD_CONFIG 中启用 KbdInteractiveAuthentication"
    fi

    say ""
    say "校验 sshd 配置..."
    if sshd -t 2>/tmp/sshd_check.err; then
        say "  配置校验通过"
    else
        say "  配置校验失败，正在回滚："
        sed -n '1,5p' /tmp/sshd_check.err | sed 's/^/    /'
        rm -f "$SSHD_DROPIN"
        sed -i '/pam_google_authenticator\.so/d' "$PAM_FILE"
        say "  已删除 drop-in 与 PAM 行，SSH 未重启，原配置保持可用"
        exit 1
    fi

    restart_ssh
    say ""
    say "== 安装完成 =="
    say "现在另开一个终端 ssh 登录：应提示输入验证码（Verification code）。"
    say "登录成功后再关闭当前会话；万一失败，用控制台删掉 $SSHD_DROPIN 并 systemctl restart ssh。"
}

uninstall_2fa() {
    say ""
    say "== 卸载 Google Authenticator 并恢复 SSH =="

    rm -f "$SSHD_DROPIN" && say "  已删除 $SSHD_DROPIN"

    if grep -q 'pam_google_authenticator\.so' "$PAM_FILE" 2>/dev/null; then
        backup_file "$PAM_FILE"
        sed -i '/pam_google_authenticator\.so/d' "$PAM_FILE"
        say "  已从 PAM 移除二次验证"
    else
        say "  PAM 里没有二次验证配置，跳过"
    fi

    if [ -f "$SSHD_CONFIG" ]; then
        backup_file "$SSHD_CONFIG"
        sed -i -E 's/^[#[:space:]]*KbdInteractiveAuthentication[[:space:]]+yes/KbdInteractiveAuthentication no/' "$SSHD_CONFIG"
        say "  已把 KbdInteractiveAuthentication 还原为 no"
    fi

    say ""
    read -r -p "是否卸载 google-authenticator 软件包？(y/N): " purge
    case "$purge" in
        y|Y) remove_pkg && say "  软件包已卸载" ;;
        *) say "  保留软件包，仅停用配置" ;;
    esac

    say ""
    say "校验 sshd 配置..."
    sshd -t && say "  配置校验通过" || say "  警告：sshd -t 报错，请检查 /etc/ssh/sshd_config"

    restart_ssh
    say ""
    say "== 卸载完成 =="
    say "用户目录下的 ~/.google_authenticator 未删除，如需彻底清理可手动删除。"
}

main() {
    need_root
    detect_os

    say ""
    say "请选择操作："
    say "  1. 安装并配置 Google Authenticator"
    say "  2. 卸载 Google Authenticator 并恢复 SSH 配置"
    say "  3. 退出"
    local option
    read -r -p "请输入选项 (1/2/3): " option

    case "$option" in
        1) install_2fa ;;
        2) uninstall_2fa ;;
        3) say "退出。" ;;
        *) say "无效选项，退出。" ;;
    esac
}

main "$@"
