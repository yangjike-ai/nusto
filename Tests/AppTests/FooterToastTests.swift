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

import XCTest
@testable import Nusto

final class FooterToastTests: XCTestCase {
    @MainActor
    private func makeIsolatedModel() -> AppModel {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-footer-toast-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        return AppModel(
            persistence: WorkspacePersistence(directory: tempDir),
            settingsStore: SettingsStore(directory: tempDir),
            startsBackgroundServices: false
        )
    }

    @MainActor
    func testShowFooterToast_publishesMessage() {
        let app = makeIsolatedModel()
        app.showFooterToast("hello", duration: 10.0)
        XCTAssertEqual(app.footerToast?.message, "hello")
    }

    @MainActor
    func testShowFooterToast_autoClearsAfterDuration() async {
        let app = makeIsolatedModel()
        app.showFooterToast("bye", duration: 0.05)
        XCTAssertNotNil(app.footerToast)
        try? await Task.sleep(nanoseconds: 200_000_000) // 0.2s safety margin
        XCTAssertNil(app.footerToast)
    }

    @MainActor
    func testShowFooterToast_secondCallSupplantsFirst() async {
        let app = makeIsolatedModel()
        app.showFooterToast("first", duration: 0.05)
        app.showFooterToast("second", duration: 10.0)
        try? await Task.sleep(nanoseconds: 200_000_000)
        // The first call's auto-clear must NOT clear the second toast.
        XCTAssertEqual(app.footerToast?.message, "second")
    }

    @MainActor
    func testIsReady_trueAfterInit() {
        let app = makeIsolatedModel()
        XCTAssertTrue(app.isReady)
    }
}
