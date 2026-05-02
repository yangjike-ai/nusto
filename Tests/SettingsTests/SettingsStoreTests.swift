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
@testable import nusto

final class SettingsStoreTests: XCTestCase {
    var tempDir: URL!

    override func setUp() {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nusto-settings-test-\(UUID())")
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testStore_returnsDefaults_whenFileMissing() {
        let store = SettingsStore(directory: tempDir)
        let s = store.load()
        XCTAssertEqual(s, SettingsModel.defaults)
    }

    func testStore_savesAndLoadsRoundTrip() throws {
        let store = SettingsStore(directory: tempDir)
        var s = SettingsModel.defaults
        s.appearance.windowOpacity = 0.42
        try store.save(s)
        let loaded = store.load()
        XCTAssertEqual(loaded.appearance.windowOpacity, 0.42, accuracy: 0.001)
    }

    func testStore_createsDirectoryIfMissing() throws {
        let nestedDir = tempDir.appendingPathComponent("nested/deep")
        let store = SettingsStore(directory: nestedDir)
        try store.save(SettingsModel.defaults)
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedDir.appendingPathComponent("settings.json").path))
    }
}
