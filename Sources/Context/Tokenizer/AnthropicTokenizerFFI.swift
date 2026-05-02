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

protocol TokenizerProtocol {
    func count(_ text: String) -> Int
}

/// FFI to anthropic-tokenizer Rust crate.
///
/// Today this is a stand-in (chars/4 estimate). Replace `count(_:)` with
/// the real FFI call when the Rust dependency is integrated.
struct AnthropicTokenizerFFI: TokenizerProtocol {
    static let shared = AnthropicTokenizerFFI()

    private init() {}

    func count(_ text: String) -> Int {
        // STAND-IN: real implementation should call into the Rust crate.
        // The Rust crate exposes `tokenize(text) -> Vec<u32>` — we call it,
        // count the result. Error returns become 0 (no contribution).
        max(1, text.utf8.count / 4)
    }
}
