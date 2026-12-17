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
        let sessions: [[String: Any]?] = [
            [ScreenLockCheck.lockedKey: 1, ScreenLockCheck.consoleKey: 1], [ScreenLockCheck.lockedKey: true],
            [ScreenLockCheck.consoleKey: 0], [ScreenLockCheck.consoleKey: false], [ScreenLockCheck.lockedKey: 0, ScreenLockCheck.consoleKey: 1],
            [:], nil,
        ]

        let states = sessions.map(ScreenLockCheck.state(of:))

        #expect(states == [.locked, .locked, .locked, .locked, .unlocked, .unlocked, .unlocked])
    }

    /// An explicit Accessibility request cannot be combined with a command channel.
    @Test func ownersOneTimeRequestsParse() throws {
        let program = "/Applications/Fabric Test Driver.app/Contents/MacOS/FabricTestDriver"

        let accessibility = try DriverInvocation.parse([program, "--request-accessibility"])
        let mixed = Result { () throws(DriverArgumentError) in try DriverInvocation.parse([program, "--request-accessibility", "--channel", "/Users/someone/channel"]) }

        #expect(accessibility == .requestListing)
        #expect((try? mixed.get()) == nil)
    }

    @Test func instructionsNameThePagesAndTheRequest() {
        let bundle = "/Users/someone/build/Fabric Test Driver.app"

        let accessibility = AccessibilityTrustCheck.instruction(bundlePath: bundle)

        #expect(accessibility.contains("Device Control and Data Access") && accessibility.contains("--request-accessibility") && accessibility.contains(bundle))
        #expect(accessibility.range(of: "--request-accessibility")?.lowerBound ?? accessibility.endIndex < (accessibility.range(of: "Device Control")?.lowerBound ?? accessibility.startIndex))
    }
}
