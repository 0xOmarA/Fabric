import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// ES-B12's process-level check (C75, ES 2.1; PLAN W13.1): what idle processes ask the server for.
///
/// The coordinator-level counterpart is W3.1's `idleCoordinatorIssuesNoRequestWithoutCallers`; this one runs the two
/// roles as processes on one root, the app owning the account and the agent standing by, with the fault proxy counting
/// every request either of them makes.
@Suite(.serialized, .scratchDirectory)
struct IdleRequestsSystemTests {
    /// `idleProcessesMakeOnlyLongPolls` (system variant): an app-role host owns an encrypted account that has caught up
    /// with a room and a peer, and an agent-role host on the same root stands by. Over 10 idle minutes the proxy sees
    /// nothing but `/sync` long polls: at most 21 held polls of 30 s (ES-B12's owner allowance; the account's token
    /// does not expire, so no refresh is allowed either), never two `/sync` requests of the account in flight at once
    /// (the standing-by agent, a non-owner, makes none), and the polls the server answers early stay within one more
    /// than the held ones (a poll answered at once in a loop would be a storm).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(20)))
    func idleProcessesMakeOnlyLongPolls() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("idle", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let settled = try await bob.sendText("settled before the idle window", to: room)
            try await scenario.waitForPlaced([settled], account: account, through: app)
            try await IdleSettling.waitUntilOnlyLongPolls(through: scenario.proxy)
            try await scenario.proxy.resetCounters()

            // Act
            let idle = try await IdleMeasurement.measure(app.pid, proxy: scenario.proxy, for: IdleSettling.window)
            let syncs = try await scenario.proxy.counters().sync(token: account.user.accessToken, since: .present)

            // Assert
            #expect(idle.others.isEmpty, "idle requests other than /sync long polls: \(idle.others)")
            #expect(idle.heldPolls >= 1)
            #expect(idle.heldPolls <= 21, "held long polls: \(idle.heldPolls)")
            #expect(idle.earlyPolls <= idle.heldPolls + 1, "early long polls: \(idle.earlyPolls)")
            #expect(syncs?.maxInFlight == 1, "concurrent /sync requests of the account: \(String(describing: syncs))")
            #expect(!agent.hasExited)
            #expect(!app.hasExited)
        }
    }
}

/// The idle window of ES-B12 and how a scenario reaches it.
enum IdleSettling {
    /// ES-B12's window: 10 idle minutes.
    static let window = Duration.seconds(600)

    /// Waits until the proxy's newest requests are two long polls in a row with nothing else in between, the sign that
    /// the owner's start-up work (key upload, bootstrap, the first catch-up) is over and it only waits on the server.
    static func waitUntilOnlyLongPolls(through proxy: FaultProxy, timeout: Duration = .seconds(180)) async throws {
        let marker = try await proxy.addRule(SystemSync.longPoll, .delay(.zero, at: .request))
        let mark = try await proxy.log().count
        try await eventually("the owner only long-polls", timeout: timeout, interval: .milliseconds(500)) {
            let entries = try await proxy.log(since: mark)
            guard let last = entries.lastIndex(where: { $0.path != SystemSync.path || !$0.faults.contains("delay") }) else {
                return entries.count >= 2
            }
            return entries.count - last - 1 >= 2
        }
        try await proxy.removeRule(marker)
    }
}
