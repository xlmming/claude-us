# Claude US 1.0

macOS 菜单栏启动器 + 官方 Claude Code CLI 隔离守卫（macOS 14+，Apple Silicon 与 Intel 通用二进制）。

> 交付物为带本地 ad-hoc 签名的通用 DMG，未经过 Apple 公证。安装包不含 Claude 桌面版、官方 CLI、用户配置或登录资料。

## 核心能力与安全边界

- **启动前强制核验**：校验官方签名（Anthropic Team ID `Q6L2SF6YDW`）、拒绝系统代理与公网 IPv6 旁路、同步向 AWS（`checkip.amazonaws.com`）和 Cloudflare（`www.cloudflare.com/cdn-cgi/trace`）发起双独立源出口核验，共用 16 秒结构化截止时间，超时或失败时干净回收全部校验子进程。
- **统一原生窗口与软件更新界面**：`总览`、`文件授权`、`软件更新`、`设置` 四个标签页集中在同一个 `480 × 600` 普通层级窗口（不置顶遮挡其他应用，可自由拖动；从菜单栏展开「总览」后点外部或按 `Esc` 自动收起，拖动或切换标签后作为普通窗口自然切换）：
  - **Claude US 启动器更新**：连接 GitHub Releases（`xlmming/claude-us`），展示最新版本与更新日志，强制核对 `SHA256SUMS`、DMG 签名及解包后应用的双架构签名与辅助组件标识，支持一键原子替换（`RENAME_SWAP`）并自动重启（空闲时自动同步更新 `~/.local/bin/claude`），也支持打开 DMG 手动安装。
  - **官方 Claude Code CLI 隔离更新**：先核验出口，在隔离临时目录（独立 `HOME`、`TMPDIR`、`CLAUDE_CONFIG_DIR`）下载官方最新版并复核出口与官方签名，用户确认后原子放入 `~/.local/share/claude/versions/` 并保持接管，全程不改动当前保护入口、不修改 `~/.claude*` 或 shell 配置文件，保留旧版本随时可切回。
- **一键无损接管与还原**：备份并接管 `~/.local/bin/claude`（不生成外部 `claude-us`，不修改第三方 IDE 配置）；打开 `Claude US` 默认仅驻留菜单栏，绝不自动拉起 `Claude.app`。随时可在设置中一键无损还原。
- **运行环境与文件沙盒隔离**：固定 `America/New_York` 时区、`en_US.UTF-8` 语言与独立的 `Code US Profile` / `US Profile` 目录；拒绝代理与 API/云平台路由覆盖变量，注入 `DISABLE_AUTOUPDATER=1` 并拦截会话内 `update`/`install`；保护与严格模式启用环境变量白名单清洗与 `sandbox-exec` 目录级文件授权沙盒。

## 安装与升级

1. 从 [GitHub Releases](https://github.com/xlmming/claude-us/releases) 下载对应版本的 `Claude-US-1.0-universal.dmg` 与 `SHA256SUMS`。
2. 核对校验和后挂载镜像，将 `Claude US.app` 拖入「应用程序」。
3. 首次打开后，在设置中填入已确认的公网 IPv4 并点击「验证并保存」。
4. 后续升级：点击菜单栏图标打开主窗口并切换到顶部的「软件更新」标签页，即可一键检查并升级 Claude US 启动器或官方 Claude Code CLI。

详细使用说明见 [Packaging/Guide.txt](Packaging/Guide.txt)。

## 从源码构建

在仓库根目录执行。每次构建使用新的私有临时目录：

```zsh
export TMPBUILD="$(mktemp -d /private/tmp/claudeus-release.XXXXXXXX)"
export VERSION="$(/usr/bin/plutil -extract CFBundleShortVersionString raw Sources/Info.plist)"
/usr/bin/python3 -m venv "$TMPBUILD/venv"
"$TMPBUILD/venv/bin/python" -m pip install --require-hashes -r Packaging/requirements.lock
/usr/bin/swift Packaging/Artwork.swift "$TMPBUILD" "$VERSION"
/usr/bin/iconutil -c icns "$TMPBUILD/ClaudeUS.iconset" -o "$TMPBUILD/ClaudeUS.icns"
./Packaging/Build.zsh
./Packaging/Package.zsh
```

## 验证测试

前两组 Swift 测试、生命周期模拟和应用更新测试不需要真实账号。首次安装测试与 CLI 模式测试需要本机已有官方 Claude Code 与出口配置，全部在 `$TMPBUILD` 临时用户目录中执行，不会改动真实入口或配置。

执行升级测试前，先复制一份已安装的旧版辅助程序到 `$TMPBUILD/old-claude-us`：

```zsh
cp "/Applications/Claude US.app/Contents/Helpers/claude-us" "$TMPBUILD/old-claude-us"
```

按以下顺序执行全部 14 项测试：

```zsh
./Tests/file-access.zsh
swiftc -swift-version 5 Sources/{Core,CheckProcess,CodeState,FileAccess,CLIRetry}.swift Tests/Retry.swift -o "$TMPBUILD/retry-test"
"$TMPBUILD/retry-test"
/usr/bin/python3 -B Tests/GateLifecycle.py
./Tests/verify-image.zsh
/usr/bin/python3 -B Tests/guard-negative.py
/usr/bin/python3 -B Tests/retry-gate.py
/usr/bin/python3 -B Tests/Profile.py
/usr/bin/python3 -B Tests/CallerProfile.py
/usr/bin/python3 -B Tests/NativeModes.py
/usr/bin/python3 -B Tests/Integration.py
./Tests/upgrade.zsh "$TMPBUILD/old-claude-us"
./Tests/cli-update.zsh
./Tests/app-update.zsh
```

## 开源协议

[MIT](LICENSE)
