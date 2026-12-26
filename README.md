# BASH 我的脚本仓库

<img src="bg-triangles.png" alt="bg-triangles" width="320">

低多边形背景图：[矢量原图 bg-triangles.svg](bg-triangles.svg)（可无限放大）。
README 里用 PNG 展示：它不带透明通道，各平台（含 GitHub 暗色主题）都不会给图片垫白底；
`bg-triangles.webp` 仍留在仓库里，需要用 webp 的场合可以拿。

[一键换源](https://linuxmirrors.cn/use/)

所有脚本都在 `main` 分支，GitHub 主源、Gitee 镜像同 commit。下面的 curl 命令里把域名换成
`gitee.com/vuens/sh/raw/main` 就能走国内镜像，例如：

```bash
curl -sSL https://gitee.com/vuens/sh/raw/main/gg2fa.sh -o gg2fa.sh
```

脚本都是 root 操作，建议先 `sudo -i` 再执行；改 sshd 的脚本都会自动备份、`sshd -t` 校验，校验不过自动回滚。

## 1. gg2fa：Linux 系统 ssh 登录加谷歌二次验证

[特别鸣谢](https://www.infvie.com/ops-notes/google-authenticator-sshd.html)

一个脚本通吃主流 Linux 与部分小众系统，按 `apt` / `dnf` / `yum` / `apk` / `pacman` / `zypper` / `pkg`
自动选包管理器（原 `dg2fa.sh` 已合并进来并删除，老命令请改用 `gg2fa.sh`）。功能：

- 更改主机名，方便记忆（已有记录不会重复写）
- 时区改为上海并配置时间同步（不再依赖已废弃的 ntpdate：systemd 系统用 systemd-timesyncd，
  RHEL/SUSE 用 chrony，Alpine 用 chrony，OpenWrt 走 uci 的 sysntpd，FreeBSD 用 ntpd）
- 安装配置 Google Authenticator：**全程中文**。谷歌验证器本体只有英文问答，所以脚本用
  `-t -d -f -r 3 -R 30 -w 3` 参数非交互生成密钥，再用中文告诉你账号名、密钥、二维码、
  备用一次性代码，不需要回答任何英文提问
- 通过 `/etc/ssh/sshd_config.d/99-2fa-google-auth.conf` 启用键盘交互认证（老系统退回改主配置）
- PAM 用 `nullok`：没配过令牌的用户仍可用密码登录，避免把自己锁在门外
- 装包失败或系统没有 PAM 时**直接退出，SSH 配置一个字都不动**
- 支持一键卸载并恢复 ssh 配置

### 支持矩阵

| 系统 | 支持级别 | 说明 |
| --- | --- | --- |
| Debian / Ubuntu / Armbian / Proxmox / 麒麟统信 | ✅ 完整 | apt，装 `libpam-google-authenticator` |
| CentOS / Rocky / Alma / Fedora / openEuler / Amazon Linux | ✅ 完整 | dnf / yum，自动带 EPEL |
| openSUSE / SLES | ✅ 完整 | zypper |
| Arch / Manjaro | ✅ 完整 | pacman |
| Alpine | ✅ 完整 | apk，社区源里的 `google-authenticator` |
| FreeBSD | ✅ 完整 | `pkg install pam_google_authenticator`，`service sshd restart` |
| OpenWrt / iStoreOS / LEDE | ⚠️ 部分 | 只做主机名 / 时区 / NTP；dropbear 且无 PAM，装不了 2FA |
| Home Assistant OS | ❌ 不支持 | 根分区只读、无包管理器，SSH 由插件容器提供 |
| 群晖 DSM / Unraid / TrueNAS / macOS | ❌ 不支持 | 配置由系统接管，手改会被覆盖，只做识别与提示 |

脚本会先打印识别结果和支持级别再动手；不确定当前系统能不能用，先跑 `--check` 看一眼。

### 使用方法

```bash
curl -sSL https://raw.githubusercontent.com/vuens/sh/main/gg2fa.sh -o gg2fa.sh; chmod +x gg2fa.sh; sudo ./gg2fa.sh
```

也支持非交互参数：

```bash
sudo bash gg2fa.sh --check      # 只识别系统，不改任何东西
sudo bash gg2fa.sh --base       # 只做主机名 / 时区 / 时间同步
sudo bash gg2fa.sh --install    # 直接装并配置 2FA
sudo bash gg2fa.sh --uninstall  # 卸载并恢复 SSH 配置
```

> 装完请**另开一个终端**测试登录，确认能进再关掉当前会话；VPS 控制台 / VNC 留作兜底。

## 2. bt512：小内存 VPS 宝塔面板安装 MySQL 5.6+

宝塔面板在小内存机器上会拦掉 MySQL 5.6+ 的安装，脚本把面板里的内存检查注释掉。

```bash
curl -sSL https://raw.githubusercontent.com/vuens/sh/main/bt512.sh -o bt512.sh; chmod +x bt512.sh; sudo bash bt512.sh
```

- 改前自动备份 `panelPlugin.py`（带时间戳）
- 注释后用 python 做语法校验，不通过自动回滚
- 撤销：`sudo bash bt512.sh --restore`（用最近的备份还原）

## 3. gitssh.sh：配置 Git 的 SSH 免密连接

[来源](https://www.cnblogs.com/gupingan/p/18208386)

### 脚本功能

- 设置 Git 全局用户名和邮箱
- 生成 ed25519 SSH 密钥（已有密钥会先问是否复用，不覆盖）
- 把私钥加入 ssh-agent
- 尝试把公钥复制到剪贴板（xclip / wl-copy / pbcopy，都没有就打印出来）
- 给出 GitHub / Gitee 添加公钥的步骤
- 按你选的站点分别 `ssh -T` 测试，并直接告诉你成功还是没通

### 使用方法

```bash
curl -sSL https://raw.githubusercontent.com/vuens/sh/main/gitssh.sh -o gitssh.sh; chmod +x gitssh.sh; ./gitssh.sh
```

## 更新日志

- **2026-12-27（2.5）**
  - 修 GitHub 上背景图露白边：`bg-triangles.webp` 带 ALPH 透明通道，不同渲染器对透明图处理不一致
    （有的会垫白底），看着就像白边；改用无透明通道的 `bg-triangles.png`（960×540，24 位，529KB）
  - PNG 由清理后的 `bg-triangles.svg` 渲染而来，画面与原图一致、四边满幅
- **2026-12-27（2.4）**
  - 修 `bg-triangles.svg` 不显示：根因是 Illustrator 导出的 svg 自带 DOCTYPE（8 个 ENTITY 声明 + 外部 DTD），
    被 Gitee 按纯文本嗅探、`<img>` 里渲染成裂图
  - 清理 svg：去掉 DOCTYPE/ENTITY、空壳 `foreignObject`、多余 `switch` 包装和无用命名空间，
    补上显式宽高，145852B → 143126B；Gitee raw 的 Content-Type 已恢复成 `image/svg+xml`
  - README 改用 webp 作展示图（加载快、渲染稳），svg 作为矢量原图给链接
- **2026-12-27（2.3）**
  - `gg2fa.sh` 全部提示改为中文，包括谷歌验证器的安装环节
  - 谷歌验证器本体只有英文界面：改为 `-t -d -f -r 3 -R 30 -w 3` 非交互生成密钥，
    再由脚本用中文输出账号名 / 密钥 / 二维码（有 qrencode 时渲染）/ 备用一次性代码
  - 装完即生效的安全策略：禁止口令重复使用、每分钟最多 3 次、时间窗口 ±1 周期
  - `timedatectl` 的英文状态行就地翻成中文（本地时间 / 时区 / 时间同步状态 等）
  - 只有 `(y/N)` 这类输入标记保留英文，属于惯例写法
- **2026-12-27（2.2）**
  - `gg2fa.sh` 扩到更多系统：Alpine（apk + OpenRC）、Arch / Manjaro（pacman）、openSUSE（zypper）、FreeBSD（pkg + `service sshd`）
  - 新增系统识别与三级支持标记；OpenWrt / iStoreOS 走 uci 配时区和 NTP，只做基础配置不碰 SSH
  - Home Assistant OS / 群晖 DSM / Unraid / TrueNAS / macOS 识别后明确说明原因和替代方案，不改任何配置
  - 装包前先检查 `/etc/pam.d/sshd` 与 `sshd_config`，缺失就退出，避免在半残环境里把 SSH 改坏
  - 新增 `--check` / `--base` / `--install` / `--uninstall` 非交互参数
- **2026-12-27（2.1）**
  - `dg2fa.sh` 并入 `gg2fa.sh`，只保留一个通用脚本；README 同步改成单脚本说明
- **2026-12-27（2.0）**
  - `gg2fa.sh`：加 root 检查；sshd 改用 drop-in 配置并在重启前 `sshd -t` 校验、失败自动回滚；PAM 改用 `nullok` 防锁死；重复执行幂等；重启 SSH 兼容 `ssh`/`sshd` 两种服务名
  - `gg2fa.sh`：去掉已废弃的 ntpdate，改用 systemd-timesyncd / chrony，并清理老版本留下的 crontab ntpdate 任务；包管理器按 apt / dnf / yum 自动判断
  - `bt512.sh`：加备份、一次 sed 不再出现 `##`、python 语法校验与自动回滚、`--restore` 还原、改用 `bt restart`
  - `gitssh.sh`：支持 GitHub / Gitee / 两者；默认 ed25519；不覆盖已有密钥；剪贴板兼容 wl-copy、pbcopy；分别测试连接
  - README：修正 webp 文件名、统一 curl 命令、补 Gitee 镜像用法
