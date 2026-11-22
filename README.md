# Codex Quota Battery

一个原生 macOS 菜单栏小工具。百分比和细线显示 Codex 剩余额度，点击可查看各额度窗口和重置倒计时。

## 安装

在 [GitHub Releases](https://github.com/passionate11/codex-quota-battery/releases/latest) 下载 Apple Silicon 版，解压后将 `Codex Quota Battery.app` 拖入「应用程序」并打开。系统需要 macOS 14 或更新版本。

应用调用本机已登录 ChatGPT 账号的 Codex CLI 查询额度。CLI 需要安装在 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 等标准位置。如果 CLI 尚未登录，先在终端运行 `codex login`。

如需登录 Mac 时自动打开，在「系统设置」的登录项中添加此应用。

## 使用

- 每分钟自动查询一次，也可以用详情面板右上角的按钮手动刷新。
- 同时有多个额度窗口时，菜单栏显示剩余比例最低的一项。
- 查询暂时失败时，继续显示上次成功结果。连续 3 次失败后，菜单栏显示 `--%`。

## 从源码构建

安装 Xcode Command Line Tools 后，在仓库目录运行 `./build.sh`。应用会生成到 `build/Codex Quota Battery.app`，架构与构建所用的 Mac 相同。

发布包使用临时签名，未经过 Apple 公证。如果 macOS 阻止打开下载的应用，可以从源码构建。
