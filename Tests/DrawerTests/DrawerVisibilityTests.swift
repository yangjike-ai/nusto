import XCTest
@testable import nusto

@MainActor
final class DrawerVisibilityTests: XCTestCase {
    func testVisibility_hiddenWhenNoFocusedAIPane() {
        let v = DrawerVisibility()
        v.update(focusedKind: .none)
        XCTAssertFalse(v.isVisible)
    }

    func testVisibility_shownWhenClaudeFocused() {
        let v = DrawerVisibility()
        v.update(focusedKind: .claude)
        XCTAssertTrue(v.isVisible)
    }

    func testVisibility_shownWhenCodexFocused() {
        let v = DrawerVisibility()
        v.update(focusedKind: .codex)
        XCTAssertTrue(v.isVisible)
    }

    func testVisibility_hidesAfterShellRefocus() {
        let v = DrawerVisibility()
        v.update(focusedKind: .claude)
        XCTAssertTrue(v.isVisible)
        v.update(focusedKind: .none)
        XCTAssertFalse(v.isVisible)
    }
}
