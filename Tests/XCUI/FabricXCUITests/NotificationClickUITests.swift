import AppKit
import XCTest

/// `scripts/test.sh gui-notify` (PN 4.2): an XCUITest repeat of PN-M1 and PN-M2 on the production bundle, which the
/// platform suite already automates through `FabricTestDriver` on the scratch identifier. Optional; it gates nothing.
///
/// The notification is a real one of the production bundle: `scripts/gui-automation.sh gui-notify --banner` names a message
/// that the installed Fabric will notify (its text in `FABRIC_XCUI_BANNER`); the test finds the banner in Notification
/// Center's interface and clicks it, then checks what PN 1.8.7 promises: the UI comes to the front with one regular
/// instance of the bundle, whether it was running (PN-M1) or not (PN-M2).
///
/// The app this test launches gets the run's `FABRIC_WINDOW_SCREEN` (`scripts/gui-automation.sh` passes it on in both
/// modes), so its windows open on the display it asks for. What macOS starts on its own does not: the UI role a banner
/// click starts (PN-M2: LaunchServices starts it, or the bundle's agent, which `SMAppService` registered and launchd
/// starts with no environment of the run, launches it), so its window opens where AppKit puts it, on the main display.
/// The production bundle reads the request only from its environment (only the platform suite's scratch bundles also
/// read it from their results folder, `ProbeWindowScreen`), so this optional, owner-attended run keeps that window
/// unplaced (docs/TESTING.md section 2 "UI").
@MainActor
final class NotificationClickUITests: XCTestCase {
    /// The banner text to click, as the runner passed it.
    private var banner = ""
    /// The production bundle's identifier.
    private var identifier = ""
    /// The run's `FABRIC_WINDOW_SCREEN`, passed on to the app the test launches; nil when the run set none.
    private var screen: String?

    /// Reads the runner's settings, or skips.
    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard let banner = environment["FABRIC_XCUI_BANNER"], let identifier = environment["FABRIC_XCUI_BUNDLE_ID"] else {
            throw XCTSkip("FABRIC_XCUI_BANNER and FABRIC_XCUI_BUNDLE_ID are set by scripts/gui-automation.sh gui-notify")
        }
        self.banner = banner
        self.identifier = identifier
        screen = environment["FABRIC_WINDOW_SCREEN"]
    }

    /// PN-M2: with no UI running, clicking the banner starts the UI, which comes to the front as the only regular
    /// instance of the bundle. macOS starts it with no environment of the run, so its window is not placed (see above).
    func testClickWithoutTheInterfaceRunningStartsItInFront() throws {
        let app = XCUIApplication(bundleIdentifier: identifier)
        app.terminate()
        try clickBanner()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCTAssertEqual(regularInstances(), 1)
    }

    /// PN-M1: with the UI running, clicking the banner brings it to the front; an activator that macOS may start yields
    /// and exits, so one regular instance remains. The test starts the UI itself with the run's `FABRIC_WINDOW_SCREEN`
    /// (`launch()`; `activate()` would start it with no environment), so its window opens on the display the run asks for.
    func testClickWithTheInterfaceRunningBringsItToTheFront() throws {
        let app = XCUIApplication(bundleIdentifier: identifier)
        if let screen {
            app.launchEnvironment["FABRIC_WINDOW_SCREEN"] = screen
        }
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        try clickBanner()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCTAssertEqual(regularInstances(), 1)
    }

    /// Finds the banner whose text contains `banner` in Notification Center's interface and clicks it.
    private func clickBanner() throws {
        let center = XCUIApplication(bundleIdentifier: "com.apple.notificationcenterui")
        let predicate = NSPredicate(format: "label CONTAINS %@", banner)
        let element = center.descendants(matching: .any).matching(predicate).firstMatch
        guard element.waitForExistence(timeout: 120) else {
            throw XCTSkip("no banner containing the expected text appeared within two minutes")
        }
        element.click()
    }

    /// The regular (Dock tile, app switcher) instances of the bundle now.
    private func regularInstances() -> Int {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { $0.activationPolicy == .regular && !$0.isTerminated }.count
    }
}
