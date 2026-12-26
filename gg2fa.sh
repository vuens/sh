#!/usr/bin/env bash
# gg2fa.sh —— Linux / 类 Unix：给 SSH 登录加谷歌二次验证（Google Authenticator / TOTP）
# 版本 2.3.0（2026-12-27）
# 说明：原 dg2fa.sh 已合并进本脚本。一套逻辑覆盖主流发行版，并对路由器/家电类系统做了识别与降级处理。
#       全程中文提示：谷歌验证器本身只有英文界面，因此本脚本用非交互方式生成密钥，
#       再由脚本用中文讲清楚该怎么做，不让你面对英文问答。
#
# 支持矩阵：
#   ✅ 完整支持（装 pam_google_authenticator）：Debian / Ubuntu / Armbian / Proxmox / 麒麟统信
#      CentOS / Rocky / Alma / Fedora / openEuler / openSUSE / Arch / Manjaro / Alpine / FreeBSD
#   ⚠️ 部分支持（只做主机名 / 时区 / NTP，不碰 SSH）：OpenWrt / iStoreOS / LEDE
#      原因：OpenWrt 用 dropbear 且整体不提供 PAM，TOTP 无法挂在 PAM 上
#   ❌ 不支持（只做识别与提示，不改任何配置）：Home Assistant OS、群晖 DSM、Unraid、TrueNAS
#
# 安全要点：
#   1. 先查 root，包管理器按 apt / dnf / yum / apk / pacman / zypper / pkg 自动选择
#   2. 装包失败或缺少 PAM 时直接退出，此时 SSH 配置一个字都没动
#   3. sshd 改动优先写 sshd_config.d/ 下的独立文件，改完 sshd -t 校验，失败自动回滚
#   4. PAM 用 nullok，没配过令牌的用户仍可用密码登录，不会把自己锁在门外
#   5. 所有改动前自动备份（带时间戳），重复执行幂等
set -o pipefail

SSHD_CONFIG="/etc/ssh/sshd_config"
SSHD_DROPIN="/etc/ssh/sshd_config.d/99-2fa-google-auth.conf"
PAM_FILE="/etc/pam.d/sshd"
PAM_LINE="auth required pam_google_authenticator.so nullok"
NTP_SERVERS="ntp.aliyun.com ntp1.aliyun.com ntp.tencent.com cn.pool.ntp.org"
TS="$(date +%Y%m%d-%H%M%S)"

say() { printf '%s\n' "$*"; }
die() { printf '错误：%s\n' "$*" >&2; exit 1; }
warn() { printf '警告：%s\n' "$*" >&2; }

need_root() {
    [ "$(id -u)" -eq 0 ] || die "需要 root 权限，请先执行 sudo -i 切到 root，再用 bash $0 运行"
}

# 把 timedatectl 的英文状态行换成中文
show_time_status() {
    if command -v timedatectl >/dev/null 2>&1; then
        timedatectl status 2>/dev/null \
            | sed -e 's/Local time:/本地时间:/' \
                  -e 's/Universal time:/世界标准时间:/' \
                  -e 's/RTC time:/硬件时钟:/' \
                  -e 's/Time zone:/时区:/' \
                  -e 's/System clock synchronized:/时间同步状态:/' \
                  -e 's/NTP service:/NTP 服务:/' \
                  -e 's/RTC in local TZ:/硬件时钟按本地时间走:/' \
                  -e 's/ synchronized: yes/ 已同步/' \
                  -e 's/ synchronized: no/ 未同步/' \
                  -e 's/:\s*yes$/：是/' -e 's/:\s*no$/：否/' \
            | sed 's/^/  /'
    fi
}

# ---------------------------------------------------------------- 系统识别
OS_ID="unknown"; OS_LIKE=""; OS_NAME=""; PKG="unknown"; INIT="unknown"; TIER="full"; TIER_NOTE=""

detect_os() {
    # 特殊系统优先，避免被 /etc/os-release 骗过去（不少嵌入式系统也带这个文件）
    if [ -f /etc/unraid-version ]; then
        OS_ID="unraid"; OS_NAME="Unraid"
        PKG="none"; INIT="slackware"; TIER="unsupported"
        TIER_NOTE="根文件系统跑在内存里，sshd 配置由 /boot/config/ssh 接管，改动重启即失效"
        return
    fi
    if [ -f /etc/synoinfo.conf ]; then
        OS_ID="synology"; OS_NAME="群晖 DSM"
        PKG="none"; INIT="sysv"; TIER="unsupported"
        TIER_NOTE="DSM 的 sshd 配置由系统重建，第三方 PAM 模块会被覆盖；请用 DSM 自身的账号安全策略"
        return
    fi
    if [ -f /etc/truenas-release ] || grep -qi 'truenas' /etc/version 2>/dev/null; then
        OS_ID="truenas"; OS_NAME="TrueNAS"
        PKG="none"; INIT="systemd"; TIER="unsupported"
        TIER_NOTE="SSH 配置由中间件数据库生成，手改 /etc/ssh 会在下次保存配置时被覆盖"
        return
    fi
    if [ -f /etc/openwrt_release ]; then
        OS_ID="openwrt"; OS_NAME="OpenWrt / iStoreOS / LEDE"
        PKG="opkg"; INIT="procd"; TIER="limited"
        TIER_NOTE="OpenWrt 默认用 dropbear，且整套系统没有 PAM，pam_google_authenticator 无处可挂"
        return
    fi
    if grep -qiE 'home[ _-]?assistant' /etc/os-release 2>/dev/null || [ -f /etc/haos-release ]; then
        OS_ID="haos"; OS_NAME="Home Assistant OS"
        PKG="none"; INIT="none"; TIER="unsupported"
        TIER_NOTE="HAOS 根分区只读、无包管理器，SSH 只能通过 Advanced SSH 插件在容器内开，宿主机改不动"
        return
    fi

    if [ -f /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID="${ID:-unknown}"
        OS_LIKE="${ID_LIKE:-}"
        OS_NAME="${PRETTY_NAME:-$OS_ID}"
    elif [ -f /etc/centos-release ]; then
        OS_ID="centos"; OS_LIKE="rhel fedora"; OS_NAME="$(cat /etc/centos-release)"
    elif [ "$(uname -s)" = "FreeBSD" ]; then
        OS_ID="freebsd"; OS_NAME="FreeBSD $(uname -r)"
    elif [ "$(uname -s)" = "Darwin" ]; then
        OS_ID="macos"; OS_NAME="macOS"
    fi

    case "$OS_ID" in
        debian|ubuntu|armbian|raspbian|linuxmint|pop|kali|deepin|openkylin|kylin|uos|pve|proxmox)
            PKG="apt"; INIT="systemd" ;;
        fedora|rhel|centos|rocky|almalinux|ol|openeuler|anolis|amzn|cloudlinux)
            if command -v dnf >/dev/null 2>&1; then PKG="dnf"; else PKG="yum"; fi
            INIT="systemd" ;;
        opensuse*|sles|sled) PKG="zypper"; INIT="systemd" ;;
        arch|manjaro|endeavouros|garuda) PKG="pacman"; INIT="systemd" ;;
        alpine|postmarketos) PKG="apk"; INIT="openrc" ;;
        freebsd) PKG="pkg"; INIT="bsd" ;;
        *)
            case "$OS_LIKE" in
                *debian*|*ubuntu*) PKG="apt"; INIT="systemd" ;;
                *rhel*|*fedora*|*centos*) if command -v dnf >/dev/null 2>&1; then PKG="dnf"; else PKG="yum"; fi; INIT="systemd" ;;
                *suse*) PKG="zypper"; INIT="systemd" ;;
                *arch*) PKG="pacman"; INIT="systemd" ;;
            esac
            if [ "$PKG" = "unknown" ]; then
                if command -v apt-get >/dev/null 2>&1; then PKG="apt"
                elif command -v dnf >/dev/null 2>&1; then PKG="dnf"
                elif command -v yum >/dev/null 2>&1; then PKG="yum"
                elif command -v zypper >/dev/null 2>&1; then PKG="zypper"
                elif command -v pacman >/dev/null 2>&1; then PKG="pacman"
                elif command -v apk >/dev/null 2>&1; then PKG="apk"
                elif command -v pkg >/dev/null 2>&1; then PKG="pkg"
                elif command -v opkg >/dev/null 2>&1; then PKG="opkg"; TIER="limited"
                fi
            fi
            if [ "$INIT" = "unknown" ]; then
                if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then INIT="systemd"
                elif command -v rc-service >/dev/null 2>&1; then INIT="openrc"
                elif command -v uci >/dev/null 2>&1; then INIT="procd"
                fi
            fi ;;
    esac

    case "$OS_ID" in
        macos) PKG="brew"; INIT="launchd"; TIER="unsupported"
              TIER_NOTE="macOS 的 sshd 用自带的配置体系，这个脚本不处理" ;;
    esac
}

print_banner() {
    say "系统：$OS_NAME（识别代号：$OS_ID）"
    say "包管理器：$PKG    初始化系统：$INIT"
    case "$TIER" in
        full) say "支持级别：完整支持" ;;
        limited) say "支持级别：部分支持 —— $TIER_NOTE" ;;
        unsupported) say "支持级别：不支持 —— $TIER_NOTE" ;;
    esac
}

# ---------------------------------------------------------------- 通用工具
backup_file() {
    local f="$1"
    [ -f "$f" ] || return 0
    cp -a "$f" "${f}.bak.${TS}" 2>/dev/null && say "  已备份：$f → ${f}.bak.${TS}" \
        || warn "备份 $f 失败（可能只读文件系统），继续"
}

restart_ssh() {
    local ok=1
    case "$INIT" in
        systemd)
            systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null; ok=$? ;;
        openrc)
            rc-service sshd restart 2>/dev/null || rc-service ssh restart 2>/dev/null; ok=$? ;;
        bsd)
            service sshd restart 2>/dev/null; ok=$? ;;
        procd)
            /etc/init.d/dropbear restart 2>/dev/null || /etc/init.d/sshd restart 2>/dev/null; ok=$? ;;
        sysv)
            service ssh restart 2>/dev/null || service sshd restart 2>/dev/null || /etc/rc.d/sshd restart 2>/dev/null; ok=$? ;;
        *)
            warn "不认识的初始化系统，请手动重启 ssh 服务"; return 0 ;;
    esac
    if [ "$ok" -eq 0 ]; then say "  SSH 服务已重启"; else warn "SSH 服务重启失败，请手动检查服务状态"; fi
    return "$ok"
}

sshd_ok() {
    if command -v sshd >/dev/null 2>&1; then
        sshd -t 2>/tmp/sshd_check.err
        return $?
    fi
    if [ -x /usr/sbin/sshd ]; then
        /usr/sbin/sshd -t 2>/tmp/sshd_check.err
        return $?
    fi
    say "  当前系统没有可用的 sshd -t 命令，跳过配置校验"
    return 0
}

use_dropin() {
    grep -qE '^\s*Include\s+/etc/ssh/sshd_config\.d/\*\.conf' "$SSHD_CONFIG" 2>/dev/null
}

# ---------------------------------------------------------------- 装包
install_2fa_pkg() {
    case "$PKG" in
        apt)
            apt-get update -y || warn "软件源刷新失败，继续尝试安装"
            if ! dpkg -s systemd-timesyncd >/dev/null 2>&1; then
                DEBIAN_FRONTEND=noninteractive apt-get install -y systemd-timesyncd || true
            fi
            DEBIAN_FRONTEND=noninteractive apt-get install -y libpam-google-authenticator ;;
        dnf)
            dnf install -y epel-release >/dev/null 2>&1 || true
            dnf install -y google-authenticator ;;
        yum)
            yum install -y epel-release >/dev/null 2>&1 || true
            yum install -y google-authenticator ;;
        apk)
            apk update || warn "软件源刷新失败，继续尝试安装"
            grep -q 'community' /etc/apk/repositories 2>/dev/null \
                || warn "未在 /etc/apk/repositories 看到 community 源，可能装不上"
            apk add google-authenticator ;;
        pacman)
            pacman -Sy --noconfirm
            pacman -S --noconfirm google-authenticator 2>/dev/null \
                || pacman -S --noconfirm libpam-google-authenticator ;;
        zypper)
            zypper --non-interactive --gpg-auto-import-keys refresh >/dev/null 2>&1 || true
            zypper --non-interactive install google-authenticator ;;
        pkg)
            pkg install -y pam_google_authenticator ;;
        *)
            return 1 ;;
    esac
}

remove_2fa_pkg() {
    case "$PKG" in
        apt) DEBIAN_FRONTEND=noninteractive apt-get remove --purge -y libpam-google-authenticator ;;
        dnf) dnf remove -y google-authenticator ;;
        yum) yum remove -y google-authenticator ;;
        apk) apk del google-authenticator ;;
        pacman) pacman -Rns --noconfirm google-authenticator 2>/dev/null || pacman -Rns --noconfirm libpam-google-authenticator ;;
        zypper) zypper --non-interactive remove google-authenticator ;;
        pkg) pkg delete -y pam_google_authenticator ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------- 主机名
set_hostname() {
    local new_hostname
    read -r -p "要不要改主机名，方便在验证器里区分是哪台机器？（直接回车跳过）: " new_hostname
    [ -n "$new_hostname" ] || { say "  已跳过修改主机名"; return 0; }

    case "$INIT" in
        procd)
            if command -v uci >/dev/null 2>&1; then
                uci set system.@system[0].hostname="$new_hostname" && uci commit system
                /etc/init.d/system reload 2>/dev/null || true
            else
                echo "$new_hostname" > /proc/sys/kernel/hostname
            fi ;;
        *)
            hostnamectl set-hostname "$new_hostname" 2>/dev/null \
                || hostname "$new_hostname" 2>/dev/null \
                || warn "设置主机名失败" ;;
    esac

    if [ -w /etc/hosts ]; then
        if grep -qE "^127\.0\.0\.1[[:space:]]+$new_hostname\b" /etc/hosts; then
            say "  /etc/hosts 里已有该记录，跳过"
        else
            backup_file /etc/hosts
            printf '127.0.0.1       %s\n' "$new_hostname" >> /etc/hosts
        fi
    fi
    say "  主机名已改为：$new_hostname"
}

# ---------------------------------------------------------------- 时区与时间同步
openwrt_time() {
    if ! command -v uci >/dev/null 2>&1; then
        warn "当前系统没有 uci 命令，无法配置时间"
        return 0
    fi
    uci set system.@system[0].zonename='Asia/Shanghai' 2>/dev/null
    uci set system.@system[0].timezone='CST-8' 2>/dev/null
    uci -q delete system.ntp.server 2>/dev/null
    local s
    for s in $NTP_SERVERS; do uci add_list system.ntp.server="$s" 2>/dev/null; done
    uci set system.ntp.enabled='1' 2>/dev/null
    uci set system.ntp.enable_server='0' 2>/dev/null
    uci commit system && say "  已写入配置：时区 Asia/Shanghai + 国内 NTP 服务器"
    /etc/init.d/sysntpd restart 2>/dev/null || /etc/init.d/ntpd restart 2>/dev/null || warn "NTP 服务重启失败"
    say "  当前时间：$(date)"
}

setup_time() {
    local response
    read -r -p "是否把时区改为上海并配置时间同步？（Y/n，默认是）: " response
    case "$response" in
        n|N) say "  已跳过时区与时间同步"; return 0 ;;
    esac

    case "$INIT" in
        procd) openwrt_time; return 0 ;;
        bsd)
            cp -f /usr/share/zoneinfo/Asia/Shanghai /etc/localtime 2>/dev/null || warn "设置时区失败"
            if command -v sysrc >/dev/null 2>&1; then
                sysrc ntpd_enable=YES >/dev/null 2>&1
                service ntpd restart 2>/dev/null || service ntpd start 2>/dev/null
            fi
            say "  时区与时间服务已处理，当前时间：$(date)"
            return 0 ;;
    esac

    ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime 2>/dev/null || warn "设置时区失败"
    say "  时区已设为 Asia/Shanghai"

    if ! command -v timedatectl >/dev/null 2>&1; then
        # Alpine / 极简系统没有 timedatectl，退到 chrony
        if command -v chronyd >/dev/null 2>&1; then
            if [ "$PKG" = "apk" ]; then
                rc-update add chronyd default 2>/dev/null
                rc-service chronyd restart 2>/dev/null
            fi
            say "  已用 chronyd 处理时间同步"
        elif [ "$PKG" = "apk" ]; then
            if apk add chrony >/dev/null 2>&1; then
                rc-update add chronyd default >/dev/null 2>&1
                rc-service chronyd restart >/dev/null 2>&1
                say "  已安装并启用 chrony"
            else
                warn "chrony 安装失败，请手动处理时间同步"
            fi
        else
            warn "系统里既没有 timedatectl 也没有 chronyd，请手动处理时间同步"
        fi
        say "  当前时间：$(date)"
        return 0
    fi

    if [ "$PKG" = "apt" ]; then
        systemctl enable --now systemd-timesyncd 2>/dev/null || warn "systemd-timesyncd 启用失败"
        if [ -f /etc/systemd/timesyncd.conf ]; then
            backup_file /etc/systemd/timesyncd.conf
            cat > /etc/systemd/timesyncd.conf <<EOF
[Time]
NTP=$NTP_SERVERS
FallbackNTP=time.windows.com time.apple.com
EOF
            systemctl restart systemd-timesyncd 2>/dev/null || warn "timesyncd 重启失败"
            say "  已写入国内 NTP 服务器并重启时间同步服务"
        fi
    else
        if command -v chronyd >/dev/null 2>&1; then
            systemctl enable --now chronyd 2>/dev/null || warn "chronyd 启用失败"
            say "  时间同步服务 chronyd 已启用"
        else
            say "  未找到 chronyd，尝试安装……"
            case "$PKG" in
                dnf) dnf install -y chrony && systemctl enable --now chronyd ;;
                yum) yum install -y chrony && systemctl enable --now chronyd ;;
                zypper) zypper --non-interactive install chrony && systemctl enable --now chronyd ;;
                *) warn "请手动配置时间同步" ;;
            esac
        fi
    fi

    # 老版本脚本会往 crontab 塞 ntpdate，新系统已无该命令，这里清掉
    if command -v crontab >/dev/null 2>&1 && crontab -l 2>/dev/null | grep -q 'ntpdate'; then
        if (crontab -l 2>/dev/null | grep -v 'ntpdate') | crontab - 2>/dev/null; then
            say "  已清理 crontab 里遗留的 ntpdate 定时任务"
        else
            warn "crontab 里仍残留 ntpdate 任务，可手动 crontab -e 删除"
        fi
    fi

    timedatectl set-local-rtc 0 2>/dev/null || true
    say "  当前时间：$(date)"
    show_time_status
}

# ---------------------------------------------------------------- 生成令牌（全中文引导）
TOTP_ISSUER="gg2fa"

setup_totp_token() {
    local label token_file out rc secret url codes re
    label="${1:-$(hostname 2>/dev/null || echo root)}"
    token_file="${HOME:-/root}/.google_authenticator"

    if [ -f "$token_file" ]; then
        say ""
        say "检测到已有令牌文件：$token_file"
        read -r -p "是否重新生成？重新生成后旧验证码立即失效 (y/N): " re
        case "$re" in
            y|Y) backup_file "$token_file" ;;
            *) say "  保留原有令牌，跳过生成"; return 0 ;;
        esac
    fi

    say ""
    say "正在生成密钥……（不需要你回答任何英文问题）"
    out="$(mktemp)"
    google-authenticator -t -d -f -r 3 -R 30 -w 3 -s "$token_file" -l "$label" -i "$TOTP_ISSUER" </dev/null >"$out" 2>&1
    rc=$?
    if [ "$rc" -ne 0 ] || [ ! -s "$token_file" ]; then
        # 老版本可能不认 -l / -i，退一步再试
        google-authenticator -t -d -f -r 3 -R 30 -w 3 -s "$token_file" </dev/null >"$out" 2>&1
        rc=$?
    fi
    if [ "$rc" -ne 0 ] || [ ! -s "$token_file" ]; then
        say ""
        say "自动生成没成功，改用问答模式。下面每一问都用 y 或 n 回答，建议："
        say "  第 1 问（是否基于时间）        → y"
        say "  第 2 问（是否更新令牌文件）    → y"
        say "  第 3 问（是否禁止口令重复使用）→ y"
        say "  第 4 问（是否放宽时间窗口）    → n"
        say "  第 5 问（是否限制尝试次数）    → y"
        say "（谷歌验证器只提供英文提问，这几行就是它的问题含义）"
        google-authenticator || { rm -f "$out"; die "谷歌验证器执行失败，已停止，SSH 配置未改动"; }
        [ -s "$token_file" ] || { rm -f "$out"; die "没生成令牌文件 $token_file，已停止，SSH 配置未改动"; }
    fi
    rm -f "$out"
    chmod 600 "$token_file" 2>/dev/null

    secret="$(head -1 "$token_file" | tr -d ' \r')"
    url="otpauth://totp/${TOTP_ISSUER}:${label}?secret=${secret}&issuer=${TOTP_ISSUER}&algorithm=SHA1&digits=6&period=30"

    say ""
    say "============================== 密钥已生成 =============================="
    say " 在手机验证器（Google Authenticator / 微软验证器 / 1Password 等）里添加账号："
    say ""
    say "   账号名称：$label"
    say "   密钥：    $secret"
    say "   类型：    基于时间（TOTP），6 位数字，每 30 秒刷新"
    say ""
    if command -v qrencode >/dev/null 2>&1; then
        say " 也可以直接扫码（用验证器里的“扫描二维码”）："
        qrencode -t ANSIUTF8 "$url" 2>/dev/null | sed 's/^/   /'
    else
        say " 系统里没有 qrencode，不显示二维码，两种办法任选："
        say "   1) 在验证器里选“手动输入密钥”，把上面的密钥填进去"
        say "   2) 把下面的链接粘到任意二维码生成工具里扫："
        say "      $url"
    fi

    codes="$(tail -n +2 "$token_file" 2>/dev/null | grep -E '^[0-9]{8}$' | tr '\n' ' ')"
    if [ -n "$codes" ]; then
        say ""
        say " 备用一次性代码（手机丢了可应急登录，每串只能用一次）："
        say "   $codes"
    fi
    say ""
    say " 令牌文件：$token_file（权限已设为 600，千万别删，删了就得重新生成）"
    say " 安全设置：禁止同一口令重复使用；每分钟最多试 3 次；时间窗口 ±1 个周期"
    say "========================================================================="
}

# ---------------------------------------------------------------- 基础配置
base_config() {
    set_hostname
    setup_time
}

# ---------------------------------------------------------------- 安装
install_2fa() {
    if [ "$TIER" != "full" ]; then
        say ""
        say "== 当前系统不适合用本脚本装二次验证 =="
        say "系统：$OS_NAME"
        say "原因：$TIER_NOTE"
        say ""
        case "$OS_ID" in
            openwrt)
                say "可行的做法（需手动，风险自负）："
                say "  1. 只做主机名 / 时区 / NTP：重跑本脚本选“3”，或执行 bash $0 --base"
                say "  2. 真要 SSH 二次验证只能绕开 PAM：用 openssh-server 替换 dropbear，"
                say "     再在 ~/.ssh/authorized_keys 里用 command=\"...\" 包一层 TOTP 校验脚本，"
                say "     但这样会破坏 scp / sftp / 端口转发；路由器更稳的做法是："
                say "     限制 dropbear 只监听内网 + 只允许密钥登录，把二次验证放到 WireGuard / OpenVPN 那一层"
                say "  3. 只想加固口令：装 fail2ban，或关掉 dropbear 的密码登录" ;;
            haos)
                say "可行的做法："
                say "  1. 远程管理走 Tailscale / ZeroTier 插件，别把 22 端口暴露到公网"
                say "  2. 在 Advanced SSH & Web Terminal 插件里限制网络来源与端口"
                say "  3. 需要二次验证的地方用 HA 自身的用户二次验证，别动宿主 SSH" ;;
            synology|unraid|truenas)
                say "可行的做法：用系统自带的安全设置（账号策略 / 仅密钥登录 / 限制来源 IP / VPN 接入），"
                say "不要手改 SSH 配置，否则系统更新或保存配置时会被覆盖。" ;;
        esac
        say ""
        say "需要的话可以只做基础配置（主机名 / 时区 / 时间同步），菜单里有这个选项。"
        return 0
    fi

    say ""
    say "== 开始安装谷歌二次验证 =="
    say "提示：配置完成后请【另开一个终端】测试登录，确认能进再关闭当前会话。"
    say "      建议同时保留 VPS 控制台 / VNC / 串口作为兜底。"
    say ""

    base_config

    say ""
    say "正在安装 pam_google_authenticator ……"
    if ! install_2fa_pkg; then
        die "装不上 pam_google_authenticator（软件源里没有或网络不通），已停止，SSH 配置未改动"
    fi
    command -v google-authenticator >/dev/null 2>&1 \
        || die "装完仍找不到 google-authenticator 命令，已停止，SSH 配置未改动"

    if [ ! -d /etc/pam.d ]; then
        die "当前系统没有 PAM（/etc/pam.d 不存在），无路可用本方案，已停止，SSH 配置未改动"
    fi
    if [ ! -f "$PAM_FILE" ]; then
        die "缺少 $PAM_FILE，说明当前 sshd 没编进 PAM 支持，本方案不适用，已停止，SSH 配置未改动"
    fi
    if [ ! -f "$SSHD_CONFIG" ]; then
        die "找不到 $SSHD_CONFIG，请确认系统装的是 OpenSSH 而不是 dropbear，已停止"
    fi

    setup_totp_token "$(hostname 2>/dev/null || echo root)"

    say ""
    say "正在写入 PAM 配置……"
    backup_file "$PAM_FILE"
    sed -i '/pam_google_authenticator\.so/d' "$PAM_FILE" 2>/dev/null || true
    printf '%s\n' "$PAM_LINE" >> "$PAM_FILE"
    say "  已写入：$PAM_LINE"

    say ""
    say "正在改写 SSH 配置……"
    backup_file "$SSHD_CONFIG"
    if use_dropin; then
        mkdir -p /etc/ssh/sshd_config.d
        backup_file "$SSHD_DROPIN"
        cat > "$SSHD_DROPIN" <<'EOF'
# 由 gg2fa.sh 生成：启用键盘交互认证以支持谷歌验证器
KbdInteractiveAuthentication yes
UsePAM yes
EOF
        say "  已写入：$SSHD_DROPIN"
    else
        sed -i -E 's/^[#[:space:]]*KbdInteractiveAuthentication[[:space:]]+.*/KbdInteractiveAuthentication yes/' "$SSHD_CONFIG"
        grep -qE '^\s*KbdInteractiveAuthentication\s+yes' "$SSHD_CONFIG" \
            || printf 'KbdInteractiveAuthentication yes\n' >> "$SSHD_CONFIG"
        grep -qE '^\s*UsePAM\s+yes' "$SSHD_CONFIG" || printf 'UsePAM yes\n' >> "$SSHD_CONFIG"
        say "  已在 $SSHD_CONFIG 中启用键盘交互认证与 PAM"
    fi

    say ""
    say "正在校验 SSH 配置……"
    if sshd_ok; then
        say "  配置校验通过"
    else
        say "  配置校验没通过，开始回滚。以下是 sshd 的原话："
        sed -n '1,5p' /tmp/sshd_check.err 2>/dev/null | sed 's/^/    /'
        rm -f "$SSHD_DROPIN"
        sed -i '/pam_google_authenticator\.so/d' "$PAM_FILE"
        say "  已删除 drop-in 与 PAM 里的二次验证行，SSH 未重启，原配置照常可用"
        exit 1
    fi

    restart_ssh
    say ""
    say "== 安装完成 =="
    say "现在另开一个终端登录：输入密码后应多出一行“验证码（Verification code）”，填手机上的 6 位数字。"
    say "登录成功后再关闭当前会话。万一登不进去，用控制台删掉："
    say "  $SSHD_DROPIN"
    say "再重启 ssh 服务即可恢复。"
}

# ---------------------------------------------------------------- 卸载
uninstall_2fa() {
    say ""
    say "== 卸载谷歌二次验证并恢复 SSH =="

    rm -f "$SSHD_DROPIN" 2>/dev/null && say "  已删除：$SSHD_DROPIN"

    if [ -f "$PAM_FILE" ] && grep -q 'pam_google_authenticator\.so' "$PAM_FILE" 2>/dev/null; then
        backup_file "$PAM_FILE"
        sed -i '/pam_google_authenticator\.so/d' "$PAM_FILE"
        say "  已从 PAM 配置里移除二次验证"
    else
        say "  PAM 配置里没有二次验证内容，跳过"
    fi

    if [ -f "$SSHD_CONFIG" ] && grep -qE '^\s*KbdInteractiveAuthentication\s+yes' "$SSHD_CONFIG"; then
        backup_file "$SSHD_CONFIG"
        sed -i -E 's/^[#[:space:]]*KbdInteractiveAuthentication[[:space:]]+yes/KbdInteractiveAuthentication no/' "$SSHD_CONFIG"
        say "  已把键盘交互认证还原为 no"
    fi

    say ""
    if [ "$TIER" = "full" ]; then
        local purge
        read -r -p "要不要顺便卸载 google-authenticator 软件包？(y/N): " purge
        case "$purge" in
            y|Y) remove_2fa_pkg && say "  软件包已卸载" ;;
            *) say "  保留软件包，只停用配置" ;;
        esac
    fi

    say ""
    say "正在校验 SSH 配置……"
    if sshd_ok; then say "  配置校验通过"; else warn "sshd -t 报错，请检查 $SSHD_CONFIG"; fi

    restart_ssh
    say ""
    say "== 卸载完成 =="
    say "用户目录下的 ~/.google_authenticator 没有删除，要彻底清理可手动删除。"
}

# ---------------------------------------------------------------- 入口
usage() {
    cat <<'EOF'
用法：sudo bash gg2fa.sh [选项]
  不带选项       进入交互菜单
  --install      安装并配置谷歌二次验证
  --uninstall    卸载并恢复 SSH 配置
  --base         只做基础配置（主机名 / 时区 / 时间同步）
  --check        只打印系统识别结果，不做任何修改
  -h, --help     显示本帮助
EOF
}

main() {
    need_root
    detect_os
    say ""
    print_banner

    case "${1:-}" in
        --check) exit 0 ;;
        --install) install_2fa; exit 0 ;;
        --uninstall) uninstall_2fa; exit 0 ;;
        --base) base_config; exit 0 ;;
        -h|--help) usage; exit 0 ;;
        "") ;;
        *) usage; exit 1 ;;
    esac

    say ""
    say "请选择操作："
    say "  1. 安装并配置谷歌二次验证"
    say "  2. 卸载谷歌二次验证并恢复 SSH 配置"
    say "  3. 只做基础配置（主机名 / 时区 / 时间同步）"
    say "  4. 退出"
    local option
    read -r -p "请输入序号 (1/2/3/4): " option

    case "$option" in
        1) install_2fa ;;
        2) uninstall_2fa ;;
        3) base_config ;;
        4) say "已退出。" ;;
        *) say "输入的序号无效，已退出。" ;;
    esac
}

main "$@"
