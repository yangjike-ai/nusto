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

/// JavaScript that walks the live DOM and returns a JSON-encoded
/// accessibility tree shaped like `{ ref, role, name, value, children }`.
/// Each visited element gets a stable `data-nusto-ref="rN"` attribute so
/// follow-up `browser_click` / `browser_fill` calls can find it again
/// without re-snapshotting. Refs reset on navigation since the JS
/// counter lives on a per-page basis.
enum AccessibilitySnapshot {
    /// JSON string is returned by `evaluateJavaScript`. The Swift caller
    /// parses it with `JSONSerialization` to surface the tree to MCP.
    static let buildTreeJS = """
    (function() {
        let counter = 0;
        function refFor(el) {
            let r = el.getAttribute('data-nusto-ref');
            if (!r) {
                r = 'r' + (counter++);
                el.setAttribute('data-nusto-ref', r);
            }
            return r;
        }
        function nameFor(el) {
            return el.getAttribute('aria-label')
                || el.getAttribute('alt')
                || el.getAttribute('title')
                || (el.innerText ? el.innerText.trim().slice(0, 80) : null);
        }
        function valueFor(el) {
            if (el.tagName === 'INPUT' || el.tagName === 'TEXTAREA' || el.tagName === 'SELECT') {
                return el.value;
            }
            return null;
        }
        function roleFor(el) {
            return el.getAttribute('role') || el.tagName.toLowerCase();
        }
        function walk(el) {
            if (!el || el.nodeType !== 1) return null;
            const node = {
                ref: refFor(el),
                role: roleFor(el),
                name: nameFor(el),
                value: valueFor(el),
                children: []
            };
            for (const child of el.children) {
                const w = walk(child);
                if (w) node.children.push(w);
            }
            return node;
        }
        return JSON.stringify(walk(document.body));
    })();
    """
}
