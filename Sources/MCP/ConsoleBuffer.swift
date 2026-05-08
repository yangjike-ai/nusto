// nusto — macOS terminal multiplexer for Claude / Codex CLI agents.
// Copyright (C) 2026 The nusto authors.
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as
// published by the Free Software Foundation, either version 3 of the
// License, or (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU
// Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import Foundation

/// JavaScript injected at document-start that wraps the standard
/// `console.{log,warn,error,info,debug}` calls so they push their
/// arguments into a bounded ring buffer at `window.__nustoConsole`.
/// `browser_console_logs` drains entries newer than `since` (millis
/// since epoch) by `evaluateJavaScript`.
///
/// The wrapper is idempotent: re-injection on the same page is a no-op
/// because we early-return when `window.__nustoConsole` is already set.
enum ConsoleBuffer {
    /// Bounded to 1000 entries to keep the page heap predictable; older
    /// entries are dropped via `shift()`.
    static let injectionScript = """
    (function() {
        if (window.__nustoConsole) return;
        window.__nustoConsole = [];
        ['log', 'warn', 'error', 'info', 'debug'].forEach(level => {
            const orig = console[level];
            console[level] = function(...args) {
                try {
                    window.__nustoConsole.push({
                        level: level,
                        ts: Date.now(),
                        args: args.map(a => {
                            try { return JSON.parse(JSON.stringify(a)); }
                            catch (_) { return String(a); }
                        })
                    });
                    if (window.__nustoConsole.length > 1000) {
                        window.__nustoConsole.shift();
                    }
                } catch (_) {}
                return orig.apply(this, args);
            };
        });
    })();
    """
}
