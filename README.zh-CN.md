<p align="center">
  <img src="Assets.xcassets/AppIcon.appiconset/icon_1024x1024.png" width="128" height="128" alt="Nusto 标志">
</p>

<h1 align="center">Nusto</h1>

<p align="center">
  为长期使用 Claude Code 和 Codex CLI 的开发者打造的 macOS 原生终端。
</p>

<p align="center">
  <a href="README.md">英文版</a>
  ·
  <a href="#编译与运行">编译</a>
  ·
  <a href="#实现状态">状态</a>
  ·
  <a href="docs/smoke-test.md">冒烟测试</a>
</p>

<p align="center">
  <img alt="平台" src="https://img.shields.io/badge/%E5%B9%B3%E5%8F%B0-macOS-0f172a">
  <img alt="语言" src="https://img.shields.io/badge/%E8%AF%AD%E8%A8%80-Swift-f97316">
  <img alt="许可" src="https://img.shields.io/badge/%E8%AE%B8%E5%8F%AF-AGPL--3.0--or--later-22c55e">
  <img alt="状态" src="https://img.shields.io/badge/%E7%8A%B6%E6%80%81-%E5%BC%80%E5%8F%91%E4%B8%AD-38bdf8">
</p>

---

## Nusto 是什么？

Nusto 是一个只面向 macOS 的开源终端多会话工具，服务于 AI 编程工作流。它保留原生 Ghostty 渲染带来的速度和手感，并在终端外层加上一层克制的状态界面，把代理工作中通常不可见的东西展示出来：记忆、上下文、订阅用量和远程会话状态。

一句话：**不用离开终端，也能看见你的 AI 代理内部状态。**

## 核心功能

| 功能 | 作用 |
| --- | --- |
| 记忆星图 | 扫描 Claude 的记忆文件，并渲染成力导向图。可用 `Cmd+Shift+M` 打开，查看节点、固定重要记忆，并通过 `Cmd+Shift+I` 插入记忆引用。 |
| 上下文清单 | 在当前面板底部展示上下文抽屉，包括 token 总量、分类拆分、缓存提示、历史曲线和只读的清理建议。 |
| 额度栏 | 在标题栏显示 Claude 和 Codex 的用量窗口、重置时间和明确的设置齿轮入口。 |
| 远程控制 | 支持已注册的 Mac 通过二维码配对手机、审批配对请求、发布 AI 终端快照，并把安全的手机输入路由回 AI 面板。 |
| 工作区侧栏 | 提供垂直工作区标签，支持悬停展开、固定、重命名、焦点状态、每个 AI 会话的副标题和多窗口。 |
| 原生终端核心 | 承载 libghostty surface，启动用户的 shell，并转发键盘、鼠标、焦点和尺寸变化事件。 |
| 克制视觉系统 | 使用 Tokyo Night 底色、赛博青强调色、HUD 角标、扫描线纹理和聚焦减淡效果。 |

## 为什么还要做一个终端？

大多数终端负责展示进程输出。Nusto 的目标更窄：让开发者长时间运行 AI 编程代理时，能随时看见代理的工作状态。

当你深入使用 Claude Code 或 Codex CLI 时，真正重要的问题往往不是“shell 正在输出什么”，而是“哪些记忆正在参与？”，“这个上下文窗口还剩多少？”，“我是不是快碰到用量限制了？”，“我能不能从另一台设备查看或轻推代理？”。Nusto 把这些问题变成终端里的一级界面，而不是靠猜。

## 界面与快捷键

| 区域 | 快捷键或位置 |
| --- | --- |
| 新建工作区 | `Cmd+N` |
| 新建分屏 | `Cmd+D` |
| 关闭面板 | `Cmd+W` |
| 切换工作区 | `Cmd+1` 到 `Cmd+9` |
| 新建窗口 | `Cmd+Shift+N` |
| 开关上下文清单 | `Cmd+Shift+C` |
| 打开记忆星图 | `Cmd+Shift+M` |
| 插入记忆引用 | `Cmd+Shift+I` |
| 打开命令面板 | `Cmd+K` |
| 固定或取消固定侧栏 | `Cmd+B` |
| 远程状态与配对 | 标题栏天线按钮，或设置 -> Remote |
| 额度设置与详情 | 标题栏用量文字或齿轮按钮 |

## 实现状态

> Nusto v1 正在积极开发。应用已经可以编译和启动，主要产品界面也已存在，但部分底层集成仍以最小可用版本先落地，后续会随着终端桥接能力继续完善。

| 模块 | 状态 |
| --- | --- |
| 窗口外壳、背景透明度、模糊、设置和多窗口 | 可用 |
| 工作区与面板树、持久化、快捷键，以及切换工作区时保持终端不被销毁 | 可用 |
| Claude 与 Codex 额度栏、首次启动安装器、标题栏齿轮和可搜索设置页 | 可用 |
| 远程 Mac 注册、二维码配对、审批界面、只发布 AI 会话、可见文本快照，以及 text/enter/escape 输入路由 | 最小可用 |
| 记忆星图全屏覆盖、项目侧栏、详情面板和保存为记忆流程 | 可用 |
| 可搜索设置 | 覆盖八个面板：General、Appearance、Terminal、Shortcuts、Memory Atlas、Quota、Remote 和 About。 |
| GhosttyTerminalView | 最小可用：承载 libghostty，启动 `$SHELL`，转发核心输入和尺寸变化事件。搜索、输入法组字、图片传输、拖放、键盘复制模式和滚动条界面暂缓。 |
| 前台进程检测 | 进程级可用：用 sysctl 以 1Hz 扫描进程树。每个面板的精确归属等待 Ghostty 暴露 per-surface PTY fd。 |
| token 计数 | 当前使用启发式估算。更强的 tokenizer 或 FFI 路径暂缓。 |
| 向量嵌入 | 当前使用确定性的哈希向量。局部语义嵌入暂缓。 |
| 内联 `@memory` 触发 | `Cmd+Shift+I` 插入已经可用。输入 `@memory ` 后自动弹出仍是脚手架，等待可靠的终端缓冲区读取接口。 |

## 编译与运行

### 环境要求

- macOS 13 或更高版本
- Xcode 15 或更高版本
- `xcodegen`
- Zig，如果你要从源码构建 `GhosttyKit.xcframework`

公开源码树不提交生成后的 `GhosttyKit.xcframework`。打开 Xcode 前，先从 Ghostty 子模块构建：

```sh
git clone <仓库地址>
cd nusto
git submodule update --init --recursive
./scripts/setup.sh
xcodegen generate
open nusto.xcodeproj
```

在 Xcode 中：

1. 选择 `nusto` scheme 和 `My Mac` 目标。
2. 对 `nusto` 和 `nustoTests` 都设置本地签名。
3. 按 `Cmd+R` 运行应用。
4. 按 `Cmd+U` 运行测试。

首次启动时，如果 Nusto 检测到 `~/.claude/` 但没有发现用量追踪器，可能会提示安装一个很小的 Claude statusline helper。这个提示只出现一次，跳过或安装都安全。

## 项目结构

```text
Sources/
  App/         AppDelegate、AppModel、ContentView、NustoApp
  Window/      主窗口控制器、背景控制器、背景视图
  Workspace/   工作区状态、控制器、持久化
  Pane/        面板模型、分屏树、面板树视图
  Terminal/    Ghostty 应用桥接、终端 surface、终端面板
  Sidebar/     侧栏控制器、外壳、AI 副标题、工作区标签行
  Quota/       Claude 与 Codex 解析器、轮询器、界面、安装器
  Remote/      远程协议、注册、配对、会话发布、手机输入路由
  Context/     上下文清单存储、流解析器、tokenizer 脚手架
  Drawer/      底部抽屉外壳、展开清单、历史曲线
  Atlas/       记忆扫描器、解析器、图、布局、界面覆盖层
  Settings/    设置模型、持久化、外观设置
  Aesthetic/   调色板、字体、聚焦减淡、扫描线原语
Tests/         按模块组织的 XCTest
docs/
  ghostty-fork.md
  release-setup.md
  smoke-test.md
```

## 路线图

- 用更强的 tokenizer 路径替换当前启发式 token 估算。
- 用本地语义嵌入替换当前哈希向量。
- 在终端缓冲区可可靠读取后，补齐内联 `@memory` 自动触发。
- 在 Ghostty 暴露所需 PTY 句柄后，完善每个面板的进程归属。
- 在当前 text、enter、escape 输入面之外，继续加固远程控制能力。
- 扩展记忆星图和上下文清单快照的导出、导入流程。

## 参与贡献

项目还处在早期，变化会比较快。最有帮助的贡献包括：问题报告、可复现步骤、布局损坏截图、新 macOS 或 Xcode 版本的构建记录，以及保持产品方向清晰的小补丁：原生终端优先，代理状态可见，视觉噪音要低。

如果准备做较大的改动，请先开 issue 或设计说明，让范围保持清楚。更多说明见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 发布

公开构建通过 GitHub Releases 分发，发布资产会先作为 draft release 上传。Nusto 仍由 `nusto-remote` 决定更新策略；GitHub 只负责托管可下载的 zip/dmg。维护者发布准备见 [docs/release-setup.md](docs/release-setup.md)。

## 许可

Nusto 使用 AGPL-3.0-or-later 许可。见 [LICENSE](LICENSE)。

本仓库包含 Ghostty 子模块，它遵循自己的许可。初始化子模块后可查看 [ghostty/LICENSE](ghostty/LICENSE)。发布资产可能包含由该子模块构建出来的 `GhosttyKit.xcframework`。
