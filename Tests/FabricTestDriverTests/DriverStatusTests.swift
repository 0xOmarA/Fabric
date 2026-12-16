@testable import FabricTestDriver
import FabricTestChannel
import Foundation
import Testing

/// The driver's grant and screen reads (DESIGN.md 4.4, ES 1.13.7): the screen-lock read of the session dictionary, and
/// the owner's one-time start options.
@MainActor
@Suite
struct DriverStatusTests {
    /// A session whose screen is locked, or that is not on the console, reads as locked; an unlocked session on the
    /// console, an empty dictionary and no dictionary read as unlocked.
    @Test func screenLockFollowsTheSessionDictionary() {
        // Arrange
        let sessions: [[String: Any]?] = [
            [ScreenLockCheck.lockedKey: 1, ScreenLockCheck.consoleKey: 1], [ScreenLockCheck.lockedKey: true],
            [ScreenLockCheck.consoleKey: 0], [ScreenLockCheck.consoleKey: false], [ScreenLockCheck.lockedKey: 0, ScreenLockCheck.consoleKey: 1],
            [:], nil,
        ]

        // Act
        let states = sessions.map(ScreenLockCheck.state(of:))

        // Assert
        #expect(states == [.locked, .locked, .locked, .locked, .unlocked, .unlocked, .unlocked])
    }

    /// The Screen Recording request option alone starts the owner's one-time Screen Recording request, as the
    /// Accessibility request option starts the Accessibility one; neither is accepted beside a channel.
    @Test func ownersOneTimeRequestsParse() throws {
        // Arrange
        let program = "/Applications/Fabric Test Driver.app/Contents/MacOS/FabricTestDriver"

        // Act
        let screen = try DriverInvocation.parse([program, "--request-screen-recording"])
        let accessibility = try DriverInvocation.parse([program, "--request-accessibility"])
        let mixed = Result { () throws(DriverArgumentError) in try DriverInvocation.parse([program, "--request-screen-recording", "--channel", "/Users/someone/channel"]) }

        // Assert
        #expect(screen == .requestScreenRecording)
        #expect(accessibility == .requestListing)
        #expect((try? mixed.get()) == nil)
    }

    /// The owner's instructions name the bundle, the right System Settings pages on macOS 27 (Screen & System Audio
    /// Recording; Device Control and Data Access for Accessibility) and the start option that lists the driver.
    @Test func instructionsNameThePagesAndTheRequest() {
        // Arrange
        let bundle = "/Users/someone/build/Fabric Test Driver.app"

        // Act
        let screen = ScreenRecordingCheck.instruction(bundlePath: bundle)
        let accessibility = AccessibilityTrustCheck.instruction(bundlePath: bundle)

        // Assert
        #expect(screen.contains("Screen & System Audio Recording") && screen.contains("--request-screen-recording") && screen.contains(bundle))
        #expect(accessibility.contains("Device Control and Data Access") && accessibility.contains("--request-accessibility") && accessibility.contains(bundle))
        #expect(accessibility.range(of: "--request-accessibility")?.lowerBound ?? accessibility.endIndex < (accessibility.range(of: "Device Control")?.lowerBound ?? accessibility.startIndex))
    }
}
