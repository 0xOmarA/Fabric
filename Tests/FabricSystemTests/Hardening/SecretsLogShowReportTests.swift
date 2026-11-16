import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// BB-A17's read of the real unified log (backbone 7.6; owner decision 18, docs/TESTING.md rule 4): two `FabricHost`
/// processes on a `ProcessRig` handle a user's account, a message the user sends and one bob sends, then each logs the
/// audit canary (`logCanary`: `debug`, `.private`); once both quit, one `log show` over the hosts' pids reads back what
/// the unified log kept of them, of every subsystem. This is the only check of what `os.Logger` actually receives
/// (`UnifiedLogShape.write`'s privacy mapping) and of what a framework or package in the process logs on its own,
/// neither of which `LogTap` hears.
///
/// The gating test fails when the log kept nothing of the run, when an entry holds the access token or a message
/// body, or when an entry shows the user's ID, bob's or the room's in clear (as written or percent-encoded, as a request
/// path carries it): these hosts carry no `OSLogPreferences`,
/// so a private or hash-masked value is `<private>` or a mask there, and an identifier in clear was logged public. The
/// rig signs in with the account's token, so no password is typed and none is looked for. The report test records the
/// same run's figures for the release report, and fails on a leak too.
@Suite(.scratchDirectory)
struct SecretsLogShowSystemTests {
    /// The run's entries in the unified log hold no secret, no message body and no identifier in clear.
    @Test func theUnifiedLogKeepsNoSecretBodyOrIdentifierInClear() async throws {
        // Arrange
        let markers = LogShowMarkers()

        // Act
        let read = try await LogShowRun.run(markers)

        // Assert
        #expect(!read.entries.isEmpty, "log show read nothing of the hosts")
        #expect(read.leaks.isEmpty, "entries holding a secret or a body: \(read.leaks.prefix(3))")
        #expect(read.identifiersInClear.isEmpty, "entries showing an identifier in clear: \(read.identifiersInClear.prefix(3))")
    }
}

/// The same read as release-report figures: the entries read, the entries that hold the access token or a message
/// body (target 0, and a failure) and the canaries found, which the store keeps only with a bundle's
/// `OSLogPreferences`. Only `scripts/test.sh report` runs it.
@Suite(.scratchDirectory, .reportRun)
struct SecretsLogShowReportTests {
    /// The run's entries in the unified log and the secrets among them.
    @Test func secretsAndUserTextInTheUnifiedLogReport() async throws {
        // Arrange
        let markers = LogShowMarkers()

        // Act
        let read = try await LogShowRun.run(markers)

        // Assert
        try ReportRun.record(try ReportFigure(scenario: "secrets.logShow.entries", unit: .count, samples: [Int64(read.entries.count)]))
        try ReportRun.record(
            try ReportFigure(scenario: "secrets.logShow.leaks", unit: .count, samples: [Int64(read.leaks.count)], target: FigureTarget(.median, limit: 0)))
        try ReportRun.record(try ReportFigure(scenario: "secrets.logShow.canariesFound", unit: .count, samples: [Int64(read.canaries.count)]))
        #expect(read.leaks.isEmpty, "entries holding a secret or a body: \(read.leaks.prefix(3))")
    }
}

/// One run of two hosts and what `log show` kept of it.
private struct LogShowRun: Sendable {
    /// Every entry's message.
    let entries: [String]
    /// The entries holding the access token or a message body.
    let leaks: [String]
    /// The entries showing a user's or the room's ID in clear.
    let identifiersInClear: [String]
    /// The canaries found.
    let canaries: [String]

    /// Runs the hosts with `markers` as the run's texts and reads the log.
    static func run(_ markers: LogShowMarkers) async throws -> LogShowRun {
        try await ProcessRig.with { rig in
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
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

            let entries = try LogShow.entries(of: pids)
            let secrets = [alice.accessToken, markers.sent, markers.received]
            let identifiers = [alice.userID.rawValue, bob.userID.rawValue, room.rawValue]
            return LogShowRun(
                entries: entries, leaks: entries.filter { entry in secrets.contains { entry.contains($0) } },
                // a request path or URL carries an ID percent-encoded, so each entry is also read decoded
                identifiersInClear: entries.filter { entry in
                    identifiers.contains { entry.contains($0) || (entry.removingPercentEncoding ?? entry).contains($0) }
                },
                canaries: [markers.appCanary, markers.agentCanary].filter { canary in entries.contains { $0.contains(canary) } })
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
