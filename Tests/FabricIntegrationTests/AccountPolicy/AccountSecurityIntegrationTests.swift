import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Settings' account security against tuwunel (R093, R018, R165, R095), through the backends as `AccountSettings`
/// composes them over the production owner (`AccountSecuritySettings.composed`, `ContactSettings.composed`) and the
/// presence setting over the app's surface: a changed password signs in and keeps the other session, signing out
/// everywhere and deactivating end tokens on the server and enter this Mac's logout journal, tuwunel's disabled
/// `m.3pid_changes` sends nothing, and the presence choice reaches the server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountSecurityIntegrationTests {
    /// Alice changes her password from Settings, answering the server's password stage with her current password: the
    /// new password signs in, the old one is refused, and the session her registration opened still works.
    @Test func passwordChangedFromSettingsSignsInWithTheNewPasswordAndKeepsOtherSessions() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let security = run.accountSecurity(stages: RefusingSheet())
            let newPassword = "N3w-Passw0rd!"

            // Act
            let outcome = await security.changePassword(current: run.user.password, new: newPassword, otherSessions: .keep)
            let withNew = try await Self.login(run.user, password: newPassword, on: run.scenario.instance)
            let withOld = try await Self.login(run.user, password: run.user.password, on: run.scenario.instance)
            let other = try await Self.whoami(run.user, on: run.scenario.instance)

            // Assert
            #expect(outcome == .changed)
            #expect(withNew == 200)
            #expect(withOld == 403)
            #expect(other == 200)
        }
    }

    /// Sign Out of All Devices from Settings: `POST /logout/all` ends the registration's session too, and this Mac's
    /// account enters the logout journal.
    @Test func signOutEverywhereFromSettingsEndsEveryTokenAndEntersTheJournal() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let security = run.accountSecurity(stages: RefusingSheet())
            let consent = DestructiveConsent(confirming: .account(run.account))
            let before = try await Self.whoami(run.user, on: run.scenario.instance)

            // Act
            let outcome = await security.signOutEverywhere(consent: consent)
            let after = try await Self.whoami(run.user, on: run.scenario.instance)
            let logouts = try await run.requests { $0.method == "POST" && $0.path == "/_matrix/client/v3/logout/all" }

            // Assert
            #expect(before == 200)
            #expect(outcome == .departed(.journalEntered(.loggingOut(.stoppingOwners), .notReported)))
            #expect(after == 401)
            #expect(logouts.map(\.status) == [200])
        }
    }

    /// Deactivate Account… from Settings: the server's password stage is answered through the sheet, the account enters
    /// the logout journal with tuwunel's `id_server_unbind_result` (`no-support`: it knows no identity server), and
    /// tuwunel refuses Alice's password afterwards.
    @Test func deactivationFromSettingsThroughThePasswordStageEntersTheJournal() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let security = run.accountSecurity(stages: PasswordSheet(password: run.user.password))
            let consent = DestructiveConsent(confirming: .account(run.account))

            // Act
            let outcome = await security.deactivate(erasure: .keepContent, consent: consent)
            let login = try await Self.login(run.user, password: run.user.password, on: run.scenario.instance)
            let sent = try await run.requests { $0.method == "POST" && $0.path == "/_matrix/client/v3/account/deactivate" }

            // Assert
            #expect(outcome == .departed(.journalEntered(.loggingOut(.stoppingOwners), .identityServerUnbind(.noSupport))))
            #expect(sent.map(\.status) == [401, 200])
            #expect(login != 200)
        }
    }

    /// tuwunel lists no addresses for Alice and disables `m.3pid_changes`: the list is read empty, and adding an address
    /// is refused with the capability before any token request or add reaches the server.
    @Test func tuwunelsDisabledContactChangesListNothingAndSendNothing() async throws {
        try await AccountPolicyRun.with { @MainActor run in
            // Arrange
            let contacts = run.contacts(stages: RefusingSheet())

            // Act
            await contacts.refresh()
            let listed = contacts.contacts
            let added = await contacts.add(.email("alice@example.org"))
            let writes = try await run.requests { $0.method == "POST" && $0.path.hasPrefix("/_matrix/client/v3/account/3pid") }

            // Assert
            #expect(listed == .loaded([]))
            #expect(added == .notPermittedByServer(.capability(.threePidChanges)))
            #expect(writes.isEmpty)
        }
    }

    /// "Show when I'm online" turned off from Settings: once the owner's `sync.presence` is acknowledged, another device
    /// of the user reads `offline` from the server, and a setting built afterwards reads the stored choice as hidden. Each
    /// wait is registered, so a stall names the one it stopped at (it stopped once at load 200 with none registered).
    @Test func presenceTurnedOffFromSettingsIsPublishedAsOffline() async throws {
        try await AppSurfaceScenario.with(user: "alice") { scenario in
            // Arrange
            let surface = scenario.surface
            let otherDevice = ServerSide(scenario.user, at: scenario.server.serverURL)
            let presence = PresenceSetting(readers: surface.readers, feed: surface.feed, commands: surface.commands)

            // Act
            let recorded = await presence.setShowOnline(false)
            let readers = surface.readers
            let time = scenario.time
            let acknowledged = try await PendingWaits.shared.awaiting("the owner's sync.presence acknowledged") { () async throws in
                try await Self.untilCommitted("the owner's sync.presence acknowledged", feed: surface.feed, time: time, idle: time.activity) { () async -> Bool? in
                    await Self.acknowledged(in: readers) ? true : nil
                }
            }
            let served = try await PendingWaits.shared.awaiting("the other device's presence read") { () async throws in
                try await otherDevice.presence(of: scenario.user.userID)
            }
            let reread = PresenceSetting(readers: surface.readers, feed: surface.feed, commands: surface.commands)
            reread.startFollowing()
            let shown = try await PendingWaits.shared.awaiting("the reread setting to read the stored choice") { () async throws in
                try await Self.untilCommitted(
                    "the reread setting to read the stored choice", feed: surface.feed, time: time, idle: AtRestBesideLongPolls(activity: time.activity)
                ) { @MainActor () async -> OnlineVisibility? in
                    reread.showOnline == .notRead ? nil : reread.showOnline
                }
            }

            // Assert
            let entries = try await scenario.proxy.log()
            let wire = Self.presenceWire(entries)
            #expect(recorded == .recorded)
            #expect(acknowledged == true)
            #expect(served.state == "offline", "what set presence, in the order the proxy received it: \(wire)")
            #expect(shown == .hidden)
        }
    }

    /// The first non-nil `read`, now and at each commit of `feed`. When the app goes idle with nothing found, its manual
    /// clock moves to its next deadline (a sync the loaded Mac cut is tried again after its wait) and the wait goes on,
    /// at most a minute of the clock; past that it fails with the clock's report. The plain commit wait parked here at
    /// load 200 until the watchdog stopped it, with nothing to say why.
    static func untilCommitted<Value: Sendable>(
        _ what: String, feed: ChangeFeed, time: ManualTimeSource, idle: some CommitIdleSource, _ read: @escaping @Sendable () async -> Value?
    ) async throws -> Value {
        var passed = Duration.zero
        while true {
            do {
                return try await CommitWait.until(feed: feed, idle: idle, read)
            } catch .idle {
                guard let next = time.nextDeadline, passed + next.after <= .seconds(60) else {
                    throw CommitStall(what: what, report: "\(time.report)")
                }
                passed += next.after
                await time.advance(by: next.after)
            }
        }
    }

    /// The requests in `entries` that set presence (`/sync` with its `set_presence`, `PUT /presence`), one line each in
    /// the order they reached the proxy, with their status and faults, so a presence read that is not the last choice
    /// names the request that set it.
    nonisolated static func presenceWire(_ entries: [ProxyLogEntry]) -> String {
        entries.filter { $0.path == "/_matrix/client/v3/sync" || $0.path.hasPrefix("/_matrix/client/v3/presence/") }.map { entry in
            let presence = entry.query["set_presence"].map { "set_presence=\($0)" } ?? ""
            return "\(entry.index) \(entry.method) \(entry.path) \(presence) timeout=\(entry.query["timeout"] ?? "-") status \(entry.status.map(String.init) ?? "open") faults \(entry.faults)"
        }.joined(separator: "; ")
    }

    /// The status of a password login of `account` with `password` (`POST /login`), straight at tuwunel.
    nonisolated static func login(_ account: TestAccount, password: String, on instance: TuwunelInstance) async throws -> Int {
        let body: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(account.userID.rawValue)], "password": .string(password),
        ]
        return try await instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/login", body: body), as: nil).status
    }

    /// The status of `GET /account/whoami` with `account`'s registration token, straight at tuwunel.
    nonisolated static func whoami(_ account: TestAccount, on instance: TuwunelInstance) async throws -> Int {
        try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: account).status
    }

    /// Whether the server acknowledged the newest presence choice.
    nonisolated static func acknowledged(in readers: ReaderPool) async -> Bool {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(SettingsPresenceProbe.current, NoBindings()).first }.value == 1
        } catch {
            return false
        }
    }
}

/// A sheet these tests never expect to be asked: it cancels.
struct RefusingSheet: UIAResponder {
    /// Cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}

/// Whether the server acknowledged the newest presence choice: 1 when it did.
private enum SettingsPresenceProbe: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// 1 or 0.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT sent_revision IS NOT NULL AND sent_revision = revision FROM presence_outbox WHERE id = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A commit wait that found the app idle and nothing due within its minute: what it waited for and the clock's report.
struct CommitStall: Error, CustomStringConvertible {
    /// What the wait was for.
    let what: String
    /// The manual clock's report at the stall.
    let report: String

    /// The stall in words.
    var description: String { "\(what): the app went idle with nothing due within a minute; \(report)" }
}

/// The app at rest apart from its requests on the wire. The reread setting reads the stored choice without a commit, and
/// the app's sync long poll waits on the network all the time, so a wait for a commit or for plain idleness parked for
/// good when the read ended after the wait's first look; at rest beside the long polls, the wait reads once more.
struct AtRestBesideLongPolls: CommitIdleSource {
    /// The app's tracked activity.
    let activity: Activity

    /// Returns once no tracked task is busy and every parked one waits only on the network.
    func untilIdle() async -> ActivityWaitEnd {
        await activity.quiescent(waitingOnlyOn: ["net.exchange"])
    }
}
