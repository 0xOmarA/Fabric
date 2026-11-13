import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestServer
import Foundation
import Testing

/// The logouts of PN-S41 on the in-process rig, each run from an agent member that owns the account, with the three
/// notifications of bob's messages posted.
enum LogoutCase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// A logout and its wipe, with no network until the wipe is done.
    case wipe
    /// The same logout, its agent's crash world halted between the notifications' removal and the directory's deletion
    /// (every later point of the world fails, as the process's death would leave it), then severed: a kill there.
    case wipeKilledBeforeDeletion
    /// A soft logout that keeps everything.
    case softLoggedOut

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The account's notifications delivered at the end.
    var expectedDelivered: Int {
        switch self {
        case .wipe, .wipeKilledBeforeDeletion: 0
        case .softLoggedOut: 3
        }
    }

    /// Whether the case kills the journal after the removal, with the account directory still in place.
    var killsBeforeDeletion: Bool {
        switch self {
        case .wipe, .softLoggedOut: false
        case .wipeKilledBeforeDeletion: true
        }
    }

    /// Whether the registry still lists the account at the end: a wipe's journal removes the row last.
    var keepsTheRegistryRow: Bool {
        switch self {
        case .wipe, .wipeKilledBeforeDeletion: false
        case .softLoggedOut: true
        }
    }

    /// The label of adds the test journals itself, standing for what the platform still shows.
    static let platform = "platform"

    /// How many times the soft logout's agent is restarted before the app launches.
    static let restarts = 10

    /// How each member of the soft logout's restarts ends: an orderly quit each, the last agent's included.
    var expectedRestartEnds: [MemberEnd] {
        switch self {
        case .wipe, .wipeKilledBeforeDeletion: []
        case .softLoggedOut: [MemberEnd](repeating: .quit, count: Self.restarts + 1)
        }
    }

    /// The server logout the journal sends (`POST /logout`) with the session's own token, outside any account scope.
    static let serverLogout = RequestPattern(.post, "/_matrix/client/v3/logout")

    /// Runs the case; `posted` are the three notifications' adds by text.
    func run(_ catchUp: CatchUpRig, room: RoomId, posted: [String: [CenterAdd]]) async throws -> LogoutOutcome {
        let rig = catchUp.rig
        let key = catchUp.account.key
        switch self {
        case .wipe:
            try await Self.postFromTheApp(catchUp, room: room)
            let outage = RigOutage.begin(catchUp)
            rig.server.answerAlways(Self.serverLogout, with: .fault(.notConnected))
            let addsBefore = try rig.center.adds().count
            try await catchUp.owner.command("logout", ["account": .string(key.rawValue)])
            try await Self.passOffline(catchUp)
            let wiped = !RigFiles.accountDirectoryExists(key, in: rig)
            try await catchUp.bob.send(text: "after-wipe-s41", in: room)
            try await Self.finishJournal(catchUp, through: catchUp.owner, after: outage)
            return try LogoutOutcome(catchUp, addsBefore: addsBefore, wipedOffline: wiped, killedBeforeDeletion: false)
        case .wipeKilledBeforeDeletion:
            try await Self.postFromTheApp(catchUp, room: room)
            let outage = RigOutage.begin(catchUp)
            rig.server.answerAlways(Self.serverLogout, with: .fault(.notConnected))
            let addsBefore = try rig.center.adds().count
            catchUp.owner.scope.arm(CrashScopeRule(name: "notify.afterNotificationWipeBeforeDelete", match: .every, action: .halt))
            try await catchUp.owner.command("logout", ["account": .string(key.rawValue)])
            try await Self.passOffline(catchUp)
            let halted = Self.haltedAtTheWipe(catchUp.owner.scope.life)
            catchUp.owner.sever()
            try await catchUp.owner.bringToEnd(.leave)
            let directoryKept = halted && RigFiles.accountDirectoryExists(key, in: rig)
            let lost = try #require(posted.allAdds.first)
            try SharedNotificationCenter(file: RigFiles.center(of: rig)).append(.add(lost.request, build: lost.build, presenter: Self.platform))
            let resumed = try await rig.launch(.agent)
            try await Self.passOffline(catchUp)
            let wiped = !RigFiles.accountDirectoryExists(key, in: rig)
            try await catchUp.bob.send(text: "after-wipe-s41", in: room)
            try await Self.finishJournal(catchUp, through: resumed, after: outage)
            return try LogoutOutcome(catchUp, addsBefore: addsBefore, wipedOffline: wiped, killedBeforeDeletion: directoryKept)
        case .softLoggedOut:
            let patterns = RigSoftLogout.begin(catchUp)
            try await rig.time.advance(by: RigSoftLogout.longPoll)
            try await catchUp.settlePresented()
            let ended = RigHealth.anyContains(RigHealth.states(of: key, from: catchUp.owner), "sessionEnded")
            let addsBefore = try rig.center.adds().count
            var current = catchUp.owner
            var ends: [MemberEnd] = []
            for _ in 0..<Self.restarts {
                ends.append(try await Self.stop(current, in: rig))
                current = try await rig.launch(.agent)
                try await catchUp.settlePresented()
            }
            ends.append(try await Self.stop(current, in: rig))
            _ = try await rig.launch(.app)
            try await catchUp.settlePresented()
            for pattern in patterns {
                rig.server.stopAnswering(pattern)
            }
            return try LogoutOutcome(softLogout: catchUp, posted: posted, addsBefore: addsBefore, sessionEnded: ended, ends: ends)
        }
    }

    /// Lets the offline time pass: the clocks move by `RetryProfile.mustSucceed`'s cap, the longest backoff any of the
    /// owner's failing requests waits before its next attempt (its jitter only shortens it), so every step the logout
    /// can take without the network is taken, and the rig settles past the reconciler's coalescing.
    private static func passOffline(_ catchUp: CatchUpRig) async throws {
        try await catchUp.rig.time.advance(by: RetryProfile.mustSucceed.cap)
        try await catchUp.settlePresented()
    }

    /// Whether `life` is the crash world's death at the logout wipe's own point.
    private static func haltedAtTheWipe(_ life: CrashWorldLife) -> Bool {
        guard case .halted(let boundary) = life else {
            return false
        }
        return boundary.point.name == "notify.afterNotificationWipeBeforeDelete"
    }

    /// Stops `host` as `SIGTERM` stops an agent, lets the stop's work reach rest, and then moves the clocks by the
    /// agent's stop bound (`HostMember.agentStopBound`), which an agent's stop waits on its own clock; returns how its run
    /// ended (an orderly quit when every lease ended in time). The signal is a stimulus, so the rig settles before the
    /// advance (`RigTime`): the advance's own start at rest waits for each member's activity, which counts the stop's
    /// store work on its dedicated thread as parked, while the rig's settle waits for that work to end; without it the
    /// bound's sleeper can wake before the yield's writes are done, and a stop that needs no clock time reads as
    /// bounded. A stop that waits on its own clock still parks on its sleepers here and races the bound, as a process's
    /// does.
    private static func stop(_ host: RigHost, in rig: HostRig) async throws -> MemberEnd {
        host.signalTerminate()
        try await rig.time.settle()
        try await rig.time.advance(by: HostMember.agentStopBound)
        return await host.runEnd()
    }

    /// The app posts one notification while it owns, then quits, and the agent owns again: notifications of both
    /// roles, the agent owning the account at a lease newer than the app's.
    private static func postFromTheApp(_ catchUp: CatchUpRig, room: RoomId) async throws {
        let app = try await catchUp.rig.launch(.app)
        let appGeneration = try await app.waitForOwning(catchUp.account.key)
        try await catchUp.bob.send(text: "app-posted-s41", in: room)
        try await catchUp.settlePresented()
        try await app.quit()
        _ = try await catchUp.owner.waitForOwning(catchUp.account.key, after: appGeneration)
        try await catchUp.settlePresented()
    }

    /// Brings the network back (`outage` ended, the server logout answered as a server that ends the session answers
    /// it, `host` woken so a request that failed meanwhile goes out again at once)
    /// and moves the clocks by `RetryProfile.mustSucceed`'s cap, the longest backoff the journal's server logout can
    /// wait before its next attempt (its jitter only shortens it): the journal's last step, after the server logout,
    /// removes the registry row, and from then on no member can own the account or post for it, so the notifications
    /// the test reads next are final.
    private static func finishJournal(_ catchUp: CatchUpRig, through host: RigHost, after outage: RigOutage) async throws {
        catchUp.rig.server.stopAnswering(serverLogout)
        catchUp.rig.server.answerAlways(serverLogout, with: .response(.ok([:])))
        try await outage.end(waking: host)
        try await catchUp.rig.time.advance(by: RetryProfile.mustSucceed.cap)
        try await catchUp.settlePresented()
    }
}

/// What a PN-S41 case observed.
struct LogoutOutcome: Sendable {
    /// The account's notifications delivered at the end.
    let deliveredAfter: Int
    /// The account's adds after the logout began, the test's own stand-in for the platform aside: any add of a wipe
    /// case, an alerting one of the soft logout.
    let addsAfter: Int
    /// Presented rows of the three notifications recorded dismissed (the soft logout's store is kept).
    let dismissedRows: Int
    /// The journal was killed after the removal with the account directory still in place.
    let killedBeforeDeletion: Bool
    /// The account's directory was gone before the network came back (a wipe), or the soft logout was reported as
    /// `sessionEnded` health.
    let reachedWithoutNetwork: Bool
    /// The registry of the last owner still lists the account.
    let listed: Bool
    /// How each agent of the soft logout's restarts ended, in order; empty for a wipe.
    let restartEnds: [MemberEnd]

    /// The outcome of a wipe case, read after its journal finished.
    init(_ catchUp: CatchUpRig, addsBefore: Int, wipedOffline: Bool, killedBeforeDeletion: Bool) throws {
        let prefix = NotificationIdentifier.accountPrefix(catchUp.account.key)
        let rig = catchUp.rig
        deliveredAfter = try rig.center.state().delivered.withIdentifierPrefix(prefix).count
        addsAfter = Array(try rig.center.adds().dropFirst(addsBefore)).withIdentifierPrefix(prefix).excludingPresenter(LogoutCase.platform).count
        dismissedRows = 0
        self.killedBeforeDeletion = killedBeforeDeletion
        reachedWithoutNetwork = wipedOffline
        listed = RigFiles.registryLists(catchUp.account.key, in: rig)
        restartEnds = []
    }

    /// The outcome of the soft logout: `posted`'s identifiers delivered, the account's alerting adds after
    /// `addsBefore`, and `posted`'s presented rows recorded dismissed in the kept store.
    init(softLogout catchUp: CatchUpRig, posted: [String: [CenterAdd]], addsBefore: Int, sessionEnded: Bool, ends: [MemberEnd]) throws {
        restartEnds = ends
        let prefix = NotificationIdentifier.accountPrefix(catchUp.account.key)
        let rig = catchUp.rig
        let identifiers = posted.allAdds.identifiers
        let state = try rig.center.state()
        var delivered = 0
        for identifier in identifiers where state.isDelivered(identifier) {
            delivered += 1
        }
        var dismissed = 0
        for (identifier, presented) in try catchUp.store.presentedStates() where presented == .dismissed {
            for posted in identifiers where posted.rawValue == identifier {
                dismissed += 1
            }
        }
        deliveredAfter = delivered
        addsAfter = Array(try rig.center.adds().dropFirst(addsBefore)).withIdentifierPrefix(prefix).alerting.count
        dismissedRows = dismissed
        killedBeforeDeletion = false
        reachedWithoutNetwork = sessionEnded
        listed = RigFiles.registryLists(catchUp.account.key, in: rig)
    }
}

/// A soft logout of an account at the rig's server: every request of the account's owners is answered `401
/// M_UNKNOWN_TOKEN` with `soft_logout` (spec, "Soft logout"), until the test stops answering the patterns. The long
/// poll parked when it begins was routed already, so the owner meets the answer at its next request, once that poll's
/// timeout passed.
enum RigSoftLogout {
    /// The longest timeout an owner gives a long poll (`RequestPlanner`'s 30 s), past which its next request goes out.
    static let longPoll = Duration.seconds(30)

    /// Starts answering; returns the patterns to stop.
    static func begin(_ catchUp: CatchUpRig) -> [RequestPattern] {
        var patterns: [RequestPattern] = []
        for caller in [CallerPattern.only(.account(catchUp.account.key)), .only(.bearer(catchUp.account.user.accessToken))] {
            for method in [FabricAPI.HTTPMethod.get, .post, .put, .delete] {
                patterns.append(RequestPattern(method, pathPrefix: "/_matrix/", caller: caller))
            }
        }
        let body: JSONValue = ["errcode": "M_UNKNOWN_TOKEN", "error": "soft logout", "soft_logout": true]
        for pattern in patterns {
            catchUp.rig.server.answerAlways(pattern, with: .response(.json(status: 401, body)))
        }
        return patterns
    }
}

/// The files of a rig's root that PN-S41 reads.
enum RigFiles {
    /// The root's notification center journal.
    static func center(of rig: HostRig) -> URL {
        rig.root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory)
    }

    /// Whether `account`'s directory is in the root.
    static func accountDirectoryExists(_ account: AccountKey, in rig: HostRig) -> Bool {
        FileManager.default.fileExists(atPath: directory(of: account, in: rig).path(percentEncoded: false))
    }

    /// `account`'s directory.
    static func directory(of account: AccountKey, in rig: HostRig) -> URL {
        rig.root.appending(path: "accounts/\(account.rawValue)", directoryHint: .isDirectory)
    }

    /// The root's registry.
    static func registry(of rig: HostRig) -> URL {
        rig.root.appending(path: "registry.sqlite", directoryHint: .notDirectory)
    }

    /// Whether the root's registry has a row for `account`, read by the system's `sqlite3`.
    static func registryLists(_ account: AccountKey, in rig: HostRig) -> Bool {
        let rows = (try? DatabaseWriteLock.values(of: "SELECT COUNT(*) FROM account WHERE account_key = '\(account.rawValue)'", in: registry(of: rig))) ?? []
        return rows != ["0"]
    }
}

/// A member's `health` events.
enum RigHealth {
    /// The health texts `host` reported for `account`, oldest first.
    static func states(of account: AccountKey, from host: RigHost) -> [String] {
        var found: [String] = []
        for event in host.events(named: "health") where (try? event.data.decode(String.self, at: "account")) == account.rawValue {
            if let health = try? event.data.decode(String.self, at: "health") {
                found.append(health)
            }
        }
        return found
    }
}

extension [CenterAdd] {
    /// The adds whose identifier starts with `prefix`.
    func withIdentifierPrefix(_ prefix: String) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.request.identifier.rawValue.hasPrefix(prefix) {
            found.append(add)
        }
        return found
    }

    /// The adds of any presenter but `presenter`.
    func excludingPresenter(_ presenter: String) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.presenter != presenter {
            found.append(add)
        }
        return found
    }
}

extension [CenterNotification] {
    /// The delivered notifications whose identifier starts with `prefix`.
    func withIdentifierPrefix(_ prefix: String) -> [CenterNotification] {
        var found: [CenterNotification] = []
        for notification in self where notification.request.identifier.rawValue.hasPrefix(prefix) {
            found.append(notification)
        }
        return found
    }
}

/// Where PN-S57's responses are delivered.
enum ResponsePlace: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The UI role.
    case uiRole
    /// The headless role while the UI runs.
    case headlessWithUI
    /// The headless role alone.
    case headlessAlone

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The event an activation produces at the receiver: in-process navigation or a relayed launch.
    var activationEvent: String {
        switch self {
        case .uiRole: "activation"
        case .headlessWithUI, .headlessAlone: "launch"
        }
    }

    /// Launches the members (the agent first where both run, so it stands by) and signs the account in through the
    /// owner; returns once the owner owns it.
    func start(_ rig: HostRig) async throws -> ResponseHosts {
        IdleServer.answer(rig.server)
        switch self {
        case .uiRole:
            let app = try await rig.launch(.app)
            return ResponseHosts(catchUp: try await CatchUpRig.make(in: rig, signingInThrough: app), receiver: app)
        case .headlessWithUI:
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()
            let app = try await rig.launch(.app)
            return ResponseHosts(catchUp: try await CatchUpRig.make(in: rig, signingInThrough: app), receiver: agent)
        case .headlessAlone:
            let agent = try await rig.launch(.agent)
            return ResponseHosts(catchUp: try await CatchUpRig.make(in: rig, signingInThrough: agent), receiver: agent)
        }
    }
}

/// The router's outcome of each PN-S57 response, as the `respond` line answers it (`ResponseOutcome`'s description).
struct ResponseOutcomes: Sendable, CustomStringConvertible {
    /// The click.
    let click: String
    /// The reply.
    let reply: String
    /// Mark as Read.
    let markRead: String
    /// Decline on the ring.
    let decline: String

    /// Whether the reply, Mark as Read and Decline each recorded their command in the inbox without opening the UI.
    var submittedEveryCommand: Bool {
        reply.hasPrefix("submitted(") && markRead.hasPrefix("submitted(") && decline.hasPrefix("submitted(")
    }

    /// The four outcomes, named.
    var description: String {
        "click: \(click), reply: \(reply), markRead: \(markRead), decline: \(decline)"
    }
}

/// The members of a PN-S57 case.
struct ResponseHosts: Sendable {
    /// The account (its owner signed the user in and imports the commands).
    let catchUp: CatchUpRig
    /// The member the platform hands the responses to.
    let receiver: RigHost
}

extension RigHost {
    /// The registry stage of `account` as this member's `status` answers it; absent when the registry lists no such
    /// account.
    func registryStage(of account: AccountKey) async throws -> String? {
        for row in try await command("status").member("accounts").elements() where (try? row.decode(AccountKey.self, at: "account")) == account {
            return try? row.decode(String.self, at: "stage")
        }
        return nil
    }

    /// Whether this member's ownership events ever showed it owning `account`.
    func everOwned(_ account: AccountKey) -> Bool {
        for event in ownership(of: account) where event.state == "owning" {
            return true
        }
        return false
    }
}

extension [CenterNotification] {
    /// The identifiers of the delivered notifications.
    var identifiers: Set<NotificationIdentifier> {
        var found: Set<NotificationIdentifier> = []
        for notification in self {
            found.insert(notification.request.identifier)
        }
        return found
    }
}

/// An account of a rig root signed in through a member, with a direct room bob made, which the account's other
/// device joined: the accounts of PN-S41's sweep, several to a root.
struct RigPairedAccount: Sendable {
    /// The account.
    let account: RigAccount
    /// The account's direct room with bob.
    let room: RoomId
    /// The sender (one per account: each is registered under its own name).
    let bob: InProcessPeer

    /// Registers `localpart`, signs it in through `host` and waits for `host` to own it, and makes its room with a
    /// fresh bob; returns once the rig settled.
    static func make(_ localpart: String, through host: RigHost, in rig: HostRig) async throws -> RigPairedAccount {
        let account = try await rig.signIn(localpart, through: host)
        _ = try await host.waitForOwning(account.key)
        let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob-\(localpart)"))
        let otherDevice = try InProcessPeer(connection: rig.server, account: try rig.model.addDevice(for: account.user))
        let room = try await bob.createRoom(inviting: [account.user.userId], encrypted: false)
        try await otherDevice.join(room)
        try await rig.time.settle()
        return RigPairedAccount(account: account, room: room, bob: bob)
    }
}

/// Readings of the rig's server timelines.
enum RigTimeline {
    /// The events of `events` whose content's `body` is `body`.
    static func bodies(of events: [ModelEvent], equalTo body: String) -> [ModelEvent] {
        var found: [ModelEvent] = []
        for event in events where event.content.field("body")?.textValue == body {
            found.append(event)
        }
        return found
    }

    /// The events of `events` of `type`.
    static func events(of events: [ModelEvent], type: String) -> [ModelEvent] {
        var found: [ModelEvent] = []
        for event in events where event.type == type {
            found.append(event)
        }
        return found
    }
}
