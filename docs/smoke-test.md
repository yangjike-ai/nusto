# Plan 1 Smoke Test

After implementing Plan 1, verify with these steps. (No automated UI tests in v1; add when XCUITest runs in CI.)

1. Launch nusto.app
2. Default pane runs zsh; type `echo hello` — expect output
3. ⌘D — pane splits right
4. ⌘W — pane closes
5. Type `claude` — Claude Code starts (requires claude CLI installed)
6. ⌘N — new workspace
7. ⌘1, ⌘2 — workspace switch
8. ⌘⇧N — new window
