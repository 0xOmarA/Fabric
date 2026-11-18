import XCTest

/// ES-S7, the optional `gui-automation` layer (ES 1.10.1): the already assembled `Fabric.app` driven out of process
/// through its accessibility tree, with `performAccessibilityAudit()` over the surfaces SwiftUI builds no in-process
/// tree for (ES E8).
///
/// The bundle imports no Fabric module: it sees only the app, so it cannot test Fabric against itself.
/// `scripts/gui-automation.sh` passes the bundle's path and a scratch data root through `TEST_RUNNER_` variables
/// (`FABRIC_XCUI_APP`, `FABRIC_XCUI_ROOT`); the app is a suite bundle, so it honours the data root and skips agent
/// registration.
///
/// Every test is skipped while the run asks for the built-in display (`FABRIC_WINDOW_SCREEN=builtin`, which the machine
/// queue sets and `scripts/gui-automation.sh` passes on): XCUI's launch activates Fabric, which takes the person's
/// focus, and its clicks on the Help menu, the sheet's Close button and the Settings panes and its ⌘, are real pointer
/// and key events, which move the person's pointer and land in whatever app is frontmost when they fire
/// (docs/TESTING.md section 2 "UI"; lint L45). They run only when the owner starts the run
/// at the Mac, outside the queue.
@MainActor
final class FabricAppUITests: XCTestCase {
    /// The app under test, launched on the scratch root.
    private var app: XCUIApplication!

    /// Launches the app of `FABRIC_XCUI_APP` on `FABRIC_XCUI_ROOT`, or skips: always while the run asks for the built-in
    /// display, and when the runner did not provide them. Every other Fabric variable the runner was given (`FABRIC_` but
    /// not `FABRIC_XCUI_`) is the run's and goes on to the app, which LaunchServices starts outside the runner's
    /// environment: `scripts/gui-automation.sh` passes the run's `FABRIC_WINDOW_SCREEN` and `FABRIC_SIGNPOSTS` (Fabric's
    /// `LaunchForwarding` settings), so the app's windows open on the display the run asks for and a quiet run's app makes
    /// no signposts.
    /// What AppKit would open as files from launch `arguments`: it reads an argument that starts with "-" as a key and the
    /// next argument, whatever it is, as its value, and anything else as a file to open (row A9, 2026-11-17).
    static func appKitStrays(_ arguments: [String]) -> [String] {
        var strays: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index].hasPrefix("-") {
                index += 2
            } else {
                strays.append(arguments[index])
                index += 1
            }
        }
        return strays
    }

    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        if environment["FABRIC_WINDOW_SCREEN"]?.lowercased() == "builtin" {
            throw XCTSkip(
                "skipped(windowOffTheBuiltInDisplay): the run asks for the built-in display, and these tests launch Fabric, which takes the "
                    + "person's focus, and click and type through XCUI, which posts the person's input")
        }
        guard let path = environment["FABRIC_XCUI_APP"], let root = environment["FABRIC_XCUI_ROOT"] else {
            throw XCTSkip("FABRIC_XCUI_APP and FABRIC_XCUI_ROOT are set by scripts/gui-automation.sh")
        }
        app = XCUIApplication(url: URL(filePath: path, directoryHint: .isDirectory))
        // The arguments every launch of a test copy passes (scripts/suite-launch-arguments: AutoFill off), read from the
        // checkout these tests were built from.
        let arguments = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "scripts/suite-launch-arguments")
        let suiteLaunchArguments = try String(contentsOf: arguments, encoding: .utf8).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        // The shared `-Key value` settings first, the flag that takes no value last: AppKit reads an argument that starts
        // with "-" as a key and the next one as its value, and opens anything left over as a file (row A9, 2026-11-17).
        let launch = suiteLaunchArguments + ["--no-agent-registration"]
        let strays = Self.appKitStrays(launch)
        guard strays.isEmpty else {
            XCTFail("AppKit would open \(strays) as files from the launch arguments \(launch)")
            return
        }
        app.launchArguments = launch
        app.launchEnvironment = environment.filter { $0.key.hasPrefix("FABRIC_") && !$0.key.hasPrefix("FABRIC_XCUI_") }
            .merging(["FABRIC_DATA_ROOT": root, "FABRIC_KEYCHAIN_RUN": "xcui"]) { _, own in own }
        app.launch()
    }

    /// Quits the app.
    override func tearDown() async throws {
        app?.terminate()
    }

    /// The main window appears with its title, and its accessibility tree passes the audit: every element has a role
    /// and a label, contrast and hit regions hold.
    func testMainWindowPassesTheAccessibilityAudit() throws {
        let window = app.windows["Fabric"]
        XCTAssertTrue(window.waitForExistence(timeout: 20))
        try app.performAccessibilityAudit()
    }

    /// Help › Export Logs… opens the export sheet with its explanation and buttons, which pass the audit
    /// (`swiftUIFormsPassAccessibilityAudit`, the Export Logs form), and Close dismisses it.
    func testExportLogsSheetOpensFromTheHelpMenuAndPassesTheAudit() throws {
        XCTAssertTrue(app.windows["Fabric"].waitForExistence(timeout: 20))
        app.menuBars.menuBarItems["Help"].click()
        app.menuItems["Export Logs…"].click()
        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10))
        XCTAssertTrue(sheet.buttons["Export Logs…"].exists)
        try app.performAccessibilityAudit()
        sheet.buttons["Close"].click()
        XCTAssertFalse(sheet.waitForExistence(timeout: 2))
    }

    /// Settings opens with ⌘, and every pane's form passes the audit (`swiftUIFormsPassAccessibilityAudit`).
    func testSettingsFormsPassTheAccessibilityAudit() throws {
        XCTAssertTrue(app.windows["Fabric"].waitForExistence(timeout: 20))
        app.typeKey(",", modifierFlags: .command)
        let settings = app.windows["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        for pane in ["Accounts", "Notifications", "Security", "Appearance", "Media", "Calls", "Storage", "Advanced"] {
            settings.staticTexts[pane].click()
            try app.performAccessibilityAudit()
        }
    }
}
