import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// One acknowledging `/sync` stream per account across processes (backbone 2.6, 3.3; C12, C55): whatever the
/// handovers, at no moment do two `FabricHost` processes have a `since`-carrying `/sync` open for the account's token,
/// nothing nio sends meanwhile is lost or duplicated, and a process that does not own the account sends no `/sync` at
/// all.
@Suite(.serialized, .scratchDirectory)
struct SyncExclusivitySystemTests {
    /// BB-A6: 50 handovers half a second apart (an app launches, quits, launches and is killed, and the owning agent is killed and started
    /// again, ten times over) while nio rotates its Megolm session and sends a message every 500 ms. The relay counting
    /// connected clients never sees two `since`-carrying `/sync` of the token open at once; every message is decrypted
    /// in the store, and each is placed once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(15)))
    func onlyOneSyncRequestInFlightAcrossHandovers() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let relay = try await SyncRelay.start(upstream: scenario.proxy.url, folder: scenario.folder)
            var agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("exclusive", through: agent, homeserver: relay.url)
            var generation = try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let sending = RunFlag()
            let sender = Task {
                var sent: [EventId] = []
                var index = 0
                while await sending.isRunning {
                    _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                    sent.append(try await bob.sendText("a6-\(index)", to: room))
                    index += 1
                    try await Task.sleep(for: .milliseconds(500))
                }
                return sent
            }

            // Act
            var app: SystemHost?
            for step in 0..<50 {
                try await Task.sleep(for: .milliseconds(500))
                switch step % 5 {
                case 0, 2:
                    let launched = try await scenario.launch(.app)
                    generation = try await launched.waitForOwning(account.key, after: generation)
                    app = launched
                case 1:
                    try await app?.quit()
                    app = nil
                    generation = try await agent.waitForOwning(account.key, after: generation)
                case 3:
                    try await app?.kill()
                    app = nil
                    generation = try await agent.waitForOwning(account.key, after: generation)
                default:
                    try await agent.kill()
                    agent = try await scenario.launch(.agent)
                    generation = try await agent.waitForOwning(account.key, after: generation)
                }
            }
            await sending.stop()
            let sent = try await sender.value
            let reader = agent
            try await eventually("every message is decrypted", timeout: .seconds(120), interval: .milliseconds(200)) {
                let decrypted = Set(try await reader.timeline(of: room, account: account.key).filter { $0.body != nil }.map(\.event))
                return decrypted.isSuperset(of: sent.map(\.rawValue))
            }
            let timeline = try await reader.timeline(of: room, account: account.key)
            let counts = try await relay.counts(of: account.user.accessToken)
            await relay.stop()

            // Assert
            #expect(counts.maxInFlight == 1)
            #expect(counts.total > 50)
            #expect(sent.count >= 40)
            #expect(sent.allSatisfy { event in timeline.filter { $0.event == event.rawValue }.count == 1 })
            #expect(sent.allSatisfy { event in timeline.first { $0.event == event.rawValue }?.body != nil })
        }
    }

    /// C55 `nonOwnerProcessIssuesNoSyncRequests` (ES 2.1; backbone 2.6): the agent owns the account, whose homeserver
    /// is a relay naming the process behind every `/sync` (`SyncAttribution.byProcess`), and is frozen with `SIGSTOP`
    /// at a moment it holds no lock (`QuietStop`), so it keeps its lease. An app host then launches and asks for the
    /// account, answers store probes, writes a command to the inbox and, ten seconds of awake time later, escalates and
    /// is refused (its probe answers the stopped holder `unconfirmed`: the `holderProbe` event, PN 4.4): a stopped
    /// holder is never confirmed or signalled (PN 1.3.3), so the app keeps waiting. Over that
    /// window, from the app's launch to the refusal, no `/sync` of the token, with or without `since`, comes from the
    /// app, and none arrives without a sender. Once the agent runs again it yields, and the app's own `/sync` requests
    /// as the owner are attributed to it, so the relay does see that process when it syncs.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func nonOwnerProcessIssuesNoSyncRequests() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let relay = try await SyncRelay.start(upstream: scenario.proxy.url, folder: scenario.folder, attribution: .byProcess)
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("nonowner", through: agent, homeserver: relay.url)
            let token = account.user.accessToken
            try await agent.waitForOwning(account.key)
            try await relay.waitForSync(of: token, from: agent.pid)
            try await agent.stopHoldingNoLock(QuietStop.locks(of: account, in: scenario))
            let windowStart = try await relay.syncs(of: token).count

            // Act
            let app = try await scenario.launch(.app)
            try await eventually("the app asks for the account", timeout: .seconds(60), interval: .milliseconds(20)) {
                app.ownership(of: account.key).contains { $0.state == "acquiring" }
            }
            for probe in ["position", "ownership", "intents", "deviceBootstrap"] {
                _ = try await app.probe(probe, account: account.key)
            }
            try await app.command("submit", ["account": .string(account.key.rawValue), "createRoom": ["name": "c55"]])
            try await app.advanceAwake(by: .seconds(12), step: .seconds(2))
            try await eventually("the app's escalation is refused", timeout: .seconds(60), interval: .milliseconds(20)) {
                app.holderProbes().contains { $0.pid == agent.pid && $0.answer == "unconfirmed" }
            }
            let window = try await relay.syncs(of: token).dropFirst(windowStart)
            let ownedInWindow = app.ownership(of: account.key).contains { $0.state == "owning" }
            let windowEnd = windowStart + window.count
            try await agent.controller.resume()
            try await app.waitForOwning(account.key, timeout: .seconds(90))
            try await relay.waitForSync(of: token, from: app.pid, skipping: windowEnd, timeout: .seconds(90))
            let afterHandover = try await relay.syncs(of: token).dropFirst(windowEnd)

            // Assert
            #expect(!ownedInWindow)
            #expect(window.allSatisfy { $0.sender != .process(app.pid) })
            #expect(window.allSatisfy { $0.sender != .unattributed })
            #expect(afterHandover.contains { $0.sender == .process(app.pid) })
        }
    }
}
