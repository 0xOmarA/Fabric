import XCTest

final class SkippedClicks: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["FABRIC_WINDOW_SCREEN"]?.lowercased() == "builtin" { throw XCTSkip("builtin") }
        app.launch()
    }

    /// Says app.typeKey(",") in its comment.
    func testClick() {
        app.buttons["Go"].click()
        app.typeKey(",", modifierFlags: .command)
    }
}

final class LateClicks: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        app.launch()
        if environment["FABRIC_WINDOW_SCREEN"]?.lowercased() == "builtin" { throw XCTSkip("builtin") }
    }

    func testClick() {
        app.buttons["Go"].click()
    }
}

final class OtherVariable: XCTestCase {
    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["FABRIC_OTHER_SCREEN"]?.lowercased() == "builtin" { throw XCTSkip("other") }
    }

    func testType() {
        XCUIApplication().activate()
        XCUIApplication().typeText("hello")
    }
}
