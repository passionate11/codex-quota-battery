# Codex Quota Battery

一个原生 macOS 菜单栏小工具。左侧显示 Codex 7 天剩余额度，右侧显示 Antigravity Gemini 的 5 小时和 7 天剩余额度。点击可查看各额度窗口和重置倒计时。

## 安装

在 [GitHub Releases](https://github.com/passionate11/codex-quota-battery/releases/latest) 下载 Apple Silicon 版，解压后将 `Codex Quota Battery.app` 拖入「应用程序」并打开。系统需要 macOS 14 或更新版本。

应用调用本机已登录 ChatGPT 账号的 Codex CLI 查询额度。CLI 需要安装在 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 等标准位置。如果 CLI 尚未登录，先在终端运行 `codex login`。

Antigravity 额度使用本机 `agy` 的 `/usage` 命令。请在终端启动 `agy` 并登录 Google 账号。

如需登录 Mac 时自动打开，在「系统设置」的登录项中添加此应用。

## 使用

- Codex 每分钟刷新，Antigravity 每 5 分钟刷新。详情面板右上角的按钮可以手动刷新。
- 两路额度分别缓存。查询暂时失败时继续显示上次成功结果，连续 3 次失败后，相应读数显示 `--%`。

## 从源码构建

安装 Xcode Command Line Tools 后，在仓库目录运行 `./build.sh`。应用会生成到 `build/Codex Quota Battery.app`，架构与构建所用的 Mac 相同。

发布包使用临时签名，未经过 Apple 公证。如果 macOS 阻止打开下载的应用，可以从源码构建。
