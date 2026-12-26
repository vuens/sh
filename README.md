# BASH 我的脚本仓库

<img src="bg-triangles.svg" alt="svg" width="300"> <img src="bg-triangles.webp" alt="webp" width="300">

[一键换源](https://linuxmirrors.cn/use/)

所有脚本都在 `main` 分支，GitHub 主源、Gitee 镜像同 commit。下面的 curl 命令里把域名换成
`gitee.com/vuens/sh/raw/main` 就能走国内镜像，例如：

```bash
curl -sSL https://gitee.com/vuens/sh/raw/main/dg2fa.sh -o dg2fa.sh
```

脚本都是 root 操作，建议先 `sudo -i` 再执行；改 sshd 的两个脚本都会自动备份、`sshd -t` 校验，校验不过自动回滚。

## 1. gg2fa：Linux 系统 ssh 登录加谷歌二次验证

[特别鸣谢](https://www.infvie.com/ops-notes/google-authenticator-sshd.html)

包含 `dg2fa.sh`（Debian / Ubuntu 专用）和 `gg2fa.sh`（多发行版通用）两个脚本。功能：

- 更改主机名，方便记忆（已有记录不会重复写）
- 时区改为上海并配置时间同步（apt 系用 systemd-timesyncd，RHEL 系用 chrony，不再依赖已废弃的 ntpdate）
- 安装配置 Google Authenticator
- 通过 `/etc/ssh/sshd_config.d/99-2fa-google-auth.conf` 启用键盘交互认证（老系统退回改主配置）
- PAM 用 `nullok`：没配过令牌的用户仍可用密码登录，避免把自己锁在门外
- 支持一键卸载并恢复 ssh 配置

### 1.1 dg2fa.sh

在 Debian 系统上实测通过，Ubuntu 理论可用。

```bash
curl -sSL https://raw.githubusercontent.com/vuens/sh/main/dg2fa.sh -o dg2fa.sh; chmod +x dg2fa.sh; sudo ./dg2fa.sh
```

### 1.2 gg2fa.sh

兼容 Debian、Ubuntu、CentOS、Rocky、Alma 等主流发行版（按 `apt` / `dnf` / `yum` 自动选包管理器）。

```bash
curl -sSL https://raw.githubusercontent.com/vuens/sh/main/gg2fa.sh -o gg2fa.sh; chmod +x gg2fa.sh; sudo ./gg2fa.sh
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

- **2026-12-27（2.0）**
  - `dg2fa.sh` / `gg2fa.sh`：加 root 检查；sshd 改用 drop-in 配置并在重启前 `sshd -t` 校验、失败自动回滚；PAM 改用 `nullok` 防锁死；重复执行幂等；重启 SSH 兼容 `ssh`/`sshd` 两种服务名
  - `gg2fa.sh`：去掉已废弃的 ntpdate，改用 systemd-timesyncd / chrony，并清理老版本留下的 crontab ntpdate 任务；包管理器按 apt / dnf / yum 自动判断
  - `bt512.sh`：加备份、一次 sed 不再出现 `##`、python 语法校验与自动回滚、`--restore` 还原、改用 `bt restart`
  - `gitssh.sh`：支持 GitHub / Gitee / 两者；默认 ed25519；不覆盖已有密钥；剪贴板兼容 wl-copy、pbcopy；分别测试连接
  - README：修正 webp 文件名、统一 curl 命令、补 Gitee 镜像用法
