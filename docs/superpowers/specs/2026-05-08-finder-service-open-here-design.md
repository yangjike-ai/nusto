# Finder Service: Open in Nusto Here

Add macOS Finder Services that let the user right-click a folder (or a file) and open it in Nusto — either as a new Workspace or as a new Pane in the active Workspace.

## Goals

- Match the convenience of cmux's "New Workspace Here" / Ghostty's "New Tab Here" right-click services.
- Two granularities: spin up a fresh Space, or attach to the current Space as a new split.
- Stay invisible when the user doesn't want it: no extra menu entries beyond the two registered services, no extra prompts.

## Non-goals

- Batch / multi-selection drops: one path per service invocation.
- Remote-volume special handling (SMB, cloud mounts): treat as a local path; if the shell can't `cd` there, the user sees the shell's error.
- User-configurable keyboard shortcut for the service: set via System Settings → Keyboard → Services if wanted.
- A `nusto://` URL scheme: a separate need, not in scope.
- A "New Window Here" item: Nusto is a single-main-window app, so the variant has no behavioral difference from "New Workspace Here".

## Service items

Two entries register under Finder's *Services* submenu, both visible when the selection is a single folder OR a single file. File selections resolve to their parent directory before the action runs.

| Item | Behavior |
|---|---|
| **New Workspace in Nusto Here** / 在此处新建 Nusto 工作区 | Create a new Workspace whose `cwd` is the resolved directory. If a Workspace with the same `cwd` already exists, activate it instead of creating another, and surface a brief reuse cue (see *Reuse cue* below). When several same-`cwd` Workspaces exist (leftover state), activate the most-recently-active one. |
| **New Pane in Nusto Here** / 在此处新建 Nusto 分屏 | In the active Workspace, split the focused pane to the right and create a new terminal pane with the resolved `cwd`. If no Workspace is active (cold launch / empty state), fall back to *New Workspace Here* behavior. |

Activation: single selection only. `NSSendTypes = ["public.folder", "public.item"]`. Multi-selection drops do not show the items (omit the items rather than service-handle the first path silently).

## Naming

A new Workspace's name is the resolved directory's last path component (e.g. `nusto`, `24S-万豪`). If a Workspace by that name already exists with a *different* `cwd`, append ` (2)`, ` (3)`, … until unique. (Same `cwd` triggers reuse, not rename — see above.)

## Reuse cue

When *New Workspace in Nusto Here* matches an existing Space, surface a
transient text cue: *Reused existing Space "<name>"*. Nusto today has only
a per-pane `CopiedToast` (in `PaneFooterBar.swift`); we add a small
app-level footer-toast surface and reuse it from this feature (and any
future ephemeral status need).

Implementation:

- **Model**: `AppModel.footerToast: FooterToast?` (`@Published`), where
  `FooterToast = (id: UUID, message: String)`. A new `id` on every set so
  consecutive toasts re-trigger the auto-dismiss timer cleanly.
- **API**: `appModel.showFooterToast(_ message: String)` schedules a 2s
  auto-clear via a stored `Task<Void, Never>` (cancelled on every new
  call — pattern already proven in `PaneFooterBar.swift`'s
  `pathToastTask`).
- **View**: a new `FooterToastBar` SwiftUI view, rendered as an overlay
  pinned to the bottom-trailing area of the workspace pane stack (above
  the pane footer, inside the workspace surface so it doesn't bleed onto
  the sidebar). 1 line, `.regularMaterial` capsule background, slide-up +
  fade transition — matches the existing popover animation language.
- **Visual**: matches the popover/footer chrome — capsule, subtle border,
  monospace text at footer's font size.

Reusable: any future "ephemeral status" event (paste truncated, cwd
captured, etc.) calls `appModel.showFooterToast(...)`.

## Pane kind

Both items default the new pane / Workspace to `.terminal`. The user switches AI kind inside Nusto using existing affordances. Service-time AI-kind selection isn't worth the menu noise.

## Architecture

```
Sources/Services/FinderService.swift     ← new
  FinderService : NSObject
    init(appModel:)
    @objc openWorkspace(_:userData:error:)
    @objc openPane(_:userData:error:)

Sources/App/AppDelegate.swift            ← modify
  applicationDidFinishLaunching:
    NSApp.servicesProvider = FinderService(appModel: appModel)
    NSUpdateDynamicServices()              // dev-time refresh hint

Sources/Workspace/WorkspaceController.swift  ← extend
  func findWorkspace(matchingCwd: URL) -> Workspace?
  func splitFocusedRight(in: UUID, cwd: URL?)   // new cwd-carrying overload
  // existing create(name:cwd:) already takes cwd

Resources/Info.plist                     ← modify
  NSServices array, two entries.
```

### Data flow

```
Finder right-click → macOS launches/reactivates Nusto if needed
  → NSApp.servicesProvider receives selector message with NSPasteboard
  → FinderService reads the first file URL from the pasteboard
  → resolves to directory (file → parent)
  → on main queue:
      Workspace branch:
        if let existing = workspaces.findWorkspace(matchingCwd: dir):
          workspaces.activate(id: existing.id)
          appModel.showFooterToast("Reused existing Space \"\(existing.name)\"")
        else:
          let name = uniqueName(from: dir.lastPathComponent)
          let ws = workspaces.create(name: name, cwd: dir)
          workspaces.activate(id: ws.id)
      Pane branch:
        if let active = workspaces.activeId:
          workspaces.splitFocusedRight(in: active, cwd: dir)
        else:
          fall back to Workspace branch
  → focus / raise main window
```

### Pasteboard parsing

Service hander signature is the standard NSServicesProvider one:

```swift
@objc func openWorkspace(_ pb: NSPasteboard,
                         userData: String?,
                         error: AutoreleasingUnsafeMutablePointer<NSString>) {
    guard let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL],
          let first = urls.first else {
        error.pointee = "No file selected" as NSString
        return
    }
    let dir = first.isDirectory ? first : first.deletingLastPathComponent()
    DispatchQueue.main.async { [weak self] in self?.handleNewWorkspace(at: dir) }
}
```

`URL.isDirectory` via `resourceValues(forKeys: [.isDirectoryKey])`. On error, set the `error` out-param to a short user-visible string (macOS surfaces it as a system alert).

### Cold-launch handling

macOS launches Nusto via `LSOpenApplication` when the user picks the service item and Nusto isn't running. Register the services provider as early as `applicationWillFinishLaunching` (before workspace state hydration) so a service message that arrives during launch isn't dropped. If the action arrives before `appModel.workspaces` is hydrated from disk, the handler defers via a one-shot main-queue retry until `appModel.isReady` flips true (a small published flag added on `AppModel`); after that, the action runs and the main window is brought forward.

## Info.plist additions

```xml
<key>NSServices</key>
<array>
  <dict>
    <key>NSMessage</key><string>openWorkspace</string>
    <key>NSPortName</key><string>Nusto</string>
    <key>NSSendTypes</key>
    <array>
      <string>public.folder</string>
      <string>public.item</string>
    </array>
    <key>NSMenuItem</key>
    <dict>
      <key>default</key><string>New Workspace in Nusto Here</string>
      <key>zh-Hans</key><string>在此处新建 Nusto 工作区</string>
    </dict>
  </dict>
  <dict>
    <key>NSMessage</key><string>openPane</string>
    <key>NSPortName</key><string>Nusto</string>
    <key>NSSendTypes</key>
    <array>
      <string>public.folder</string>
      <string>public.item</string>
    </array>
    <key>NSMenuItem</key>
    <dict>
      <key>default</key><string>New Pane in Nusto Here</string>
      <key>zh-Hans</key><string>在此处新建 Nusto 分屏</string>
    </dict>
  </dict>
</array>
```

## Existing code touch-points

- `WorkspaceController.swift`: add `findWorkspace(matchingCwd:)` (canonicalize via `URL.resolvingSymlinksInPath().standardizedFileURL`), and a `splitFocusedRight(in:cwd:)` overload that threads `cwd` into the new `Pane`. Existing `splitRight` keeps its `cwd: nil` default.
- `Pane`: already has the necessary fields; verify split paths actually carry `cwd` to the spawned terminal (the existing `cwd` flow on Workspace creation is the proof case).
- `AppModel`: add `footerToast: FooterToast?` (`@Published`) and `showFooterToast(_:)` with a 2s auto-clear `Task` (cancellation pattern mirrors `PaneFooterBar`'s `pathToastTask` from commit 9311214).
- New view `Sources/Pane/FooterToastBar.swift`: small overlay capsule rendering `appModel.footerToast?.message`, slide-up + fade in/out. Anchored from the workspace area at bottom-trailing, above the focused pane's footer.
- `MainWindowController`: ensure the window is keyed and frontmost after a service action runs (`NSApp.activate(ignoringOtherApps: true)` + `window.makeKeyAndOrderFront(nil)`).

## Edge cases

- **Symlinked directory**: canonicalize before the `cwd`-match lookup so `/Users/me/work` and `/private/.../work` (via `/private/var` shim) collapse to one Space.
- **Path with spaces / non-ASCII**: NSURL handles this; no shell escaping needed since we never expand the path through a shell.
- **Service invoked while Settings or another modal sheet is up**: the action still runs; the modal stays. The Workspace appears in the sidebar, the user dismisses the sheet to interact.
- **Same-`cwd` Workspace exists but its sidebar entry is closed-but-recoverable**: out of scope — closed Workspaces are gone in current model.

## Testing

- Unit:
  - `WorkspaceControllerTests`: `findWorkspace(matchingCwd:)` collapses symlink variants and returns most-recent on collision; `splitFocusedRight` threads `cwd`.
  - `FinderServiceTests`: pasteboard with file URL → directory resolves to parent; pasteboard with directory URL → directory passes through; missing pasteboard data → error string set.
- Manual:
  - Right-click a folder in Finder → both items appear → each behaves correctly cold-launched and warm.
  - Right-click a file → both items appear, action targets the parent directory.
  - Right-click a folder twice → second invocation of "New Workspace in Nusto Here" reuses + toasts.

## Debugging / dev workflow

After modifying `Info.plist` `NSServices`, macOS only re-scans on app install / re-registration. During development:

1. Build & run → quit.
2. `/System/Library/CoreServices/pbs -update` (or simply log out / log in).
3. Finder picks up the new entries.

Add a `Scripts/refresh-services.sh` one-liner: `pbs -update && killall pbs` plus comment. Documented; not added to a build phase (would slow every Debug build).

## Out of scope (explicit reminders)

- Multi-select.
- Remote volumes.
- Service shortcut binding (System Settings handles it).
- `nusto://` URL scheme.
- "New Window Here".
- Service-time AI-kind selection.
