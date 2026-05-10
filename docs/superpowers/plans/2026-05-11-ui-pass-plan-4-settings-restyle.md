# UI Pass — Plan 4: Settings Restyle

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Resize Settings to industry-standard 960×680, swap the background recipe so frosted glass is actually visible (~58% desktop bleed-through), bump card visibility, replace search bar with boxed input, restyle sidebar selected state with cyan accent bar, retoken the pane title.

**Architecture:** All edits land in `Sources/Settings/UI/SettingsRoot.swift` and `Sources/Settings/UI/SettingsPaneShell.swift`. No new files; no architectural change. Visual values pulled from `Palette` and `Typography`; one new `VisualEffect` material switch (`.regularMaterial → .hudWindow` to match `ContextPopoverContent`).

**Tech Stack:** Swift 5.10 + SwiftUI, `VisualEffect` (`NSVisualEffectView` wrapper that already exists for popovers).

**Spec:** `docs/superpowers/specs/2026-05-11-pane-ux-and-platform-pass-design.md` (§B)

**Depends on:** Plan 1 (string catalog).

---

## Verification commands

| Purpose | Command |
| --- | --- |
| Build | `xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 \| tail -10` |

---

## Task 1: Window size + frosted glass background

**Files:**
- Modify: `Sources/Settings/UI/SettingsRoot.swift`

- [ ] **Step 1: Verify VisualEffect helper exists**

```bash
grep -rn "struct VisualEffect" Sources --include="*.swift" | head
```

If `VisualEffect` already wraps `NSVisualEffectView` (used by `ContextPopoverContent`), reuse it. Otherwise look at how `ContextPopoverContent.swift:46` does it and mirror.

- [ ] **Step 2: Update body's frame and background**

In `SettingsRoot.swift`'s `body`:

```swift
.frame(width: 960, height: 680)
.background(
    VisualEffect(material: .hudWindow, blending: .behindWindow)
        .overlay(Color(red: 15/255, green: 15/255, blue: 25/255).opacity(0.42))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
        }
)
```

The 0.5pt top-edge rectangle simulates the glass-edge highlight.

- [ ] **Step 3: Build & manual verify**

```bash
xcodebuild -project /Users/quying/work/gitlab/nusto/nusto.xcodeproj -scheme nusto -configuration Debug -destination 'platform=macOS' build 2>&1 | tail -8
```

Manual: open Settings. Window is 960×680. Desktop wallpaper visible through frost. Top edge has a faint highlight line.

- [ ] **Step 4: Commit**

```bash
git add Sources/Settings/UI/SettingsRoot.swift
git commit -m "$(cat <<'EOF'
settings: 960×680 + real frosted glass

Window size from 760×520 to industry-standard 960×680. Background
swapped from .regularMaterial + 18% black (which killed translucency)
to .hudWindow material + 42% surface tint, letting the desktop bleed
through ~58%. Top-edge 0.5pt highlight simulates glass edge.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 2: Card visibility (`SettingsRowCard` rebackground)

**Files:**
- Modify: `Sources/Settings/UI/SettingsPaneShell.swift`

- [ ] **Step 1: Update card background**

In `SettingsRowCard`:

```swift
.background(
    RoundedRectangle(cornerRadius: 6)
        .fill(Color.white.opacity(0.04))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
        )
        .overlay(alignment: .top) {
            Rectangle().fill(Color.white.opacity(0.04)).frame(height: 0.5)
                .padding(.horizontal, 0.5)
        }
)
```

(Was `Color.white.opacity(0.025)`, no border, no top highlight.)

- [ ] **Step 2: Build & manual verify**

Open Settings → Appearance. Cards now read clearly against the glass — visible as panels, not melted into background.

- [ ] **Step 3: Commit**

```bash
git add Sources/Settings/UI/SettingsPaneShell.swift
git commit -m "$(cat <<'EOF'
settings: bump card visibility

Card bg 0.025 → 0.04 + 0.5pt 0.06 border + 0.5pt 0.04 top highlight.
On the new translucent glass, cards now read as panels instead of
melting into the background.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 3: Search bar — box the input

**Files:**
- Modify: `Sources/Settings/UI/SettingsRoot.swift`

- [ ] **Step 1: Replace search bar layout**

Find `searchBar` in SettingsRoot. Replace with:

```swift
private var searchBar: some View {
    HStack {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(Palette.subtleText)
            TextField(String(localized: "settings.search.placeholder"), text: $searchQuery)
                .textFieldStyle(.plain)
                .font(Typography.body)
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(Palette.subtleText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.black.opacity(0.30))
                .overlay(RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5))
        )
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .overlay(
        Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1),
        alignment: .bottom
    )
}
```

Add catalog entry:

```json
"settings.search.placeholder" : { ... "Search settings…" / "搜索设置…" ... }
```

- [ ] **Step 2: Commit**

```bash
git add Sources/Settings/UI/SettingsRoot.swift Resources/Localizable.xcstrings
git commit -m "$(cat <<'EOF'
settings: box the search input

30pt rounded input matching BrowserPane URLRow style. Removes the
flat-text appearance and aligns with other input controls in the app.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 4: Sidebar selection — cyan accent bar

**Files:**
- Modify: `Sources/Settings/UI/SettingsRoot.swift`

- [ ] **Step 1: Update `sidebarRow`**

Replace the selected-state background with the cyan-bar pattern:

```swift
private func sidebarRow(_ pane: SettingsPane) -> some View {
    Button {
        selectedPane = pane
        hitToScroll = nil
    } label: {
        HStack(spacing: 8) {
            Image(systemName: pane.icon)
                .font(.system(size: 12))
                .foregroundColor(selectedPane == pane ? Palette.cyan : Palette.subtleText)
                .frame(width: 18)
            Text(pane.title)
                .foregroundColor(selectedPane == pane ? Palette.foreground : Palette.subtleText)
                .font(Typography.body)
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(selectedPane == pane ? Color.white.opacity(0.04) : Color.clear)
        )
        .overlay(alignment: .leading) {
            if selectedPane == pane {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Palette.cyan)
                    .frame(width: 2, height: 14)
                    .padding(.leading, -6)
            }
        }
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
}
```

Sidebar width also bumps from 200 → 232 (in the `.frame(width: 200)` call right below):

```swift
.frame(width: 232)
.background(Color.black.opacity(0.10))
```

- [ ] **Step 2: Commit**

```bash
git add Sources/Settings/UI/SettingsRoot.swift
git commit -m "$(cat <<'EOF'
settings: sidebar selection + tier

Selected row gets a 2pt × 14pt cyan accent bar on its leading edge,
matching the language used in PaneSubItemRow. Sidebar width 200 →
232 for breathing room. Sidebar bg 10% darker than detail to
suggest hierarchy without a hard divider.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Task 5: Pane title — letterform style

**Files:**
- Modify: `Sources/Settings/UI/SettingsPaneShell.swift`

- [ ] **Step 1: Replace `Text(title)` with letterform style**

```swift
struct SettingsPaneShell<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title.uppercased())
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .tracking(1.5)
                        .foregroundColor(Palette.foreground)
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Palette.cyan.opacity(0.5))
                        .frame(width: 28, height: 1)
                }
                .padding(.bottom, 2)
                content()
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}
```

(Was `Text(title).font(.system(size: 16, weight: .semibold))` with no underline.)

Detail-pane padding 20 → 32 reflected here (`.padding(32)`).

- [ ] **Step 2: Build & manual verify**

Open Settings → flip through panes. Each title is uppercase mono with a 28pt cyan hairline beneath. Detail content has more breathing room.

- [ ] **Step 3: Commit**

```bash
git add Sources/Settings/UI/SettingsPaneShell.swift
git commit -m "$(cat <<'EOF'
settings: letterform pane titles + denser padding

Title font from system(16,semibold) to mono 13pt bold tracking 1.5
uppercase + 28pt cyan hairline. Detail padding 20 → 32. Each pane
now carries a hairline visual signature consistent with section
labels and the rest of the app.

Co-Authored-By: Claude Opus 4.7 <noreply@anthropic.com>
EOF
)"
```

---

## Self-review checklist for plan 4

- 960×680 + real frosted glass → Task 1 ✓
- Cards visible → Task 2 ✓
- Boxed search → Task 3 ✓
- Sidebar accent + tier → Task 4 ✓
- Letterform titles → Task 5 ✓

After Plan 4 the Settings panel reads as part of the Tokyo Night family.
