import AppKit
import FabricTestBeeps
import FabricTestScratchTesting
import SwiftUI
import Testing

/// Every window a test process shows opens on the built-in display in AppKit's own coordinates (FabricTestBeeps'
/// `FabricTestWindows.h`), whoever made it: a child window a system service places by itself (the password AutoFill
/// list, `SPRoundedWindow`, opened at {1369, 693} on the external display on 2026-11-16), an alert begun as a sheet on a
/// host that never showed, an alert run as a panel, which AppKit centres on the main display, and a SwiftUI sheet. Each
/// window ends inside the built-in display and the guard reports nothing.
///
/// Two kinds of check, because AppKit pulls a titled window back onto a display that exists:
/// - the placement's decision and a borderless child window run on stand-in displays as the owner's Mac had them on
///   2026-11-16 (the external one main, the built-in one to its lower left), moved far from any display a Mac has, so
///   they run on every Mac and nothing they move ever shows;
/// - the windows AppKit and SwiftUI place themselves run on the displays attached, and only while a built-in display
///   sits beside another one: on a Mac with one display there is nothing to place, AppKit opens every window on that
///   display, and a stand-in display that does not exist would only see the window pulled back (2026-11-17: an alert
///   panel the placement gave {-1260, -194} on a stand-in was put back at {0, 0} by AppKit). Those are skipped there.
/// The stand-ins are one setting of the process, so this suite runs in a target where no other test shows a window.
@MainActor
@Suite(.serialized)
struct TestWindowPlacementTests {
    /// The stand-in displays' offset from the owner's arrangement: far from any display a Mac has.
    static let far = CGPoint(x: -60000, y: -60000)
    /// The external display, main, with a 25 pt menu bar.
    static let external = CGRect(x: far.x, y: far.y, width: 2560, height: 1440)
    static let externalVisible = CGRect(x: far.x, y: far.y, width: 2560, height: 1415)
    /// The built-in display to its lower left, with the Dock below.
    static let builtin = CGRect(x: far.x - 1728, y: far.y - 734, width: 1728, height: 1117)
    static let builtinVisible = CGRect(x: far.x - 1728, y: far.y - 680, width: 1728, height: 1063)

    /// Displays as the guard and the placement judge them: frames, visible frames and the built-in one's index.
    struct Arrangement {
        let frames: [CGRect]
        let visibleFrames: [CGRect]
        let builtin: Int

        /// Whether `frame` lies on the built-in display and touches no other.
        func onBuiltinAlone(_ frame: CGRect) -> Bool {
            frames[builtin].contains(frame) && fabric_test_windows_touched(frame, frames.map { NSValue(rect: $0) }, UInt(builtin)) == nil
        }
    }

    /// The stand-ins.
    static let standIns = Arrangement(frames: [external, builtin], visibleFrames: [externalVisible, builtinVisible], builtin: 1)

    /// The displays attached, when a built-in one sits beside another one; nil otherwise.
    static var attached: Arrangement? {
        let screens = NSScreen.screens
        guard screens.count > 1, let builtin = screens.firstIndex(where: isBuiltin) else {
            return nil
        }
        return Arrangement(frames: screens.map(\.frame), visibleFrames: screens.map(\.visibleFrame), builtin: builtin)
    }

    /// Whether a built-in display sits beside another one now, read from CoreGraphics' active displays (on any thread,
    /// as Swift Testing asks it).
    nonisolated static var besideAnother: Bool {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 1 else {
            return false
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else {
            return false
        }
        return displays.prefix(Int(count)).contains { CGDisplayIsBuiltin($0) != 0 }
    }

    /// Whether `screen` is the Mac's built-in display.
    static func isBuiltin(_ screen: NSScreen) -> Bool {
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
    }

    /// Runs `body` with the guard and the placement judging by `arrangement`; returns what it returned and the guard's
    /// reports.
    static func judged<Value>(by arrangement: Arrangement, _ body: () throws -> Value) rethrows -> (value: Value, reports: [String]) {
        fabric_test_windows_stand_in(
            arrangement.frames.map { NSValue(rect: $0) }, arrangement.visibleFrames.map { NSValue(rect: $0) }, UInt(arrangement.builtin))
        defer { fabric_test_windows_stand_in(nil, nil, 0) }
        return try TestWindows.expectingOffScreen(body)
    }

    /// Lets AppKit and SwiftUI run what they queued, a bounded number of turns of the main run loop that never wait,
    /// laying `window` out each turn as a frame would.
    static func turns(laying window: NSWindow, until done: () -> Bool) {
        for _ in 0..<200 where !done() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            _ = RunLoop.main.run(mode: .default, before: .distantPast)
        }
    }

    /// The placement's decision is the app's (`WindowScreenPlacement.moved`): a frame on the external display moves into
    /// the built-in display's visible frame at the same fraction of the free room, keeping its size; one on the built-in
    /// display alone stays; one reaching across the border is pulled inside.
    @Test func theDecisionCarriesAFrameAsTheAppsPlacementDoes() {
        // Arrange
        let screens = Self.standIns.frames.map { NSValue(rect: $0) }
        let visible = Self.standIns.visibleFrames.map { NSValue(rect: $0) }
        let shift = { (rect: CGRect) in rect.offsetBy(dx: Self.far.x, dy: Self.far.y) }

        // Act
        let centred = fabric_test_windows_placed(shift(CGRect(x: 880, y: 400, width: 800, height: 615)), screens, visible, 1)
        let staying = fabric_test_windows_placed(shift(CGRect(x: -1500, y: -500, width: 800, height: 600)), screens, visible, 1)
        let across = fabric_test_windows_placed(shift(CGRect(x: -400, y: -500, width: 800, height: 600)), screens, visible, 1)

        // Assert
        #expect(centred == shift(CGRect(x: -1264, y: -456, width: 800, height: 615)))
        #expect(staying == shift(CGRect(x: -1500, y: -500, width: 800, height: 600)))
        #expect(across == shift(CGRect(x: -800, y: -500, width: 800, height: 600)))
    }

    /// A child window a system service places by itself, where the password AutoFill list opened over a sign-in form on
    /// the built-in display, shows on the built-in display, and stays there when it is moved while shown.
    @Test func aChildWindowPlacedOnTheOtherDisplayShowsOnTheBuiltinDisplay() {
        // Arrange
        _ = NSApplication.shared
        let popup = NSPanel(
            contentRect: CGRect(x: Self.far.x + 1369, y: Self.far.y + 693, width: 352, height: 293), styleMask: [.borderless], backing: .buffered,
            defer: true)
        popup.level = NSWindow.Level(rawValue: 101)

        // Act
        let (frames, reports) = Self.judged(by: Self.standIns) { () -> (CGRect, CGRect) in
            popup.orderFront(nil)
            let shown = popup.frame
            popup.setFrameOrigin(CGPoint(x: Self.far.x + 1369, y: Self.far.y + 679))
            return (shown, popup.frame)
        }
        popup.orderOut(nil)

        // Assert
        #expect(Self.standIns.onBuiltinAlone(frames.0), "\(frames.0)")
        #expect(Self.standIns.onBuiltinAlone(frames.1), "\(frames.1)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// An alert begun as a sheet on a host that never showed, which AppKit shows as a window of its own at the frame it
    /// computed on the main display, opens on the built-in display.
    @Test(.enabled(if: besideAnother, "needs the built-in display beside another one"))
    func anAlertAsASheetOfAHostThatNeverShowedOpensOnTheBuiltinDisplay() throws {
        // Arrange
        _ = NSApplication.shared
        let displays = try #require(Self.attached)
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 456), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        let alert = NSAlert()
        alert.messageText = "Turn on encryption?"

        // Act
        let (frame, reports) = Self.judged(by: displays) { () -> CGRect in
            alert.beginSheetModal(for: host)
            return alert.window.frame
        }
        host.endSheet(alert.window)
        alert.window.orderOut(nil)
        host.close()

        // Assert
        #expect(displays.onBuiltinAlone(frame), "\(frame)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// An alert run as a panel, which AppKit centres on the main display before it orders it in, shows on the built-in
    /// display. (Its modal loop is not run here: the panel is centred and ordered in as `runModal` does.)
    @Test(.enabled(if: besideAnother, "needs the built-in display beside another one"))
    func anAlertAsAPanelShowsOnTheBuiltinDisplay() throws {
        // Arrange
        _ = NSApplication.shared
        let displays = try #require(Self.attached)
        let alert = NSAlert()
        alert.messageText = "Quit Fabric?"
        alert.layout()
        alert.window.center()

        // Act
        let (frame, reports) = Self.judged(by: displays) { () -> CGRect in
            alert.window.orderFront(nil)
            return alert.window.frame
        }
        alert.window.orderOut(nil)

        // Assert
        #expect(displays.onBuiltinAlone(frame), "\(frame)")
        #expect(reports.isEmpty, "\(reports)")
    }

    /// A SwiftUI sheet opens on the built-in display: its host, made at AppKit's default place on the main display, is
    /// placed as it is ordered in, and the sheet SwiftUI presents from it attaches there. (SwiftUI presents no sheet
    /// from a host that never showed: it makes the sheet's window and keeps it hidden, 2026-11-17.)
    @Test(.enabled(if: besideAnother, "needs the built-in display beside another one"))
    func aSwiftUISheetOpensOnTheBuiltinDisplay() throws {
        // Arrange
        _ = NSApplication.shared
        let displays = try #require(Self.attached)
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 456), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = NSHostingController(
            rootView: Text("host").sheet(isPresented: .constant(true)) { Text("sheet").frame(width: 300, height: 200) })

        // Act
        let (frames, reports) = Self.judged(by: displays) { () -> (host: CGRect, sheet: CGRect?) in
            host.orderFront(nil)
            Self.turns(laying: host) { host.attachedSheet?.isVisible == true }
            return (host.frame, host.attachedSheet?.frame)
        }
        if let sheet = host.attachedSheet {
            host.endSheet(sheet)
            sheet.orderOut(nil)
        }
        host.orderOut(nil)
        host.contentViewController = nil
        host.close()

        // Assert
        let sheet = try #require(frames.sheet, "SwiftUI presented no sheet")
        #expect(displays.onBuiltinAlone(frames.host), "\(frames.host)")
        #expect(displays.onBuiltinAlone(sheet), "\(sheet)")
        #expect(reports.isEmpty, "\(reports)")
    }
}
