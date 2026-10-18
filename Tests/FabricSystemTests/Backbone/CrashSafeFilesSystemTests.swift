import FabricCore
import FabricJSON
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
    /// otherwise stand in for a damaged main file, and whose torn header is what a log restarted over unflushed pages
    /// leaves). The next app host, its runtime held, reports both
    /// files recreated, the damaged copies sit renamed aside, and the account store is byte-identical to its state
    /// before the damage; once the runtime starts, nio's next message is shown and the first is not shown again.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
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
            try await eventually("the first message is shown", timeout: .seconds(60), interval: .milliseconds(200)) {
                try !journal.alertingAdds(mentioning: "first alert").isEmpty
            }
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
            try await eventually("the second message is shown", timeout: .seconds(60), interval: .milliseconds(200)) {
                try !journal.alertingAdds(mentioning: "second alert").isEmpty
            }

            // Assert
            #expect(try ready.data.decode(String.self, at: "agentStatus") == "recreated")
            #expect(try ready.data.decode(String.self, at: "uiState") == "recreated")
            #expect(!before.isEmpty)
            #expect(after == before)
            #expect(recovered.filter { $0.hasPrefix("agent.sqlite") && !damaged.contains($0) }.count >= 1)
            #expect(recovered.filter { $0.hasPrefix("ui.sqlite") && !damaged.contains($0) }.count >= 1)
            #expect(try journal.alertingAdds(mentioning: "first alert").count == 1)
            #expect(try journal.alertingAdds(mentioning: "second alert").count == 1)
            #expect(second.channel.events(named: "presenter").contains { (try? $0.data.decode(String.self, at: "call")) == "add" })
        }
    }

    /// `crashLoopOnLargeCatchUpKeepsOneSpillFile` (system variant of W6.1's): a 5 MB catch-up waits for the account;
    /// 50 times an app host acquires, spills the response to `staging/spill/` and is killed at the parse's crash
    /// point. After every kill the spill folder holds at most `sync.json` (each acquisition empties it and the reader
    /// writes the one fixed name); a last host applies the catch-up, and the folder still holds at most that file.
    ///
    /// The 5 MB are 90 state events of 58 KB sent into a room the user already joined while no host runs, so the
    /// stream must deliver them as the room's state changes whatever the server's sync shape: with `state_after` and
    /// with legacy `state` alike. Sent before the join, they reached the stream only as a newly joined room's full
    /// state, which a server without `use_state_after` need not send in the stream (the sweep's `spec-minimum` drops
    /// that flag): Fabric then read the room's state through its bootstrap instead, and no `/sync` body spilled.
    ///
    /// The join can land in the account's first response, the skeleton, which plans the room for the app's bootstrap
    /// job (DC 6.5): the first host then quits only once its bootstrap plan has no room left to run. A host that quit
    /// with the room still pending left the 5 MB state to the next hosts' bootstrap chunk, which spills under its own
    /// name, `bootstrap.json`, beside the stream's `sync.json` (backbone 2.1). The catch-up counts as applied once the
    /// last of the 90 events is placed: the room's timeline already held its creation and join from the first host,
    /// so a timeline that is merely not empty says nothing about the catch-up, whose body may then still be arriving
    /// as `sync.json.partial`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func crashLoopOnLargeCatchUpKeepsOneSpillFile() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let first = try await scenario.launch(.app)
            let account = try await scenario.signIn("spill", through: first)
            try await first.waitForOwning(account.key)
            let creator = try await scenario.instance.registerUser(prefix: "creator")
            let heavy = try await scenario.createRoom(named: "heavy", by: creator, inviting: account.user)
            try await scenario.join(heavy, as: account)
            try await scenario.waitForJoined([heavy], account: account, through: first)
            try await first.waitUntilNoBootstrapPending(of: account)
            try await first.quit()
            let filled = try await scenario.fillState(of: heavy, by: creator, count: 90, size: 58_000)
            let spill = scenario.root.appending(path: "accounts/\(account.key.rawValue)/staging/spill", directoryHint: .isDirectory)
            var crashes = 0
            var listings: [[String]] = []

            // Act
            for _ in 0..<50 {
                let doomed = try await scenario.launch(
                    .app, crashPoints: [CrashPointRule(name: "sync.afterParse", index: .any, action: .terminate)])
                if try await doomed.waitForCrashPoint() {
                    crashes += 1
                }
                listings.append(RootFiles.entries(of: spill))
            }
            let last = try await scenario.launch(.app)
            try await last.waitForOwning(account.key)
            try await scenario.waitForPlaced(Array(filled.suffix(1)), account: account, through: last, timeout: .seconds(120))
            let final = RootFiles.entries(of: spill)

            // Assert
            #expect(crashes == 50)
            #expect(listings.allSatisfy { $0.isEmpty || $0 == ["sync.json"] })
            #expect(listings.contains(["sync.json"]))
            #expect(final.isEmpty || final == ["sync.json"], "the spill folder after the catch-up: \(final)")
        }
    }
}

extension SystemHost {
    /// Waits until this app host's bootstrap plan has no room left to run (every row `done`, or no row at all when no
    /// skeleton planned a room), so no later host of the root inherits a pending chunk of `account`'s (DC 6.5).
    func waitUntilNoBootstrapPending(of account: SystemAccount, timeout: Duration = .seconds(120)) async throws {
        try await eventually("the bootstrap plan has no room left to run", timeout: timeout, interval: .milliseconds(200)) {
            let states = try await probe("bootstrapPlan", account: account.key).decode([Int64].self, at: "states")
            return states.allSatisfy { $0 == CatchUpRooms.planDone }
        }
    }
}
