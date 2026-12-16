import FabricCore
import FabricJSON
@testable import FabricHostKit
import FabricRuntime
import FabricStore
import FabricTestStore
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// AA-B1 and AA-B13 (agent access 14) as counted tests: an agent host composed in the test process (`HostRig`, the
/// production `HostMember` on the manual clocks against `MemoryHomeserver`) idles for two simulated hours, and what
/// agent access costs while no client is connected is read as exact counts, never as CPU or footprint: the clocks'
/// sleepers, the requests sent, the resource census and the account store's rows. The figures behind the same rows
/// (idle CPU over 10 minutes, the footprint A/B) are `AgentAccessReportTests`' and never gate.
@Suite(.scratchDirectory, .serialized)
struct AgentAccessIdleCountTests {
    /// AA-B1 `idleAccessAddsNoWakeupOrResource`: an agent that owns alice's account with agent access on, its listener
    /// up and no client, against the same agent with `--agent-access off`: after two simulated hours both have the same
    /// sleepers at the same distances, sent the same requests, hold the same census but the listener's own entries, and
    /// alice's store holds the same rows (no journal row without a grant).
    @Test func idleAccessAddsNoWakeupOrResource() async throws {
        // Arrange
        let off = IdleAgentRun(name: "access-off", access: .off, account: .owned)
        let on = IdleAgentRun(name: "access-on", access: .on, account: .owned)

        // Act
        let without = try await off.run()
        let with = try await on.run()

        // Assert
        #expect(with.sleepers == without.sleepers)
        #expect(with.requests == without.requests)
        #expect(
            IdleAgentReading.changes(from: without.census, to: with.census) == IdleAgentRun.listenerCensus,
            """
            SQL only with access: \(with.statements.subtracting(without.statements).sorted())
            SQL only without access: \(without.statements.subtracting(with.statements).sorted())
            Idle SQL only with access: \(with.idleStatements.subtracting(without.idleStatements).sorted())
            Idle SQL only without access: \(without.idleStatements.subtracting(with.idleStatements).sorted())
            Census difference before the measured idle stretch: \(IdleAgentReading.changes(from: without.warmedCensus, to: with.warmedCensus))
            """)
        #expect(with.rows == without.rows)
    }

    /// AA-B13 `residentAgentWithoutDemandCostsNoAccountWork`: the agent that default-on keeps resident where there was
    /// none, with agent access on and no client, in both standings, each against the same state with agent access off:
    /// `serving(.noAccounts)` with no account, and `serving(.onDemand)` with alice signed in by an app that quit while
    /// background delivery is off. Over two simulated hours neither sends a request, the on-demand agent owns nothing,
    /// and in both standings agent access adds no sleeper and exactly the listener's census, the same as with an owned
    /// account (AA-B1), so a registered account adds no task, timer or reader of agent access's.
    @Test func residentAgentWithoutDemandCostsNoAccountWork() async throws {
        // Arrange
        let runs = [IdleAccount.none, .signedInByAnAppWithDeliveryOff].flatMap { account in
            [IdleAccess.off, .on].map { access in IdleAgentRun(name: "resident-\(account)-\(access)", access: access, account: account) }
        }

        // Act
        var readings: [IdleAgentReading] = []
        for run in runs {
            readings.append(try await run.run())
        }

        // Assert
        let (emptyOff, emptyOn, residentOff, residentOn) = (readings[0], readings[1], readings[2], readings[3])
        #expect(readings.map(\.requests) == Array(repeating: [:], count: 4))
        #expect(residentOn.plan == "idle")
        #expect(emptyOn.sleepers == emptyOff.sleepers)
        #expect(residentOn.sleepers == residentOff.sleepers)
        #expect(IdleAgentReading.changes(from: emptyOff.census, to: emptyOn.census) == IdleAgentRun.listenerCensus)
        #expect(IdleAgentReading.changes(from: residentOff.census, to: residentOn.census) == IdleAgentRun.listenerCensus)
    }
}

/// One agent host idling for two simulated hours in a fresh `HostRig` (agent access 14): launched with or without
/// agent access, over alice's account it owns, an account an app signed in and quit while background delivery is off,
/// or none, and read once the hours passed.
struct IdleAgentRun: Sendable {
    /// The rig's name.
    let name: String
    /// Whether the agent serves agent access.
    let access: IdleAccess
    /// What account the root holds.
    let account: IdleAccount

    /// The census entries agent access adds to an idle agent with no client, by measure: its process-long tasks, the
    /// same count with no account, with one the agent owns and with one it does not (AA-B1, AA-B13), so none of them is
    /// per account.
    static let listenerCensus: [String: Int] = ["liveTasks": 4]

    /// The idle simulated time each run reads after.
    static let idle: Duration = .seconds(2 * 3_600)

    /// Runs the agent and reads it.
    func run() async throws -> IdleAgentReading {
        try await HostRig.with(named: name) { rig in
            IdleServer.answer(rig.server)
            let requests = MemberRequests()
            var owned: AccountKey?
            switch account {
            case .none:
                break
            case .owned:
                break
            case .signedInByAnAppWithDeliveryOff:
                let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: LocalOnlySignals())
                try await preferences.setBackgroundDelivery(.off)
                let app = try await rig.launch(.app)
                let signedIn = try await rig.signIn("alice", through: app)
                _ = try await app.waitForOwning(signedIn.key)
                try await rig.time.settle()
                _ = try await app.quit()
                try await rig.time.settle()
            }
            let agent = try await rig.launch(.agent, access.arguments, through: { requests.transport(over: $0) })
            let runs = agent.member.environment.runtime.resources.tally(CensusName("sqlite.runs"))
            runs.start()
            if case .owned = account {
                let signedIn = try await rig.signIn("alice", through: agent)
                _ = try await agent.waitForOwning(signedIn.key)
                owned = signedIn.key
            }
            try await rig.time.settle()
            if let owned {
                try await Self.warmKeyRequestRetries(for: owned, on: agent, in: rig)
            }
            try await rig.time.advance(by: Self.idle)
            let mark = requests.sent(by: agent.name).count
            let warmedCensus = MemberResidue.census(of: agent)
            let warmedStatements = runs.reading
            try await rig.time.advance(by: Self.idle)
            let idleStatements = runs.reading.filter { warmedStatements[$0.key] != $0.value }
            let rows: [String: Int]
            if let owned {
                rows = try await MemberResidue.read(agent, account: owned, rig: rig).rows
            } else {
                rows = [:]
            }
            let plan = try await agent.command("probe", ["probe": "servingPlan"]).decode(String.self, at: "plan")
            let census = MemberResidue.census(of: agent)
            return IdleAgentReading(
                sleepers: MemberResidue.sleepers(of: agent.time).sorted(), requests: IdleSchedule.tally(requests.sent(by: agent.name).dropFirst(mark)),
                census: census, rows: rows, plan: plan, statements: Set(runs.stop().keys),
                idleStatements: Set(idleStatements.keys), warmedCensus: warmedCensus)
        }
    }

    /// Gives the account's key-request loop a decryption change after the homeserver clock is known. Its first
    /// startup tick can run before or after that clock is learned, so both runs warm the empty retry query explicitly.
    private static func warmKeyRequestRetries(for account: AccountKey, on agent: RigHost, in rig: HostRig) async throws {
        let owner = try #require(await agent.member.runtime.coordinator.runtime(of: account))
        let known = agent.member.environment.runtime.serverClocks.now(on: account).map { _ in true }
        try #require(known == .known(true), "The idle fixture needs a homeserver clock")
        rig.time.stimulus()
        let version = try await owner.readers.read { _ in () }.version
        owner.feed.publish(CommitRecord(
            commitSeq: version.commitSeq, generation: version.generation, origin: .otherProcess,
            changes: DirtySet([.decryption: [.account]])))
        try await rig.time.settle()
    }
}

/// Whether an idle run's agent serves agent access.
enum IdleAccess: Sendable {
    /// `--agent-access off`.
    case off
    /// `--agent-access on` on a port the system picks, with no client.
    case on

    /// The agent's options.
    var arguments: [String] {
        switch self {
        case .off: []
        case .on: ["--agent-access", "on", "--access-port", "any"]
        }
    }
}

/// What account an idle run's root holds.
enum IdleAccount: Sendable {
    /// None: the agent serves `noAccounts`.
    case none
    /// Alice, signed in through the agent, which owns her account.
    case owned
    /// Alice, signed in through an app host that quit, with background delivery off: the agent serves `onDemand`.
    case signedInByAnAppWithDeliveryOff
}

/// What an idle agent holds and did over the second idle stretch, as exact counts.
struct IdleAgentReading: Sendable {
    /// Each sleeper as `label on clock in distance`, sorted: two sleepers due at the same instant (the import safety net
    /// and the reconcile loop, both 300 s out) wake in the order they registered, which varies from run to run, so the
    /// reading is the set of sleepers, not their wake order.
    let sleepers: [String]
    /// The requests of the second stretch (`METHOD path`) with how often each was made.
    let requests: [String: Int]
    /// The resource census by measure.
    let census: [String: Int]
    /// The owned account's store rows per table; empty with no owned account.
    let rows: [String: Int]
    /// The serving plan the agent reported last (`servingPlan`'s `plan`).
    let plan: String
    /// The SQL texts the agent's connections ran from its launch to the reading (the census's `sqlite.runs`), so a
    /// census that differs names the statements one run ran and the other did not.
    var statements: Set<String> = []
    /// SQL run during the measured idle stretch, before the test reads the store.
    var idleStatements: Set<String> = []
    /// The resource census after warm-up, immediately before the measured idle stretch.
    var warmedCensus: [String: Int] = [:]

    /// The measures whose counts differ from `before` to `after`, each as its change.
    /// The SQLite statement caches are left out: which statements a connection holds depends on which reader of the
    /// pool each read went to, an order no run fixes (`SQLiteCensus`), not on agent access.
    static func changes(from before: [String: Int], to after: [String: Int]) -> [String: Int] {
        Set(before.keys).union(after.keys).filter { !$0.contains("sqlite.statement") }.reduce(into: [:]) { changes, key in
            let moved = (after[key] ?? 0) - (before[key] ?? 0)
            if moved != 0 {
                changes[key] = moved
            }
        }
    }
}
