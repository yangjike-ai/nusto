// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
// AGPL-3.0-or-later: see <https://www.gnu.org/licenses/agpl-3.0.html>.

import Foundation
import Combine

/// FSEvent watcher on `/tmp/nusto-cc-events.jsonl`. When an installed
/// nusto hook script (nusto-claude-hook or nusto-kimi-hook) appends a new
/// event line (SessionStart / Stop / Notification), this listener kicks
/// the AI poller so the sidebar updates within a few hundred ms instead
/// of waiting for the next 1.5 s poll tick.
///
/// The listener is harmless when the hook is not installed — the file
/// simply never appears, FSEvent stays idle.
@MainActor
final class NustoClaudeEventListener: ObservableObject {
    static let eventFilePath = ClaudeHookInstaller.eventFilePath

    /// FSEvents on macOS reports paths after symlink resolution, so when the
    /// hook writes to `/tmp/...` the events arrive with `/private/tmp/...`
    /// (since `/tmp` is a symlink). Resolve once so the path filter in
    /// `handleFSEvent` actually matches.
    private static let resolvedEventFilePath: String =
        URL(fileURLWithPath: ClaudeHookInstaller.eventFilePath)
            .resolvingSymlinksInPath().path

    private let poller: PaneAIPoller

    nonisolated(unsafe) private var fsStream: FSEventStreamRef?
    private var byteOffset: UInt64 = 0

    init(poller: PaneAIPoller) {
        self.poller = poller
    }

    func start() {
        guard fsStream == nil else { return }

        // Seed the offset to the current end-of-file so we don't replay
        // events accumulated before launch.
        byteOffset = currentFileSize()

        // FSEvent on /tmp specifically (not the file itself — FSEvent
        // streams are directory-scoped). On any change, we filter by path.
        let paths = ["/tmp"] as CFArray
        var ctx = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let listener = Unmanaged<NustoClaudeEventListener>.fromOpaque(info)
                .takeUnretainedValue()
            let pathArr = unsafeBitCast(paths, to: CFArray.self) as! [String]
            let n = Int(count)
            let snapshot = (0..<n).map { pathArr[$0] }
            // Filtering happens on MainActor in the handler — keeps the
            // C callback free of references to actor-isolated statics
            // that the Swift 6 frontend trips on.
            Task { @MainActor in listener.handleFSEvent(paths: snapshot) }
        }
        // UseCFTypes makes the callback's `paths` parameter a CFArrayRef
        // of CFStringRef, which we can safely bridge to [String]. Without
        // this flag the same parameter is a `const char *const *` C array
        // and an unsafeBitCast to CFArray reads garbage → EXC_BAD_ACCESS.
        let flags: UInt32 = UInt32(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &ctx,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.1, flags
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        fsStream = stream
    }

    func stop() {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            fsStream = nil
        }
    }

    deinit {
        if let s = fsStream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
        }
    }

    private func currentFileSize() -> UInt64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: Self.eventFilePath)
        return (attrs?[.size] as? UInt64) ?? 0
    }

    /// Filter the FSEvent's path list down to ones we care about, then
    /// fall through to handleChange for the actual read.
    private func handleFSEvent(paths: [String]) {
        guard paths.contains(Self.resolvedEventFilePath) else { return }
        handleChange()
    }

    private func handleChange() {
        let url = URL(fileURLWithPath: Self.eventFilePath)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: byteOffset)
        } catch {
            // File rotated / replaced — reset to current size so we skip
            // anything we might have missed (we don't need historical
            // events anyway).
            byteOffset = currentFileSize()
            return
        }
        let fresh = handle.availableData
        guard !fresh.isEmpty else { return }
        byteOffset += UInt64(fresh.count)

        if let str = String(data: fresh, encoding: .utf8) {
            for line in str.split(separator: "\n", omittingEmptySubsequences: true) {
                dispatch(line: String(line))
            }
        }

        // Still kick the poller so kind / cwd refresh promptly on
        // SessionStart even if our hook arrives before the next 1.5s
        // tick.
        poller.kick()
    }

    /// Parse one JSONL line emitted by a nusto hook script and translate
    /// it into a per-pane busy state change. Schema:
    ///   {"event":"<name>","source":"kimi"?,"ts":<unix>,"tty":"<path>","payload":{...}}
    private func dispatch(line: String) {
        guard let data = line.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }
        let event = obj["event"] as? String ?? ""
        let tty = obj["tty"] as? String ?? ""
        guard !tty.isEmpty, let paneId = paneId(forTTY: tty) else { return }

        let registry = PaneAIRegistry.shared
        // Any recognized hook event for a TTY-matched pane is
        // authoritative evidence that pane is an AI session — set the
        // kind even if process detection (L1/L2/L3) missed it. Additive:
        // no-op when a kind is already known.
        let recognized: Set<String> = ["UserPromptSubmit", "SessionStart", "Stop", "Notification", "StatusLine"]
        if recognized.contains(event) {
            registry.setKind(Self.kind(forHookSource: obj["source"] as? String), for: paneId)
        }
        switch event {
        case "UserPromptSubmit", "SessionStart":
            // User just sent a prompt (or a resumed session is hydrating)
            // → AI is working. Show spinner until Stop fires.
            registry.setBusy(true, for: paneId)
        case "Stop":
            // AI finished generating + ran any Stop hooks. Now waiting
            // for the user's next input — that's "idle" by our spec.
            registry.setBusy(false, for: paneId)
        case "Notification":
            // Permission prompts / claude paused for input. Treat as
            // idle so an unfocused pane raises a red dot or notification.
            registry.setBusy(false, for: paneId)
        case "StatusLine":
            // Status-line ticks every prompt redraw — informative for kind
            // elevation only, not for busy state. Don't touch busy here.
            break
        default:
            break
        }
    }

    /// Claude's hook script emits no `source` field (installed before the
    /// field existed); kimi's `nusto-kimi-hook` tags its lines with
    /// `"source":"kimi"`. Missing/unknown source → claude, preserving the
    /// original behavior for existing installs.
    static func kind(forHookSource source: String?) -> AIKind {
        source == "kimi" ? .kimi : .claudeCode
    }

    private func paneId(forTTY tty: String) -> UUID? {
        let registry = PaneTerminalRegistry.shared
        for paneId in registry.paneIds {
            if registry.view(for: paneId)?.ttyName == tty { return paneId }
        }
        return nil
    }
}

#if DEBUG
extension NustoClaudeEventListener {
    /// Test-only entry point: drive a single JSONL line through the
    /// dispatch pipeline without spinning up FSEvents. Mirrors the
    /// existing pattern in CodexRolloutScanner.
    func _test_dispatch(line: String) {
        dispatch(line: line)
    }
}
#endif
