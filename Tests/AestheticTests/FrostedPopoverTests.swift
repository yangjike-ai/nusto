// Tests/AestheticTests/FrostedPopoverTests.swift
import XCTest
import SwiftUI
@testable import Nusto

final class FrostedPopoverTests: XCTestCase {
    func testFrostedPopover_compilesWithBasicContent() {
        // Compile-time check: FrostedPopover<Content: View> is accessible.
        let _ = FrostedPopover { Text("hi") }
    }
}
