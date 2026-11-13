import FabricCore
import FabricJSON
import FabricNotify
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Damage that the crash-safe files and the spill folder absorb without touching primary data (backbone 2.1, 2.4,
/// 3.1; PN 1.8.4; R3-PERFORMANCE-09), on a `ProcessRig`: the damage is done to closed files, which only an exited
/// process leaves (an in-process member's SQLite connections and their shared write-ahead-log index outlive its run,
/// so the next member would read the damaged pages through them and never meet the damage).
@Suite(.scratchDirectory)
struct CrashSafeFilesSystemTests {
    /// BB-A29: an app host shows Bob's first message; with every host exited, bytes of the closed `agent.sqlite` and
    /// `ui.sqlite` are flipped (the header and second page of each file and of its write-ahead log, whose frames would
    /// otherwise stand in for a damaged main file). The next app host, its runtime held, reports both files recreated,
    /// the damaged copies sit renamed aside, and the account store is byte-identical to its state before the damage;
    /// once the runtime starts, Bob's next message is shown once, by that host, and the first is not shown again. The
    /// torn-write half (a log restarted over pages no sync covered) is cut at every durable instant in process by
    /// `PowerLossMatrixTests`.
    @Test
    func tornCrashSafeFilesAreRecreatedWithoutStoppingDelivery() async throws {
        try await ProcessRig.with(storeSyncs: .declared) { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let journal = NotificationJournal(file: rig.center)
            let first = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: first)
            _ = try await first.waitForOwning(account.key)
            try await TornFiles.deliver("first alert", to: room, as: bob, through: first, in: rig)
            let firstShown = try journal.alertingAdds(mentioning: "first alert").count
            try await first.quit()
            let store = rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let storeFiles = ["store.sqlite", "store.sqlite-wal"]
            let before = try RootFiles.digests(of: storeFiles, in: store)
            for name in ["agent.sqlite", "agent.sqlite-wal", "ui.sqlite", "ui.sqlite-wal"] {
                try RootFiles.flipBytes(of: rig.root.appending(path: name, directoryHint: .notDirectory), in: [0..<100, 4_096..<4_196])
            }
            let damaged = RootFiles.entries(of: rig.root)

            // Act
            let second = try await rig.launch(.app, arguments: ["--runtime", "held"])
            let ready = try #require(second.events(named: "ready").first)
            let after = try RootFiles.digests(of: storeFiles, in: store)
            let recovered = RootFiles.entries(of: rig.root)
            try await second.command("start")
            _ = try await second.waitForOwning(account.key)
            try await TornFiles.deliver("second alert", to: room, as: bob, through: second, in: rig)
            let shown = try journal.alertingAdds(mentioning: "second alert").map(\.identifier.rawValue)
            let addsBySecond = second.events(named: "presenter").compactMap { event -> String? in
                guard (try? event.data.decode(String.self, at: "call")) == "add" else {
                    return nil
                }
                return try? event.data.decode(String.self, at: "identifier")
            }

            // Assert
            #expect(firstShown == 1)
            #expect(try ready.data.decode(String.self, at: "agentStatus") == "recreated")
            #expect(try ready.data.decode(String.self, at: "uiState") == "recreated")
            #expect(!before.isEmpty)
            #expect(after == before)
            #expect(recovered.filter { $0.hasPrefix("agent.sqlite") && !damaged.contains($0) }.count >= 1)
            #expect(recovered.filter { $0.hasPrefix("ui.sqlite") && !damaged.contains($0) }.count >= 1)
            #expect(try journal.alertingAdds(mentioning: "first alert").count == 1)
            #expect(shown.count == 1)
            #expect(addsBySecond.filter { shown.contains($0) } == shown)
            #expect(rig.launched.map(\.storeSyncs) == rig.launched.map { _ in "declared" })
        }
    }
}

/// The deliveries of the torn-files scenario on a `ProcessRig`.
enum TornFiles {
    /// Bob posts `text` into `room` while `host` owns the account and has its long poll parked; once tuwunel answered
    /// that poll, the rig settles, its clocks pass the reconciler's coalescing so the notification is presented, and it
    /// settles again.
    static func deliver(_ text: String, to room: RoomId, as bob: TestAccount, through host: ProcessRigHost, in rig: ProcessRig) async throws {
        try await rig.settle()
        let poll = try await host.parkedPoll()
        _ = try await rig.post(text, to: room, as: bob, transaction: text.replacingOccurrences(of: " ", with: "-"))
        try await host.waitForAnswer(to: poll)
        try await rig.settle()
        try await rig.advance(by: PresentationReconciler.coalescing)
        try await rig.settle()
    }
}
