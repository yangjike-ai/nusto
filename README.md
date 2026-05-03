# nusto

**[English](#english) · [中文](#中文)**

A macOS-only terminal multiplexer for users who live inside Claude Code and Codex CLI.
Sci-fi-restrained aesthetic. Open source. AGPL-3.0.

> Status: **v1 in active development.** All five implementation plans are committed,
> the app builds and launches cleanly, but several pieces are still scaffolding —
> see [Implementation status](#implementation-status) below.

---

## English

### What it is

nusto is a native macOS terminal app built around three "see your AI agent's
internal state" features that other terminals don't surface:

| | Feature | What it shows |
|---|---|---|
| **A** | **Memory Atlas** | A force-directed graph of every `*.md` under `~/.claude/`. ⌘⇧M opens the full overlay; `@memory` inside a pane brings up an inline picker. |
| **E** | **Context Inventory** | A bottom drawer per pane: live token count, category breakdown (system / files / tool calls / messages), and read-only eviction hints. |
| **L** | **Quota Bar** | A compact strip in the title bar showing your Claude 5h / 7d and Codex usage windows. Hover for reset times; click for the Settings → Quota tab. |

Around them: vertical workspace tabs (Zen-style hover-expand sidebar), 4-pane
splits per workspace, focus-dim on unfocused panes, configurable window
opacity / blur via Settings → Appearance.

### Why another terminal

cmux already exists and nusto reuses its libghostty / GhosttyKit integration
verbatim — that part is not the interesting work. nusto's bet is on the
*visualization* layer: the agent's memory, the context window, and the
subscription budget are all data we already have on disk; surfacing them
inside the terminal turns "is the model about to hit a limit?" from an
in-your-head guess into a glance.

### Visual identity

Tokyo-Night base, single cyan accent, JetBrains Mono / SF Mono throughout,
HUD corner brackets, scan-line micro-textures, letterform monospace tags
instead of emoji. Calm-UI rule: **only the focused element and items needing
attention carry color**; everything else recedes.

### Build & run

Requirements:

- macOS 13+ (developed against macOS 26 SDK / Xcode 26.4)
- Xcode 15 or later
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen) — only if you regenerate `nusto.xcodeproj` from `project.yml`

GhosttyKit ships prebuilt in this repo (`GhosttyKit.xcframework`) so you do
**not** need a working zig toolchain to build the app. To rebuild it from the
ghostty submodule, see [`docs/ghostty-fork.md`](docs/ghostty-fork.md).

```sh
git clone <this repo>
cd nusto
open nusto.xcodeproj
```

In Xcode:

1. Scheme: `nusto > My Mac`
2. Target `nusto` → *Signing & Capabilities* → Team: *None*, Signing Certificate: *Sign to Run Locally* (do the same for `nustoTests`)
3. ⌘R to run, ⌘U to run the test suite (currently 112 tests)

First launch may pop a "Track your Claude subscription" panel if you have
`~/.claude/` but no nusto statusline hook installed. *Skip* or *Install* —
either way the prompt is one-shot.

### Implementation status

| Area | Status |
|---|---|
| Window chrome, sidebar (overlay + pinned), settings (live opacity / blur), multi-window | Working |
| Workspace + Pane tree, persistence, shortcuts (⌘N / ⌘D / ⌘W / ⌘1–9 / ⌘⇧N / ⌘⇧I / ⌘⇧M) | Working |
| Quota Bar (Claude 5h/7d + Codex) + first-launch installer + popover | Working |
| Memory Atlas full overlay, project sidebar, detail panel, save-as-memory | Working |
| GhosttyTerminalView | **Working (minimum viable)** — hosts a libghostty surface, spawns `$SHELL`, forwards keys / mouse / focus / resize. Deferred: search, IME composition, image transfer, drag-drop, keyboard copy mode, scrollbar UI |
| ForegroundProcessDetector | **Working (process-wide)** — sysctl process-tree scan polled at 1 Hz; drawer auto-shows when claude / codex appears anywhere in nusto's descendant tree. Per-pane attribution awaits ghostty exposing a per-surface PTY fd |
| Anthropic tokenizer | **Heuristic** — char-class weighted estimator (ASCII ≈ 3.5 ch/tok, CJK ≈ 1.5 ch/tok), within ~±15 % on mixed samples. Real BPE / Rust FFI deferred (table not public; API is online-only) |
| Embedding pipeline | **Hashing vectorizer** — bag of unigrams + bigrams hashed into 384-dim, L2-normalised; cosine surfaces shared-vocabulary similarity. Real semantic embeddings (MLX + nomic-embed-text) deferred |
| `@memory` reference inserter | **Working via ⌘⇧I** — opens a search sheet, inserts `@memory:<name>` into the focused pane via `surface.sendText`. The original inline `@memory ` typing trigger is still scaffolded — needs a ghostty buffer-readback API to be reliable |

### Layout

```
Sources/
  App/         AppDelegate, AppModel, ContentView, NustoApp
  Window/      MainWindowController, BackgroundController/View
  Workspace/   Workspace, WorkspaceController, WorkspacePersistence
  Pane/        Pane, PaneTree, PaneTreeView
  Terminal/    GhosttyApp, TerminalSurface, TerminalSurfaceRegistry, GhosttyTerminalView, TerminalPane
  Sidebar/     SidebarController, SidebarShell, WorkspaceTabRow, …
  Quota/       Claude/Codex parsers, QuotaPoller, UI/QuotaBarView, install hook
  Context/     ContextInventoryStore, stream parser, tokenizer FFI scaffold
  Drawer/      BottomDrawerShell, expanded view, history sparkline
  Atlas/       MemoryStore, parser, scanner, layout, graph + UI overlays
  Settings/    SettingsModel, SettingsStore, SettingsRoot, AppearancePane
  Aesthetic/   Palette, Typography, modifier primitives (focus dim, scan lines, …)
Tests/         per-module XCTest bundles (112 tests)
docs/
  superpowers/specs/   design spec
  superpowers/plans/   five implementation plans (Foundation, Aesthetic+Sidebar, Quota, Context, Atlas)
  ghostty-fork.md      how to rebuild GhosttyKit.xcframework from the submodule
  smoke-test.md        manual verification procedure
```

### License

AGPL-3.0-or-later. See file headers for the full notice.

This repo includes a Ghostty submodule under its own MIT license (see
`ghostty/LICENSE`). The prebuilt `GhosttyKit.xcframework` is built from that
submodule.

---

## 中文

### 是什么

nusto 是一个 macOS 原生终端，专门为长期使用 Claude Code 与 Codex CLI 的人做的。
围绕三个「让 AI agent 的内部状态可见」的功能展开 —— 这些是普通终端不会暴露的：

| | 功能 | 展示内容 |
|---|---|---|
| **A** | **Memory Atlas** | 把 `~/.claude/` 下所有 `*.md` 拉成一张力导向图。⌘⇧M 打开全屏；在 pane 里输 `@memory` 出内联 picker |
| **E** | **Context Inventory** | 每个 pane 一个底部抽屉：实时 token 计数、分类细分（系统 / 文件 / 工具调用 / 消息）、只读的 evict 建议 |
| **L** | **Quota Bar** | 标题栏内一条紧凑条带，显示 Claude 5h / 7d 和 Codex 用量窗口。hover 看重置时间，点击进 Settings → Quota |

外加：垂直 workspace tabs（Zen 风格 hover 展开侧栏）、每个 workspace 4 pane
分屏、未聚焦 pane 自动减暗、Settings → Appearance 里调节窗口透明度与模糊。

### 为什么再做一个终端

cmux 已经存在，nusto 也直接复用了它的 libghostty / GhosttyKit 集成 —— 那一层
不是 nusto 关心的事。nusto 押的是**可视化层**：agent 的记忆、上下文窗口、订阅
预算都是磁盘上已有的数据，把它们摊到终端里，就把「模型是不是快撞限额」从脑内
猜变成一眼看。

### 视觉语言

Tokyo Night 底色，单一青色（cyan）作为强调色，全局 JetBrains Mono / SF Mono；
HUD 风格的边角包围（corner brackets）、淡淡的扫描线纹理；用 letterform 单色
等宽字符标签代替 emoji 图标。Calm UI 原则：**只有当前聚焦的元素和需要注意的
项才有颜色**，其他一律退后。

### 状态

> v1 **正在开发中**。5 个 implementation plan 全部已 commit，App 能干净启动，
> 但几个模块仍是 scaffold —— 见下方 [实现状态](#实现状态)。

### 编译与运行

依赖：

- macOS 13+（实际开发用的是 macOS 26 SDK / Xcode 26.4）
- Xcode 15 或更高
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen) — 仅在你想从 `project.yml` 重新生成 `nusto.xcodeproj` 时需要

`GhosttyKit.xcframework` 已经预编译入仓库，**不需要**配 zig 工具链。如果想从
ghostty 子模块自己 rebuild，看 [`docs/ghostty-fork.md`](docs/ghostty-fork.md)。

```sh
git clone <本仓库>
cd nusto
open nusto.xcodeproj
```

在 Xcode 里：

1. Scheme 选 `nusto > My Mac`
2. Target `nusto` → *Signing & Capabilities* → Team 选 *None*，Signing Certificate 选 *Sign to Run Locally*（`nustoTests` target 也来一次）
3. ⌘R 运行；⌘U 跑测试（当前 112 个）

首次启动如果你 `~/.claude/` 存在但还没装 nusto 的 statusline 钩子，会弹一个
"Track your Claude subscription" 面板。*Skip* 或 *Install* 都行 —— 这个提示
只弹一次。

### 实现状态

| 模块 | 状态 |
|---|---|
| 窗口外壳、侧栏（overlay + 固定）、设置（实时透明度 / 模糊）、多窗口 | 可用 |
| Workspace / Pane 树、持久化、快捷键（⌘N / ⌘D / ⌘W / ⌘1–9 / ⌘⇧N / ⌘⇧I / ⌘⇧M） | 可用 |
| Quota Bar（Claude 5h/7d + Codex）+ 首启安装器 + popover | 可用 |
| Memory Atlas 全屏覆盖、项目侧栏、详情面板、save-as-memory | 可用 |
| GhosttyTerminalView | **可用（最小版）** —— 接了 libghostty surface，spawn `$SHELL`，转发键盘 / 鼠标 / 焦点 / resize。后续补：search、IME 组字、image transfer、drag-drop、键盘 copy mode、scrollbar UI |
| ForegroundProcessDetector | **可用（进程级）** —— 用 sysctl 扫 nusto 后代进程树，1Hz 轮询；任何后代是 claude / codex 时 drawer 自动出现。Per-pane 归属待 ghostty 暴露 per-surface PTY fd |
| Anthropic tokenizer | **启发式** —— 按字符类加权（ASCII ≈ 3.5 ch/tok，CJK ≈ 1.5 ch/tok），混合样本误差 ~±15 %。真 BPE / Rust FFI 暂缓（BPE 表非公开；count_tokens API 需联网） |
| Embedding pipeline | **Hashing vectorizer** —— unigram + bigram 散列到 384 维并 L2 归一；cosine 反映共享词汇相似度。真语义嵌入（MLX + nomic-embed-text）暂缓 |
| `@memory` 引用插入 | **可用：⌘⇧I** —— 弹搜索 sheet，选中后通过 `surface.sendText` 注入 `@memory:<name>` 到当前 pane。原"输入 `@memory ` 自动弹"的内联触发仍是 scaffold —— 需要 ghostty 提供 buffer 读 API |

### 目录结构

```
Sources/
  App/         AppDelegate、AppModel、ContentView、NustoApp
  Window/      MainWindowController、BackgroundController/View
  Workspace/   Workspace、WorkspaceController、WorkspacePersistence
  Pane/        Pane、PaneTree、PaneTreeView
  Terminal/    GhosttyApp、TerminalSurface、TerminalSurfaceRegistry、GhosttyTerminalView、TerminalPane
  Sidebar/     SidebarController、SidebarShell、WorkspaceTabRow……
  Quota/       Claude/Codex 解析器、QuotaPoller、UI/QuotaBarView、安装钩子
  Context/     ContextInventoryStore、stream parser、tokenizer FFI scaffold
  Drawer/      BottomDrawerShell、展开视图、history sparkline
  Atlas/       MemoryStore、parser、scanner、layout、图 + UI overlay
  Settings/    SettingsModel、SettingsStore、SettingsRoot、AppearancePane
  Aesthetic/   Palette、Typography、modifier 原语（focus dim、scan lines……）
Tests/         按模块分的 XCTest bundle（112 个测试）
docs/
  superpowers/specs/   设计 spec
  superpowers/plans/   5 个实施计划（Foundation、Aesthetic+Sidebar、Quota、Context、Atlas）
  ghostty-fork.md      如何从子模块重建 GhosttyKit.xcframework
  smoke-test.md        手动验证流程
```

### 许可

AGPL-3.0-or-later。每个源文件头部都有完整说明。

仓库内包含 ghostty 子模块，遵循其自身的 MIT 许可（见 `ghostty/LICENSE`）。
预编译的 `GhosttyKit.xcframework` 是从这个子模块 build 出来的。
