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
/// Both tests are skipped while the run asks for the built-in display (`FABRIC_WINDOW_SCREEN=builtin`, which the machine
/// queue sets and `scripts/gui-automation.sh` passes on in both modes): each clicks a banner, which XCUI posts as the
/// person's input, PN-M1 activates Finder, which takes the person's focus, and the UI role PN-M2's click starts opens
/// unplaced on the main display, since macOS starts it with no environment of the run (docs/TESTING.md section 2 "UI").
/// They run only when the owner starts the run at the Mac, outside the queue.
@MainActor
final class NotificationClickUITests: XCTestCase {
    /// The banner text to click, as the runner passed it.
    private var banner = ""
    /// The production bundle's identifier.
    private var identifier = ""

    /// Reads the runner's settings, or skips: always while the run asks for the built-in display.
    override func setUp() async throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        if environment["FABRIC_WINDOW_SCREEN"]?.lowercased() == "builtin" {
            throw XCTSkip(
                "skipped(windowOffTheBuiltInDisplay): the run asks for the built-in display, and these tests click a banner, activate Finder and "
                    + "start the UI where macOS puts it")
        }
        guard let banner = environment["FABRIC_XCUI_BANNER"], let identifier = environment["FABRIC_XCUI_BUNDLE_ID"] else {
            throw XCTSkip("FABRIC_XCUI_BANNER and FABRIC_XCUI_BUNDLE_ID are set by scripts/gui-automation.sh gui-notify")
        }
        self.banner = banner
        self.identifier = identifier
    }

    /// PN-M2: with no UI running, clicking the banner starts the UI, which comes to the front as the only regular
    /// instance of the bundle.
    func testClickWithoutTheInterfaceRunningStartsItInFront() {
        let app = XCUIApplication(bundleIdentifier: identifier)
        app.terminate()
        guard clickBanner() else {
            return
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCTAssertEqual(regularInstances(), 1)
    }

    /// PN-M1: with the UI running, clicking the banner brings it to the front; an activator that macOS may start yields
    /// and exits, so one regular instance remains.
    func testClickWithTheInterfaceRunningBringsItToTheFront() {
        let app = XCUIApplication(bundleIdentifier: identifier)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCUIApplication(bundleIdentifier: "com.apple.finder").activate()
        guard clickBanner() else {
            return
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30))
        XCTAssertEqual(regularInstances(), 1)
    }

    /// Finds the banner whose text contains `banner` in Notification Center's interface and clicks it; returns whether
    /// it did. No banner is a failure of the test, never a skip: the environment was there (setUp skips only without it),
    /// so a missing banner means Fabric posted nothing, and a skip would let `gui-automation.sh gui-notify` exit 0.
    private func clickBanner() -> Bool {
        let center = XCUIApplication(bundleIdentifier: "com.apple.notificationcenterui")
        let predicate = NSPredicate(format: "label CONTAINS %@", banner)
        let element = center.descendants(matching: .any).matching(predicate).firstMatch
        guard element.waitForExistence(timeout: 120) else {
            XCTFail("no banner containing the expected text appeared within two minutes: Fabric posted no notification")
            return false
        }
        element.click()
        return true
    }

    /// The regular (Dock tile, app switcher) instances of the bundle now.
    private func regularInstances() -> Int {
        NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter { $0.activationPolicy == .regular && !$0.isTerminated }.count
    }
}
