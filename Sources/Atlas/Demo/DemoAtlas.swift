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

enum DemoAtlas {
    static func nodes() -> [MemoryNode] {
        [
            MemoryNode(filePath: "/demo/CLAUDE.md", displayName: "CLAUDE.md",
                       content: "# Tech stack\n\nUse Effect.ts for backend.",
                       source: .userClaudeMd, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/CLAUDE.md", sectionPath: ["Tech stack"],
                       displayName: "Tech stack",
                       content: "Use Effect.ts for backend.",
                       source: .userClaudeMd, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/CLAUDE.md", sectionPath: ["Coding style"],
                       displayName: "Coding style",
                       content: "Double quotes everywhere.",
                       source: .userClaudeMd, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/auto/effect_pattern.md", displayName: "Effect.ts pattern",
                       content: "Backend defaults to Effect. Route handlers stay thin.",
                       source: .autoMemory, projectCwd: "/demo/react-app"),
            MemoryNode(filePath: "/demo/auto/no_mutations.md", displayName: "No mutations in body",
                       content: "Don't mutate state inside view body.",
                       source: .autoMemory, projectCwd: "/demo/react-app"),
            // Cross-project
            MemoryNode(filePath: "/demo/ml/CLAUDE.md", displayName: "CLAUDE.md (ml)",
                       content: "Use polars not pandas.",
                       source: .userClaudeMd, projectCwd: "/demo/ml-research"),
            MemoryNode(filePath: "/demo/global/CLAUDE.md", displayName: "~ global",
                       content: "Commit small often.",
                       source: .global)
        ]
    }
}
