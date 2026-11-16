import AppKit
import FabricTestBeeps
import FabricTestScratchTesting
import SwiftUI
import Testing

/// Every window a test process shows opens on the built-in display in AppKit's own coordinates (FabricTestBeeps'
/// `FabricTestWindows.h`), whoever made it: a SwiftUI sheet and an alert begun on a host that never showed, an alert run
/// as a panel, which AppKit centres on the main display, and a child window a system service places by itself (the
/// password AutoFill list, `SPRoundedWindow`, opened at {1369, 693} on the external display on 2026-11-16). The displays
/// are stood in for as the owner's Mac has them since then: the external one main at the origin, 2560 x 1440, and the
/// built-in one to its lower left. Each window ends inside the built-in display and the guard reports nothing. The
/// stand-ins are one setting of the process, so this suite runs in a target where no other test shows a window.
@MainActor
@Suite(.serialized)
struct TestWindowPlacementTests {
    /// The external display, main, with a 25 pt menu bar.
    static let external = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    static let externalVisible = CGRect(x: 0, y: 0, width: 2560, height: 1415)
    /// The built-in display to its lower left, with the Dock below.
    static let builtin = CGRect(x: -1728, y: -734, width: 1728, height: 1117)
    static let builtinVisible = CGRect(x: -1728, y: -680, width: 1728, height: 1063)

    /// Runs `body` with the guard and the placement judging by the stand-in displays, the built-in one the target;
    /// returns what it returned and the guard's reports.
    static func onStandIns<Value>(_ body: () throws -> Value) rethrows -> (value: Value, reports: [String]) {
        fabric_test_windows_stand_in([NSValue(rect: external), NSValue(rect: builtin)], [NSValue(rect: externalVisible), NSValue(rect: builtinVisible)], 1)
        defer { fabric_test_windows_stand_in(nil, nil, 0) }
        let (value, reports) = try TestWindows.expectingOffScreen(body)
        return (value, reports)
    }

    /// Whether `frame` lies on the built-in stand-in alone.
    static func onBuiltinAlone(_ frame: CGRect) -> Bool {
        builtin.contains(frame) && fabric_test_windows_touched(frame, [NSValue(rect: external), NSValue(rect: builtin)], 1) == nil
    }

    /// A host window that never shows, at AppKit's default place: the main display's origin.
    static func host() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 456), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    /// Lets AppKit and SwiftUI run what they queued, a bounded number of turns of the main run loop that never wait.
    static func turns(until done: () -> Bool) {
        for _ in 0..<200 where !done() {
            _ = RunLoop.main.run(mode: .default, before: .distantPast)
        }
    }

    /// A SwiftUI sheet presented from a host that never showed opens as a window of its own beside the host's frame:
    /// it opens on the built-in display.
    @Test func aSwiftUISheetOfAHostThatNeverShowedOpensOnTheBuiltinDisplay() throws {
        // Arrange
        _ = NSApplication.shared
        let host = Self.host()
        host.contentViewController = NSHostingController(rootView: Text("host").sheet(isPresented: .constant(true)) { Text("sheet").frame(width: 300, height: 200) })

        // Act
        let (sheet, reports) = Self.onStandIns { () -> NSWindow? in
            Self.turns { host.attachedSheet != nil || NSApp.windows.contains { $0 !== host && $0.isVisible } }
            return host.attachedSheet ?? NSApp.windows.first { $0 !== host && $0.isVisible }
        }
        let frame = sheet?.frame
        if let sheet {
            host.endSheet(sheet)
            sheet.orderOut(nil)
        }
        host.contentViewController = nil
        host.close()

        // Assert
        let opened = try #require(frame, "no sheet window showed")
        #expect(Self.onBuiltinAlone(opened), "\(opened)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// An alert begun as a sheet on a host that never showed opens on the built-in display.
    @Test func anAlertAsASheetOfAHostThatNeverShowedOpensOnTheBuiltinDisplay() {
        // Arrange
        _ = NSApplication.shared
        let host = Self.host()
        let alert = NSAlert()
        alert.messageText = "Turn on encryption?"

        // Act
        let (frame, reports) = Self.onStandIns { () -> CGRect in
            alert.beginSheetModal(for: host)
            return alert.window.frame
        }
        host.endSheet(alert.window)
        alert.window.orderOut(nil)
        host.close()

        // Assert
        #expect(Self.onBuiltinAlone(frame), "\(frame)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// An alert run as a panel, which AppKit centres on the main display before it orders it in, shows on the built-in
    /// display. (Its modal loop is not run here: the panel is centred and ordered in as `runModal` does.)
    @Test func anAlertAsAPanelShowsOnTheBuiltinDisplay() {
        // Arrange
        _ = NSApplication.shared
        let alert = NSAlert()
        alert.messageText = "Quit Fabric?"
        alert.layout()
        alert.window.center()

        // Act
        let (frame, reports) = Self.onStandIns { () -> CGRect in
            alert.window.orderFront(nil)
            return alert.window.frame
        }
        alert.window.orderOut(nil)

        // Assert
        #expect(Self.onBuiltinAlone(frame), "\(frame)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// A child window a system service places by itself, where the password AutoFill list opened over a sign-in form on
    /// the built-in display, shows on the built-in display, and stays there when it is moved while shown.
    @Test func aChildWindowPlacedOnTheOtherDisplayShowsOnTheBuiltinDisplay() {
        // Arrange
        _ = NSApplication.shared
        let host = NSWindow(contentRect: CGRect(x: -1728, y: -450, width: 1280, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        let popup = NSPanel(contentRect: CGRect(x: 1369, y: 693, width: 352, height: 293), styleMask: [.borderless], backing: .buffered, defer: true)
        popup.level = NSWindow.Level(rawValue: 101)

        // Act
        let (frames, reports) = Self.onStandIns { () -> (CGRect, CGRect) in
            popup.orderFront(nil)
            let shown = popup.frame
            popup.setFrameOrigin(CGPoint(x: 1369, y: 679))
            return (shown, popup.frame)
        }
        popup.orderOut(nil)
        host.close()

        // Assert
        #expect(Self.onBuiltinAlone(frames.0), "\(frames.0)")
        #expect(Self.onBuiltinAlone(frames.1), "\(frames.1)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// The placement's decision is the app's (`WindowScreenPlacement.moved`): a frame on the external display moves into
    /// the built-in display's visible frame at the same fraction of the free room, keeping its size; one on the built-in
    /// display alone stays; one reaching across the border is pulled inside.
    @Test func theDecisionCarriesAFrameAsTheAppsPlacementDoes() {
        // Arrange
        let screens = [NSValue(rect: Self.external), NSValue(rect: Self.builtin)]
        let visible = [NSValue(rect: Self.externalVisible), NSValue(rect: Self.builtinVisible)]

        // Act
        let centred = fabric_test_windows_placed(CGRect(x: 880, y: 400, width: 800, height: 615), screens, visible, 1)
        let staying = fabric_test_windows_placed(CGRect(x: -1500, y: -500, width: 800, height: 600), screens, visible, 1)
        let across = fabric_test_windows_placed(CGRect(x: -400, y: -500, width: 800, height: 600), screens, visible, 1)

        // Assert
        #expect(centred == CGRect(x: -1264, y: -456, width: 800, height: 615))
        #expect(staying == CGRect(x: -1500, y: -500, width: 800, height: 600))
        #expect(across == CGRect(x: -800, y: -500, width: 800, height: 600))
    }
}
