import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

/// B54, gate 104 run 7: a copy started for a suite run took the front when the row's first Accessibility request reached
/// it 38 ms before AppKit had finished launching it. The request brought the window, ordered in while the app was still
/// launching, onto the screen at once, and AppKit's end of launch makes an app that shows a window the front process. A
/// suite copy's window is therefore ordered in only once AppKit has finished launching (`applicationDidFinishLaunching`);
/// the shipping app's is ordered in when it is built, as before.
@MainActor
@Suite(.scratchDirectory)
struct SuiteWindowAtLaunchEndTests {
    /// A suite copy's window is built and placed in `applicationWillFinishLaunching` but waits; the launch's end orders
    /// it in.
    @Test func aSuiteCopysWindowWaitsForTheLaunchsEnd() throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        composition.ordersWindowAtLaunchEnd = InterfaceActivation(mark: .suite("gui"), driver: .socket(
            URL(filePath: "/Volumes/Scratch/suite/root/driver/socket", directoryHint: .notDirectory),
            root: URL(filePath: "/Volumes/Scratch/suite/root", directoryHint: .isDirectory))).ordersWindowAtLaunchEnd
        let delegate = AppDelegate(composition: composition, events: AppEvents())

        // Act
        let window = composition.prepareWindow()
        let waitingWhileLaunching = window.orderInWaitsForLaunchEnd
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        let waitingAfter = window.orderInWaitsForLaunchEnd

        // Assert
        #expect(composition.ordersWindowAtLaunchEnd)
        #expect(waitingWhileLaunching)
        #expect(!waitingAfter)
    }

    /// The shipping app's window is ordered in when it is built; the launch's end changes nothing.
    @Test func theShippingWindowIsOrderedInWhenItIsBuilt() throws {
        // Arrange
        let scene = try AppScene()
        let composition = scene.composition()
        composition.ordersWindowAtLaunchEnd = InterfaceActivation(mark: .production, driver: .none).ordersWindowAtLaunchEnd
        let delegate = AppDelegate(composition: composition, events: AppEvents())

        // Act
        let window = composition.prepareWindow()
        let waitingWhileLaunching = window.orderInWaitsForLaunchEnd
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        // Assert
        #expect(!composition.ordersWindowAtLaunchEnd)
        #expect(!waitingWhileLaunching)
        #expect(!window.orderInWaitsForLaunchEnd)
    }
}
