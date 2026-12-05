# Quota Battery

一个纯原生 Swift / AppKit 编写的轻量 macOS 菜单栏小工具，零第三方依赖、不占 Dock 栏。默认显示 **Antigravity (Gemini)** 的 5 小时和 7 天剩余额度；**Codex (GPT)** 7 天剩余额度作为可选项（默认关闭），可在详情面板底部开关或右键菜单中按需开启。点击菜单栏图标可查看各额度窗口进度条、重置倒计时，以及支持 **`24h / 7天`** 切换的本地**周额度水位格**。

<table>
  <tr>
    <td align="center" valign="top">
      <img src="assets/preview-antigravity.png" width="342" alt="Quota Battery 默认模式（仅 Antigravity，7天水位，浅色外观）" /><br />
      <sub><b>默认模式（仅 Antigravity · 7天水位 · 浅色外观）</b></sub>
    </td>
    <td align="center" valign="top">
      <img src="assets/preview-codex-enabled.png" width="342" alt="Quota Battery 开启 Codex (GPT) 后（24h/7天水位，深色外观）" /><br />
      <sub><b>开启 Codex (GPT) 后（含 24h / 7天水位 · 深色外观）</b></sub>
    </td>
  </tr>
</table>

## 工作原理与隐私说明

- **不读取或提取任何 OAuth Token / 账号凭证**：所有查询均通过本机官方 CLI 自身登录态完成，数据仅保存在本机。
- **Antigravity 默认零额外轮询**：主路径通过 `agy` 官方 `statusLine` 被动同步到本地缓存文件，App 仅监听本地文件变更（同时内置多终端旧窗口防回跳过滤）；只有手动点击详情面板右上角刷新按钮时，才会调用本机 `agy -p /usage --output-format json` 兜底查询一次。
- **周额度水位变化（纯本地记录，零额外请求）**：App 仅把平时已经收到的本地配额读数持久化到 `~/Library/Application Support/local.codex-quota-battery/quota-history.json`，支持 `24h`（8×3 小时）与 `7天` 电池水位格切换、匀速消耗节奏对比以及鼠标悬停查看各时段余量与消耗，不会增加任何额外后端请求。
- **Codex 按需开启 & 活跃门控**：默认关闭且不发起任何进程或请求；开启后通过官方 `codex app-server` 的 `account/rateLimits/read` 接口查询，仅在屏幕解锁且最近 3 分钟内有键鼠或触控输入时每 3 分钟检查一次。

## 安装

系统要求：macOS 14 或更新版本。

### 方式一：从源码构建（推荐，支持 Apple Silicon 与 Intel）

安装 Xcode Command Line Tools（`xcode-select --install`）后，在终端运行：

```bash
git clone https://github.com/passionate11/codex-quota-battery.git
cd codex-quota-battery
./build.sh
cp -R "build/Codex Quota Battery.app" /Applications/
open "/Applications/Codex Quota Battery.app"
```

### 方式二：下载预编译版本

在 [GitHub Releases](https://github.com/passionate11/codex-quota-battery/releases/latest) 下载 Apple Silicon 版 ZIP，解压后将 `Codex Quota Battery.app` 拖入「应用程序」并打开。

> **注意**：发布包使用临时签名（ad-hoc signing），未经过 Apple 公证。如果 macOS 提示应用「已损坏」或阻止打开，可在终端执行一次以下命令清除下载隔离属性，或直接使用方式一从源码构建：
>
> ```bash
> xattr -cr "/Applications/Codex Quota Battery.app"
> ```

如需登录 Mac 时自动启动，可在「系统设置 → 通用 → 登录项」中添加此应用。

## 配置 Antigravity 被动同步（推荐）

先将同步脚本复制到 Antigravity CLI 配置目录并赋予执行权限：

```bash
mkdir -p ~/.gemini/antigravity-cli
cp scripts/agy-statusline-sync.sh ~/.gemini/antigravity-cli/quota-battery-sync.sh
chmod +x ~/.gemini/antigravity-cli/quota-battery-sync.sh
```

### 情况 A：尚未配置自定义 `statusLine`

在 `~/.gemini/antigravity-cli/settings.json` 中添加 `statusLine` 配置：

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.gemini/antigravity-cli/quota-battery-sync.sh",
    "enabled": true,
    "stack_with_default": true
  }
}
```

### 情况 B：已有自定义 `statusline.sh`

无需替换你现有的状态栏脚本，只需在原有脚本读取 `stdin`（例如 `PAYLOAD=$(cat)`）后，顺手转发一次给同步脚本即可：

```sh
QUOTA_LINE=$(printf '%s' "$PAYLOAD" | ~/.gemini/antigravity-cli/quota-battery-sync.sh 2>/dev/null || true)
```

之后正常使用 `agy` 时，CLI 会自动把最新配额推送到本地缓存文件 `~/Library/Application Support/local.codex-quota-battery/antigravity-statusline.json`，Quota Battery 会自动监听并刷新显示。

## 可选：开启 Codex (GPT) 额度

如果你同时使用 ChatGPT / Codex CLI：

1. 确保 `codex` CLI 安装在 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin` 等标准路径，并已在终端运行过 `codex login`。
2. 在 Quota Battery 详情面板底部打开 **「显示 Codex (GPT)」** 开关，或在菜单栏图标上右键勾选即可启用（随时可关）。

## 使用说明

- **左键点击菜单栏图标**：展开/收起额度详情、进度条、重置倒计时与手动刷新按钮。
- **右键点击菜单栏图标**：快捷切换 Codex 显示或退出应用。
- **缓存与容错**：两路额度分别本地缓存；查询暂时失败时继续显示上次成功结果，连续 3 次失败后对应读数显示 `--%`。

## 免责声明与协议

本项目为非官方个人开源工具，与 Google（Antigravity / Gemini）及 OpenAI（Codex / ChatGPT）无任何官方关联。

基于 [MIT License](LICENSE) 开源。
