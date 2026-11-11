import XCTest

/// Skips under the request before it launches, so its clicks and keys run only at the owner's Mac.
final class AppTests: XCTestCase {
    let app = XCUIApplication()

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        if environment["FABRIC_WINDOW_SCREEN"]?.lowercased() == "builtin" {
            throw XCTSkip("the run asks for the built-in display")
        }
        app.launch()
    }

    func testHelpMenu() {
        app.menuBars.menuBarItems["Help"].click()
        app.typeKey(",", modifierFlags: .command)
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1)
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        let point: XCUICoordinate = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        point.hover()
    }
}

extension AppTests {
    func testTyping() {
        app.typeText("hello")
    }
}
