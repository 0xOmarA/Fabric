import AppKit
import FabricTestBeeps
import FabricTestScratchTesting
import Testing

/// Every window a test process shows opens on the built-in display in AppKit's own coordinates (FabricTestBeeps'
/// `FabricTestWindows.h`), whoever made it: as a window is ordered in, and on a sheet's host as the sheet begins, the
/// hooks first give it its placed frame (`fabric_test_windows_place_for_showing`), so a child window a system service
/// places by itself (the password AutoFill list, `SPRoundedWindow`, at {1369, 693} on the external display on
/// 2026-11-16) and the free-standing sheets and alerts of a host that never showed (whose frames AppKit computes from
/// the host's) open there.
///
/// The displays are stood in for as the owner's Mac had them on 2026-11-16 (the external one main, the built-in one to
/// its lower left), moved far from any display a Mac has, and no window is ordered in: a gating test puts nothing on
/// screen. What these tests hold is the decision and the step the hooks run; that the hooks run it, as AppKit,
/// SwiftUI and the system order their windows in, shows in a whole run with an external display attached, whose window
/// guard reports nothing. The stand-ins are one setting of the process, so this suite runs in a target where no other
/// test shows a window.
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

    /// The stand-ins as the C side takes them.
    static var frames: [NSValue] { [NSValue(rect: external), NSValue(rect: builtin)] }
    static var visibleFrames: [NSValue] { [NSValue(rect: externalVisible), NSValue(rect: builtinVisible)] }

    /// Whether `frame` lies on the built-in stand-in and touches no other.
    static func onBuiltinAlone(_ frame: CGRect) -> Bool {
        builtin.contains(frame) && fabric_test_windows_touched(frame, frames, 1) == nil
    }

    /// `frame` on the owner's arrangement, moved onto the far stand-ins.
    static func shifted(_ frame: CGRect) -> CGRect {
        frame.offsetBy(dx: far.x, dy: far.y)
    }

    /// Runs `body` with the placement judging by the stand-ins.
    static func onStandIns<Value>(_ body: () throws -> Value) rethrows -> Value {
        fabric_test_windows_stand_in(frames, visibleFrames, 1)
        defer { fabric_test_windows_stand_in(nil, nil, 0) }
        return try body()
    }

    /// The placement's decision is the app's (`WindowScreenPlacement.moved`): a frame on the external display moves into
    /// the built-in display's visible frame at the same fraction of the free room, keeping its size; one on the built-in
    /// display alone stays; one reaching across the border is pulled inside.
    @Test func theDecisionCarriesAFrameAsTheAppsPlacementDoes() {
        // Arrange
        let centred = Self.shifted(CGRect(x: 880, y: 400, width: 800, height: 615))
        let staying = Self.shifted(CGRect(x: -1500, y: -500, width: 800, height: 600))
        let across = Self.shifted(CGRect(x: -400, y: -500, width: 800, height: 600))

        // Act
        let placed = [centred, staying, across].map { fabric_test_windows_placed($0, Self.frames, Self.visibleFrames, 1) }

        // Assert
        #expect(placed[0] == Self.shifted(CGRect(x: -1264, y: -456, width: 800, height: 615)))
        #expect(placed[1] == staying)
        #expect(placed[2] == Self.shifted(CGRect(x: -800, y: -500, width: 800, height: 600)))
    }

    /// A child window a system service places by itself where the password AutoFill list opened, on the external
    /// display, takes a frame on the built-in display as it is about to show, its size kept.
    @Test func aWindowAboutToShowOnTheOtherDisplayTakesTheBuiltinDisplay() {
        // Arrange
        let popup = NSPanel(
            contentRect: Self.shifted(CGRect(x: 1369, y: 693, width: 352, height: 293)), styleMask: [.borderless], backing: .buffered, defer: true)
        popup.level = NSWindow.Level(rawValue: 101)

        // Act
        let frame = Self.onStandIns { () -> CGRect in
            fabric_test_windows_place_for_showing(popup)
            return popup.frame
        }

        // Assert
        #expect(Self.onBuiltinAlone(frame), "\(frame)")
        #expect(frame.size == CGSize(width: 352, height: 293))
        #expect(!popup.isVisible)
    }

    /// The host of a sheet, made at AppKit's default place on the main display and never shown, takes a frame on the
    /// built-in display as a sheet begins on it, so the sheet AppKit then shows as a window of its own beside the host's
    /// frame (an alert's, SwiftUI's) opens there.
    @Test func aSheetsHostThatNeverShowedTakesTheBuiltinDisplay() {
        // Arrange
        let host = NSWindow(contentRect: Self.shifted(CGRect(x: 0, y: 0, width: 720, height: 456)), styleMask: [.borderless], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false

        // Act
        let frame = Self.onStandIns { () -> CGRect in
            fabric_test_windows_place_for_showing(host)
            return host.frame
        }
        host.close()

        // Assert
        #expect(Self.onBuiltinAlone(frame), "\(frame)")
        #expect(frame.size == CGSize(width: 720, height: 456))
    }

    /// A window already on the built-in display keeps its frame: the step moves nothing that needs no move.
    @Test func aWindowOnTheBuiltinDisplayStays() {
        // Arrange
        let frame = Self.shifted(CGRect(x: -1500, y: -500, width: 400, height: 300))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false

        // Act
        let after = Self.onStandIns { () -> CGRect in
            fabric_test_windows_place_for_showing(window)
            return window.frame
        }
        window.close()

        // Assert
        #expect(after == frame)
    }
}
