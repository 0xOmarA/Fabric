import AppKit
import FabricPlatform
import Foundation
import Testing

/// The driver's `log-marker` command: the line a real-app leak check writes into the app's own log before it trusts a
/// read of that log (`scripts/acceptance/kit.py`, `LeakScan`). It answers that it logged, and refuses a request without
/// the text or for another process.
@MainActor
struct SuiteDriverLogMarkerTests {
    /// A marker with its text is logged and answered `logged`.
    @Test func aMarkerWithItsTextIsLogged() {
        // Arrange
        let pid = ProcessInfo.processInfo.processIdentifier

        // Act
        let answer = Self.answer(["log-marker", "\(pid)", "leak-scan-marker-0123456789ab"])

        // Assert
        #expect(answer.status == 0 && answer.out == "logged\n" && answer.err.isEmpty)
    }

    /// Without the text, or with an empty one, the request is refused as bad arguments; for another pid too.
    @Test func aMarkerWithoutTextOrForAnotherProcessIsRefused() {
        // Arrange
        let pid = ProcessInfo.processInfo.processIdentifier

        // Act
        let bare = Self.answer(["log-marker", "\(pid)"])
        let empty = Self.answer(["log-marker", "\(pid)", ""])
        let other = Self.answer(["log-marker", "\(pid + 1)", "leak-scan-marker-0123456789ab"])

        // Assert
        #expect(bare.status == 64 && bare.out.isEmpty)
        #expect(empty.status == 64 && empty.out.isEmpty)
        #expect(other.status == 64 && other.err.contains("answers for pid \(pid)"))
    }

    /// The driver's answer to `argv` in this process.
    static func answer(_ argv: [String]) -> SuiteDriverCommands.Answer {
        SuiteDriverCommands.answer(argv, pid: ProcessInfo.processInfo.processIdentifier) { NSApplication.shared }.answer
    }
}
