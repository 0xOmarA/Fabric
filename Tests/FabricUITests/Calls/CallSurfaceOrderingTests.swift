import AppKit
import FabricCore
import FabricVoIP
import Testing

@testable import FabricUI

/// How the call window and the ring mirror go on screen (`SurfaceDisplay`): in the shipping app in front of every
/// application (`orderFrontRegardless`), so a call that starts or rings comes to the front; in a test copy among the app's
/// own windows (`orderFront`) at the normal level, never over the work of the person at the Mac. The panels here record
/// how they were ordered and never reach the screen.
@MainActor
@Suite
struct CallSurfaceOrderingTests {
    /// A test copy's call window, presented and brought back, is ordered among its own windows only, at the normal level.
    @Test func callWindowOfATestCopyIsNeverOrderedInFrontOfOtherApps() {
        // Arrange
        let (controller, panel) = Self.callWindow()

        // Act
        controller.present(.amongOwnWindows)
        controller.bringBack(.amongOwnWindows)

        // Assert
        #expect(panel.orders == [.amongOwnWindows, .amongOwnWindows])
        #expect(panel.level == .normal)
        #expect(!panel.isFloatingPanel)
    }

    /// The shipping app's call window comes to the front of every application, as a floating panel.
    @Test func shippingCallWindowComesToTheFrontOfEveryApp() {
        // Arrange
        let (controller, panel) = Self.callWindow()

        // Act
        controller.present(.onScreen)
        controller.bringBack(.onScreen)

        // Assert
        #expect(panel.orders == [.inFrontOfEveryApp, .inFrontOfEveryApp])
        #expect(panel.level == .floating)
        #expect(panel.isFloatingPanel)
    }

    /// The ring mirror's floating panel, ordered as a test copy orders it, takes the normal level and is ordered among
    /// the app's own windows; as the shipping app orders it, it stays floating and comes to the front of every app.
    @Test func ringPanelIsOrderedAsTheDisplaySays() {
        // Arrange
        let testCopy = OrderRecordingPanel.floating()
        let shipping = OrderRecordingPanel.floating()

        // Act
        SurfaceDisplay.amongOwnWindows.order(testCopy)
        SurfaceDisplay.onScreen.order(shipping)
        SurfaceDisplay.held.order(shipping)

        // Assert
        #expect(testCopy.orders == [.amongOwnWindows])
        #expect(testCopy.level == .normal)
        #expect(shipping.orders == [.inFrontOfEveryApp])
        #expect(shipping.level == .floating)
    }

    /// A call window over a recording panel, built as the controller builds its own.
    private static func callWindow() -> (CallWindowController, OrderRecordingCallPanel) {
        let panel = OrderRecordingCallPanel(contentRect: CGRect(origin: .zero, size: CallWindowLayout.videoSize), styleMask: CallPanel.style, backing: .buffered, defer: true)
        let content = CallWindowContent(.test(.connected(.good), media: .voice))
        let view = CallViewController(
            content: content, actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels())
        let controller = CallWindowController(
            room: content.facts.room, callViewController: view, placement: CallWindowPlacement(frames: MemoryCallWindowFrames()), panel: panel) { _ in }
        return (controller, panel)
    }
}

/// How a recording panel was ordered on screen.
enum RecordedOrdering: Equatable {
    /// `orderFrontRegardless()`.
    case inFrontOfEveryApp
    /// `orderFront(_:)`.
    case amongOwnWindows
}

/// A call panel that records how it is ordered on screen and never reaches the screen.
final class OrderRecordingCallPanel: CallPanel {
    /// The orderings, in order.
    private(set) var orders: [RecordedOrdering] = []

    override func orderFrontRegardless() {
        orders.append(.inFrontOfEveryApp)
    }

    override func orderFront(_ sender: Any?) {
        orders.append(.amongOwnWindows)
    }
}

/// A floating panel, as the ring mirror's, that records how it is ordered on screen and never reaches the screen.
final class OrderRecordingPanel: NSPanel {
    /// The orderings, in order.
    private(set) var orders: [RecordedOrdering] = []

    /// A floating panel configured as the ring mirror's.
    static func floating() -> OrderRecordingPanel {
        let panel = OrderRecordingPanel(contentRect: CGRect(x: 0, y: 0, width: 244, height: 124), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        return panel
    }

    override func orderFrontRegardless() {
        orders.append(.inFrontOfEveryApp)
    }

    override func orderFront(_ sender: Any?) {
        orders.append(.amongOwnWindows)
    }
}
