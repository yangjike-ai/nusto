# Ghostty Settings Editing Design

## Goal

Make Nusto's Terminal settings edit the same Ghostty configuration file the
user already maintains, provide reliable macOS text-editing commands, and make
`Command-,` open Settings.

## Current Problems

- `GhosttyConfigStore` is hard-coded to the legacy macOS Application Support
  path, so it can display a template while the user's real configuration lives
  under `~/.config/ghostty/`.
- The SwiftUI `TextEditor` relies on menu key-equivalent dispatch that is not
  reaching text controls in the current Settings scene. Paste and Select All
  therefore fail.
- `Command-,` is intercepted by Nusto's global shortcut monitor, but the
  `showSettingsWindow:` selector has no active target on current macOS. The
  event is consumed without opening Settings.

## Configuration Source

Nusto will resolve the editable file using the same preference order as
Ghostty's `openPath` implementation:

1. `~/Library/Application Support/com.mitchellh.ghostty/config.ghostty`
2. `~/Library/Application Support/com.mitchellh.ghostty/config`
3. `$XDG_CONFIG_HOME/ghostty/config.ghostty`, or
   `~/.config/ghostty/config.ghostty`
4. `$XDG_CONFIG_HOME/ghostty/config`, or `~/.config/ghostty/config`

The resolver first selects the first non-empty regular file in that order. If
none is non-empty, it selects the first existing regular file. If none exists,
it uses the preferred macOS path ending in `config.ghostty`.

The editor reads and saves that resolved file directly. It does not copy,
symlink, merge, or rewrite the user's Ghostty configuration. This preserves
relative `config-file` directives and keeps a single source of truth.

The resolved path is computed when the Terminal settings pane is created and
remains stable for that editing session. A Reload action re-reads that file
from disk. Opening Reload must not silently discard unsaved edits: it is
disabled while the draft differs from the last loaded or saved text.

## Editor Behavior

`JSONEditorCard` will use a small AppKit-backed multiline text editor rather
than SwiftUI `TextEditor`. The editor will keep its existing appearance and
binding API while handling these commands directly when its text view is first
responder:

- `Command-V`: Paste
- `Command-X`: Cut
- `Command-C`: Copy
- `Command-A`: Select All
- `Command-Z`: Undo
- `Shift-Command-Z`: Redo

The Terminal pane will add a Clear action. Clear changes only the in-memory
draft; the file is not modified until Save is pressed. Reset continues to
replace the draft with Nusto's commented example template.

Save creates the parent directory if needed and performs an atomic UTF-8 write.
Read and write failures remain visible inline. The shared Shortcuts editor also
benefits from the corrected editing commands, but it does not receive a Clear
action because an empty shortcuts document is invalid JSON.

## Opening Settings

All Settings entry points will converge on one request:

- `Command-,`
- the Nusto application menu's Settings item
- existing programmatic Settings actions

On macOS 14 and later, a SwiftUI bridge inside the main window receives the
request and calls the `openSettings` environment action. On macOS 13, the
existing selector remains as the compatibility fallback. If Settings is
already open, the request brings its window forward.

The application-menu Settings item will have an explicit Nusto target so it is
enabled instead of depending on an unavailable responder-chain target.

## Error Handling

- A candidate that is not a regular file is skipped by path resolution.
- An unreadable selected file surfaces its read error instead of replacing its
  contents with the default template.
- Save errors leave the draft intact and display the existing inline error.
- Reload is disabled for a dirty draft, preventing accidental data loss.
- Failure to open Settings on the legacy macOS fallback remains a no-op, which
  matches the current macOS 13 compatibility behavior.

## Verification

- Unit-test path resolution for preferred, legacy, XDG, empty, missing, and
  non-regular candidates.
- Unit-test reading and atomic saving against an injected temporary root.
- Unit-test editor key-command mapping, including Undo and Redo.
- Unit-test that Clear is Terminal-only and does not save until Save.
- Unit-test that `Command-,` routes to the Settings request.
- Run the Settings, Shortcuts, and app-menu regression suites.
- Perform a macOS smoke test: open Settings with `Command-,`, paste a multiline
  Ghostty configuration, Select All, Clear, Undo, Reload, and Save; then restart
  Nusto and confirm Ghostty reads the saved file.

## Non-Goals

- Live-reloading Ghostty configuration without restarting Nusto.
- Parsing or validating Ghostty configuration values inside Nusto.
- Combining multiple Ghostty configuration files into one document.
- Creating an ongoing synchronization relationship between copied files.
