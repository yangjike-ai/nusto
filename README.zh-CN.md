<p align="center">
  <img src="Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png" width="128" height="128" alt="Nusto 标志">
</p>

<h1 align="center">Nusto</h1>

<p align="center">
  为长期使用 Claude Code、Codex CLI 和 Grok Build 的开发者打造的 macOS 原生终端。
</p>

<p align="center">
  <a href="https://nusto-remote.alibaba-inc.com/marketing/"><strong>nusto-remote.alibaba-inc.com/marketing</strong></a>
  ·
  <a href="README.md">English</a>
  ·
  <a href="https://github.com/yangjike-ai/nusto">GitHub</a>
  ·
  <a href="https://nusto-remote.alibaba-inc.com/marketing/">下载</a>
  ·
  <a href="#从源码编译">编译</a>
  ·
  <a href="#实现状态">状态</a>
</p>

<p align="center">
  <a href="https://nusto-remote.alibaba-inc.com/marketing/"><img alt="官网" src="https://img.shields.io/badge/website-marketing-38bdf8"></a>
  <img alt="平台" src="https://img.shields.io/badge/%E5%B9%B3%E5%8F%B0-macOS-0f172a">
  <img alt="语言" src="https://img.shields.io/badge/%E8%AF%AD%E8%A8%80-Swift-f97316">
  <img alt="许可" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF-AGPL--3.0--or--later-22c55e">
  <img alt="状态" src="https://img.shields.io/badge/%E7%8A%B6%E6%80%81-%E5%BC%80%E5%8F%91%E4%B8%AD-38bdf8">
</p>

<p align="center">
  <img src="imgs/hero.png" alt="Nusto 演示——记忆星图、上下文清单、用量条覆盖在原生终端之上" width="900">
</p>

---

## 看清你的 AI 代理在做什么

Nusto 是一个只面向 macOS 的开源终端多会话工具，服务于 AI 编程工作流。表层是原生 [Ghostty](https://ghostty.org/) 渲染带来的速度与手感，底层是一层克制的 HUD，把代理工作中通常不可见的东西摊到桌面上：记忆、上下文、订阅用量、远程会话状态。

> **终端是基操，CLI 可视才是 Nusto。**

当你深入使用 Claude Code、Codex CLI 或 Grok Build CLI（命令：`grok`）时，真正重要的问题往往不是 *"shell 正在输出什么"*，而是：哪些记忆正在生效、上下文还剩多少、是不是快碰到用量上限、能不能从另一台设备查看代理。Nusto 把这些问题做成一级界面，而不是靠猜。

→ 访问 **[nusto-remote.alibaba-inc.com/marketing](https://nusto-remote.alibaba-inc.com/marketing/)** 查看截图、完整功能展示和最新版本。

## 核心功能

### 记忆星图 — *AI 记忆可视化。*

Nusto 扫描受支持代理的记忆文件，包括 Grok Build 的全局与工作区记忆，并以只读方式渲染为力导向图。`⌘⇧M` 打开，查看节点、固定重要记忆，`⌘⇧I` 在 prompt 里直接插入引用——不需要离开终端。按项目隔离。

### 上下文 & 用量 — *每个 token 花在哪都看得见。*

每个面板底部有 **上下文清单** 抽屉：token 总量、分类拆分、缓存命中、历史曲线，以及只读的清理建议（`⌘⇧C` 开关）。标题栏的 **用量条** 按 provider 的真实账期展示数据。Grok Build 账号用量属于实验性、显式授权能力，不会用虚构的 `5h` 数据兜底。

### 远程控制 — *手机上也能操作终端。*

用二维码配对 iPhone。看见 AI 终端正在做什么、记得什么、上下文还剩多少。安全地回传输入：文本、回车、转义——只对 AI 面板生效。每次绑定都需要 Mac 端审批。

### 里子要硬，面子要淡 — *基于 Ghostty。为消失而设计。*

底层是真正的 macOS 原生终端：原生渲染、原生输入、原生速度。Tokyo Night 底色、赛博青强调色、细微 scan-line 纹理、聚焦减淡——界面让位给你的工作。

## 安装

**推荐方式**：从 **[nusto-remote.alibaba-inc.com/marketing](https://nusto-remote.alibaba-inc.com/marketing/)** 下载最新的 `.dmg`。

**环境要求**：macOS 13 或更高 · Intel & Apple 芯片

首次启动检测到受支持 CLI 后，Nusto 可能提供对应的辅助能力。Grok Build 的会话状态跟踪与实验性账号用量读取是两个独立、默认关闭的权限；选择“暂不”后不再打扰，两个开关仍可随时在设置中启用。

Grok 的启动命令、`GROK_HOME`、隐私边界、Remote 兼容策略与当前限制见 [Grok Build 集成说明](docs/grok-build.md)。

## 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 新建工作区 | `⌘N` |
| 新建分屏 | `⌘D` |
| 关闭面板 | `⌘W` |
| 切换工作区 | `⌘1` – `⌘9` |
| 新建窗口 | `⌘⇧N` |
| 开关上下文清单 | `⌘⇧C` |
| 打开记忆星图 | `⌘⇧M` |
| 插入记忆引用 | `⌘⇧I` |
| 打开命令面板 | `⌘K` |
| 固定/取消固定侧栏 | `⌘B` |
| 远程状态/配对 | 标题栏天线按钮 · 设置 → Remote |
| 用量设置/详情 | 标题栏用量条 · 齿轮按钮 |

## 从源码编译

### 环境要求

- macOS 13 或更高版本
- Xcode 15 或更高版本
- `xcodegen`，仅在你想从 `project.yml` 重新生成 `nusto.xcodeproj` 时需要

仓库已经包含 `GhosttyKit.xcframework`，普通本地构建**不需要** Zig 工具链。如果想从 Ghostty 子模块重新构建框架，请阅读 [docs/ghostty-fork.md](docs/ghostty-fork.md)。

```sh
git clone https://github.com/yangjike-ai/nusto.git
cd nusto
open nusto.xcodeproj
```

在 Xcode 中：

1. 选择 `nusto` scheme 和 `My Mac` 目标。
2. 对 `nusto` 和 `nustoTests` 都设置本地签名。
3. 按 `⌘R` 运行应用。
4. 按 `⌘U` 运行测试。

人工冒烟测试清单见 [docs/smoke-test.md](docs/smoke-test.md)。

## 实现状态

> Nusto v1 正在积极开发。应用已经可以编译和启动，主要产品界面也已存在，但部分底层集成仍以最小可用版本先落地，会随着终端桥接能力继续完善。

| 模块 | 状态 |
| --- | --- |
| 窗口外壳、背景透明度、模糊、设置、多窗口 | 可用 |
| 工作区与面板树、持久化、快捷键、切换工作区时保持终端不被销毁 | 可用 |
| Claude、Codex、Kimi 用量与显式授权的 Grok Build 账号账期、可搜索设置页 | 可用 |
| 远程 Mac 注册、二维码配对、审批界面、只发布 AI 会话、text/enter/escape 输入路由 | 最小可用 |
| 记忆星图全屏覆盖、项目侧栏、详情面板、保存为记忆流程 | 可用 |
| 可搜索设置（General、Appearance、Terminal、Shortcuts、Memory Atlas、Quota、Remote、About） | 可用 |
| `GhosttyTerminalView` | 最小可用——搜索、输入法组字、图片传输、拖放、复制模式、滚动条界面暂缓 |
| 前台进程检测 | 进程级（1Hz sysctl 扫描）；每个面板的精确归属等待 Ghostty 暴露 per-surface PTY fd |
| token 计数 | 启发式估算；更强的 tokenizer / FFI 路径暂缓 |
| 向量嵌入 | 确定性哈希向量；本地语义嵌入暂缓 |
| 内联 `@memory` 触发 | 手动 `⌘⇧I` 可用；自动弹出等待可靠的终端缓冲区读取接口 |

## 项目结构

```text
Sources/
  App/         AppDelegate、AppModel、ContentView、NustoApp
  Window/      主窗口控制器、背景控制器、背景视图
  Workspace/   工作区状态、控制器、持久化
  Pane/        面板模型、分屏树、面板树视图
  Terminal/    Ghostty 应用桥接、终端 surface、终端面板
  Sidebar/     侧栏控制器、外壳、AI 副标题、工作区标签行
  Quota/       各 provider 解析器、轮询器、界面与显式授权安装器
  Remote/      远程协议、注册、配对、会话发布、手机输入路由
  Context/     上下文清单存储、流解析器、tokenizer 脚手架
  Drawer/      底部抽屉外壳、展开清单、历史曲线
  Atlas/       记忆扫描器、解析器、图、布局、界面覆盖层
  Settings/    设置模型、持久化、外观设置
  Aesthetic/   调色板、字体、聚焦减淡、扫描线原语
Tests/         按模块组织的 XCTest
docs/          文档、冒烟测试、设计文档、计划
imgs/          README 头图（PNG / GIF）
```

## 路线图

- 用更强的 tokenizer 路径替换当前启发式 token 估算。
- 用本地语义嵌入替换当前哈希向量。
- 终端缓冲区可可靠读取后，补齐内联 `@memory` 自动触发。
- Ghostty 暴露所需 PTY 句柄后，完善每个面板的进程归属。
- 在 text、enter、escape 之外，继续加固远程控制能力。
- 扩展记忆星图和上下文清单快照的导出、导入流程。

## 参与贡献

项目还处在早期，变化会比较快。最有帮助的贡献：问题报告、可复现步骤、布局损坏截图、新 macOS / Xcode 版本的构建记录，以及保持产品方向清晰的小补丁——**原生终端优先，代理状态可见，视觉噪音要低。**

如果准备做较大的改动，请先开 issue 或设计说明，让范围保持清楚。

## 许可

Nusto 使用 **AGPL-3.0-or-later** 许可。具体说明见源文件头部。

本仓库包含 Ghostty 子模块，遵循它自己的 MIT 许可，见 [ghostty/LICENSE](ghostty/LICENSE)。预编译的 `GhosttyKit.xcframework` 由该子模块构建而来。
