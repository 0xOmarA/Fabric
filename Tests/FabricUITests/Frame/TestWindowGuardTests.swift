import AppKit
import FabricTestBeeps
import FabricTestScratchTesting
import Testing

/// The window guard of every test process (FabricTestBeeps' `FabricTestWindows.h`, `TestWindows`): it is installed in
/// this process, and its decision names each display other than the requested one that a window's frame touches, and
/// none for a frame on the requested display alone. The displays here are made up, so the decision is checked on every
/// Mac without putting a window on screen; the guard reads the attached displays itself when it runs.
@Suite
struct TestWindowGuardTests {
    /// Two displays side by side as the owner's Mac has them: the external one main at the origin, the built-in one to
    /// its left.
    static let external = CGRect(x: 0, y: 0, width: 2560, height: 1440)
    static let builtin = CGRect(x: -1728, y: 0, width: 1728, height: 1117)
    static var screens: [NSValue] { [NSValue(rect: external), NSValue(rect: builtin)] }

    /// The guard replaced the window and menu calls in this test process, which has AppKit.
    @Test func guardIsInstalledInATestProcessWithAppKit() {
        // Arrange
        _ = NSScreen.self

        // Act
        let watching = TestWindows.isWatching

        // Assert
        #expect(watching)
    }

    /// A frame on the external display, as the test window's text input bubble stood at (445, 483) on 2026-11-13, is
    /// named with the display it touches.
    @Test func frameOnAnotherDisplayNamesThatDisplay() {
        // Arrange
        let bubble = CGRect(x: 445, y: 483, width: 121, height: 59)

        // Act
        let touched = fabric_test_windows_touched(bubble, Self.screens, 1)

        // Assert
        #expect(touched == NSStringFromRect(Self.external))
    }

    /// A frame on the requested display alone touches nothing else.
    @Test func frameOnTheRequestedDisplayTouchesNoOther() {
        // Arrange
        let window = CGRect(x: -1500, y: 200, width: 800, height: 600)

        // Act
        let touched = fabric_test_windows_touched(window, Self.screens, 1)

        // Assert
        #expect(touched == nil)
    }

    /// A frame across the border is named: part of it shows on the other display.
    @Test func frameAcrossTheBorderNamesTheOtherDisplay() {
        // Arrange
        let window = CGRect(x: -400, y: 200, width: 800, height: 600)

        // Act
        let touched = fabric_test_windows_touched(window, Self.screens, 1)

        // Assert
        #expect(touched == NSStringFromRect(Self.external))
    }

    /// With the requested display not attached (no target), every display a frame touches is named.
    @Test func withoutTheRequestedDisplayEveryTouchedDisplayIsNamed() {
        // Arrange
        let window = CGRect(x: 100, y: 100, width: 10, height: 10)

        // Act
        let touched = fabric_test_windows_touched(window, Self.screens, UInt(NSNotFound))

        // Assert
        #expect(touched == NSStringFromRect(Self.external))
    }
}
