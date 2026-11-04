import Darwin
import FabricCore
import Foundation
import Testing

/// What L25 leaves alone: in-process crash scopes, teardown, other signals and mentions.
struct Teardown {
    /// A crash scope halts a world in process.
    @Test func scopeHaltsTheWorld() async throws {
        // Arrange
        let rule = CrashScopeRule(name: "store.beforeCommit", match: .every, action: .halt)

        // Act
        let outcome = try await CrashPoints.withRules([rule], world: URL(filePath: "/tmp/w")) { _ in 1 }

        // Assert
        #expect(outcome == 1)
    }

    /// A child ended in teardown, and one asked to stop with SIGTERM.
    @Test func childEndsInTeardown() throws {
        // Arrange
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        try child.run()
        defer { child.terminate() }

        // Act
        kill(child.processIdentifier, SIGTERM)

        // Assert
        #expect(child.processIdentifier > 0)
    }

    /// A failing rule and its text; a word that only contains kill.
    static let failing = CrashPointRule(name: "sync.afterParse", index: .any, action: .fail)
    /// Rule text that fails instead of killing.
    static let text = "sync.afterParse=fail"
    /// A count of kills, and a stream ended, which is no process.
    static func ends(_ stream: TrackedStream) { stream.terminate(); _ = skillLevel(); _ = killCount }
    /// The SQLite test world's in-process kill (a trailing closure only) and a liveness probe, which kill no process.
    static func halts(_ world: SQLiteTestWorld, _ pid: pid_t) -> Bool { world.kill { _ in kill(pid, 0) == 0 } }
    // CrashPoints.arm(rule); kill(pid, SIGKILL); host.kill(); "crashAt" in a comment
    /// Doc comments name `CrashPoints.arm`, `.terminate` and `kill(pid, SIGKILL)` too.
    static let note = 0
}
