import FabricCore
import FabricJSON
import FabricNotify
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Damage that the crash-safe files and the spill folder absorb without touching primary data (backbone 2.1, 2.4,
/// 3.1; PN 1.8.4; R3-PERFORMANCE-09).
@Suite(.serialized, .scratchDirectory)
struct CrashSafeFilesSystemTests {
    /// BB-A29: an app host shows nio's first message; with every host stopped, bytes of the closed `agent.sqlite` and
    /// `ui.sqlite` are flipped (the header and second page of each file and of its write-ahead log, whose frames would
    /// otherwise stand in for a damaged main file). The next app host, its runtime held, reports both files recreated,
    /// the damaged copies sit renamed aside, and the account store is byte-identical to its state before the damage;
    /// once the runtime starts, nio's next message is shown and the first is not shown again. The torn-write half (a log
    /// restarted over pages no sync covered) is cut at every durable instant in process by `PowerLossMatrixTests`.
    @Test(.reservedServerSlots(1))
    func tornCrashSafeFilesAreRecreatedWithoutStoppingDelivery() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let journal = NotificationJournal(file: scenario.center)
            let first = try await scenario.launch(.app)
            let account = try await scenario.signIn("torn", through: first)
            try await first.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            try await bob.sendText("first alert", to: room)
            try await first.waitForAlertingAdd(mentioning: "first alert", in: journal)
            try await first.quit()
            let store = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let storeFiles = ["store.sqlite", "store.sqlite-wal"]
            let before = try RootFiles.digests(of: storeFiles, in: store)
            for name in ["agent.sqlite", "agent.sqlite-wal", "ui.sqlite", "ui.sqlite-wal"] {
                try RootFiles.flipBytes(of: scenario.root.appending(path: name, directoryHint: .notDirectory), in: [0..<100, 4_096..<4_196])
            }
            let damaged = RootFiles.entries(of: scenario.root)

            // Act
            let second = try await scenario.launch(.app, arguments: ["--runtime", "held"])
            let ready = try await second.channel.waitForEvent(named: "ready")
            let after = try RootFiles.digests(of: storeFiles, in: store)
            let recovered = RootFiles.entries(of: scenario.root)
            try await second.command("start")
            try await second.waitForOwning(account.key)
            try await bob.sendText("second alert", to: room)
            let shown = try await second.waitForAlertingAdd(mentioning: "second alert", in: journal)

            // Assert
            #expect(try ready.data.decode(String.self, at: "agentStatus") == "recreated")
            #expect(try ready.data.decode(String.self, at: "uiState") == "recreated")
            #expect(!before.isEmpty)
            #expect(after == before)
            #expect(recovered.filter { $0.hasPrefix("agent.sqlite") && !damaged.contains($0) }.count >= 1)
            #expect(recovered.filter { $0.hasPrefix("ui.sqlite") && !damaged.contains($0) }.count >= 1)
            #expect(try journal.alertingAdds(mentioning: "first alert").count == 1)
            #expect(try journal.alertingAdds(mentioning: "second alert").count == 1)
            #expect(try shown.data.decode(String.self, at: "role") == "app")
        }
    }
}

extension SystemHost {
    /// Waits for this host's presenter to report the add of an alerting notification whose body mentions `text`, and
    /// returns that `presenter` event.
    ///
    /// The host writes the shared center's journal before it reports the add on its control line (`HostPresenter`),
    /// so the wait is for the report itself, event-driven, and the journal holds the request by the time the report
    /// arrives: the report's identifier is matched against the journal's alerting adds that mention `text`. Waiting on
    /// the journal instead would race the report, and a test reading the reports afterwards could miss the last one.
    @discardableResult
    func waitForAlertingAdd(mentioning text: String, in journal: NotificationJournal) async throws -> PeerEvent {
        try await channel.waitForEvent(named: "presenter") { data in
            guard (try? data.decode(String.self, at: "call")) == "add", let identifier = try? data.decode(String.self, at: "identifier") else {
                return false
            }
            let shown = (try? journal.alertingAdds(mentioning: text)) ?? []
            return shown.contains { $0.identifier.rawValue == identifier }
        }
    }
}
