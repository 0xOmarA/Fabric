import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A17's read of the real unified log as release-report figures (backbone 7.6; owner decision 18, docs/TESTING.md
/// rule 4): two `FabricHost` processes on a `ProcessRig` handle a password user's account, a message the user sends and
/// one bob sends, then each logs the audit canary (`logCanary`: `debug`, `.private`); once both quit, one `log show`
/// over the hosts' pids reads back what the unified log kept of them, of every subsystem. The figures are the entries
/// read, the entries that hold the password, the access token or a message body (target 0) and the canaries found. The
/// store keeps what `logd` persisted on its own schedule, and `debug` entries and private values only with a bundle's
/// `OSLogPreferences`, so a figure here never gates: the gating checks are the compile-time wrapper check
/// (`scripts/check-unloggable.sh`) and the in-process `LogTap` of `SecretsAuditSystemTests` (BB-A17, CR-W13-134). The run fails only when
/// `log show` does not run. Only `scripts/test.sh report` runs it.
@Suite(.scratchDirectory, .reportRun)
struct SecretsLogShowReportTests {
    /// The run's entries in the unified log and the secrets among them.
    @Test func secretsAndUserTextInTheUnifiedLogReport() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let markers = LogShowMarkers()
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            let agent = try await rig.launch(.agent)
            try await rig.settle()
            let poll = try await app.parkedPoll()
            try await rig.post(markers.received, to: room, as: bob, transaction: "log-show-received")
            try await app.waitForAnswer(to: poll)
            try await rig.settle()
            _ = try await app.submitSend(markers.sent, to: room, account: account.key)
            try await rig.settle()
            try await app.command("logCanary", ["text": .string(markers.appCanary)])
            try await agent.command("logCanary", ["text": .string(markers.agentCanary)])
            let pids = [app.pid, agent.pid]
            try await app.quit()
            try await agent.quit()

            // Act
            let entries = try LogShow.entries(of: pids)
            let secrets = [alice.password, alice.accessToken, markers.sent, markers.received]
            let leaks = entries.filter { entry in secrets.contains { entry.contains($0) } }
            let canaries = [markers.appCanary, markers.agentCanary].filter { canary in entries.contains { $0.contains(canary) } }

            // Assert
            try ReportRun.record(try ReportFigure(scenario: "secrets.logShow.entries", unit: .count, samples: [Int64(entries.count)]))
            try ReportRun.record(
                try ReportFigure(scenario: "secrets.logShow.leaks", unit: .count, samples: [Int64(leaks.count)], target: FigureTarget(.median, limit: 0)))
            try ReportRun.record(try ReportFigure(scenario: "secrets.logShow.canariesFound", unit: .count, samples: [Int64(canaries.count)]))
        }
    }
}

/// The texts of one report run: the user's message bodies, which no entry may hold, and the canaries, which an entry
/// holds only when the store kept `debug` entries and private values. A random part keeps an earlier run's entries
/// from matching.
private struct LogShowMarkers: Sendable {
    /// The random part.
    let nonce = UUID().uuidString.lowercased()

    /// The body the app sends.
    var sent: String {
        "log-show-marker-sent-\(nonce)"
    }

    /// The body bob sends.
    var received: String {
        "log-show-marker-received-\(nonce)"
    }

    /// The app's canary.
    var appCanary: String {
        "log-show-canary-app-\(nonce)"
    }

    /// The agent's canary.
    var agentCanary: String {
        "log-show-canary-agent-\(nonce)"
    }
}

/// `log show` over the entries the unified log kept of some processes.
private enum LogShow {
    /// The entries of the last 15 minutes of the processes `pids`, every subsystem and level, each as the message text
    /// the store composes (`eventMessage`).
    static func entries(of pids: [Int32]) throws -> [String] {
        let predicate = pids.map { "processIdentifier == \($0)" }.joined(separator: " OR ")
        let outcome = try ToolRun.run("/usr/bin/log", ["show", "--style", "ndjson", "--info", "--debug", "--last", "15m", "--predicate", predicate])
        guard outcome.status == 0 else {
            throw HarnessFailure.malformed(what: "log show", reason: "exit \(outcome.status): \(outcome.standardError)")
        }
        return Array(outcome.standardOutput.utf8).split(separator: UInt8(ascii: "\n")).compactMap { line in
            try? JSONDocument.parse(Array(line)).root.decode(String.self, at: "eventMessage")
        }
    }
}
