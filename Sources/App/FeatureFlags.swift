// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors. License: AGPL-3.0-or-later.

/// Release feature gates. Each flag hides a feature's entry points
/// (shortcuts, menus, settings panes, MCP surface) without removing the
/// implementation, so the feature can ship by flipping the constant.
enum FeatureFlags {
    /// Built-in browser panes (⌘B, sidebar context menu, footer binding
    /// button, URL routing, nusto-mcp browser socket, Settings Browser
    /// tab). Off for this release: existing persisted browser panes
    /// still restore, render, and close — only new entry points are
    /// hidden.
    static let browserPane = false
}
