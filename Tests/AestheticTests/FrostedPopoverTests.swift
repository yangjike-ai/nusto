// Tests/AestheticTests/FrostedPopoverTests.swift
import XCTest
import SwiftUI
@testable import Nusto

final class FrostedPopoverTests: XCTestCase {
    func testFrostedPopover_compilesWithBasicContent() {
        // Type-checking test: just ensure the public API exists & wraps content.
        let _ = FrostedPopover { Text("hi") }
        XCTAssertTrue(true)
    }
}
