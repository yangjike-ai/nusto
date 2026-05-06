import XCTest

// Convenience overload so tests can write:
//   XCTAssertEqual(someOptional?.prop, 42, accuracy: 0.01)
// without unwrapping first.
func XCTAssertEqual<T: FloatingPoint>(
    _ expression1: @autoclosure () throws -> T?,
    _ expression2: @autoclosure () throws -> T,
    accuracy: T,
    _ message: @autoclosure () -> String = "",
    file: StaticString = #filePath,
    line: UInt = #line
) {
    do {
        guard let value = try expression1() else {
            XCTFail("XCTAssertEqual: first expression is nil\(message().isEmpty ? "" : " — \(message())")", file: file, line: line)
            return
        }
        XCTAssertEqual(value, try expression2(), accuracy: accuracy, message(), file: file, line: line)
    } catch {
        XCTFail("XCTAssertEqual threw: \(error)\(message().isEmpty ? "" : " — \(message())")", file: file, line: line)
    }
}
