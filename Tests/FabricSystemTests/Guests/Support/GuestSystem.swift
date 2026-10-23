import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Synchronization

/// tuwunel with guest registration and an operator (`guests: .allowedWithOperator`) behind the fault proxy with its
/// `guest_strict` rule on, and the scenario's root shared by `FabricHost` processes (EI 1.36, PN 1.3.7; PLAN W12.4): the
/// starting point of the guest system tests. A guest is signed in through an app host's `guestSignIn` line (the
/// production `SignInComposition`), so the account is created exactly as the app creates it, and every request a host
/// makes passes the proxy, whose own oracle of the guest module refuses anything a guest may not send.
///
/// ```swift
/// try await GuestSystem.with(.plain) { guests in
///     let app = try await guests.scenario.launch(.app)
///     let guest = try await guests.signInGuest(through: app)
/// }
/// ```
struct GuestSystem: Sendable {
    /// The scenario.
    let scenario: SystemScenario
    /// tuwunel's operator, whose token the upgrade emulation sets the password with (EI T8).
    let operatorAccount: TestAccount

    /// Runs `body` against a fresh guest scenario whose Fabric requests the proxy answers under `profile`.
    static func with<Result: Sendable>(
        _ profile: SalvageProfile, tokenlessReads: TokenlessReads = .serverDefaults, _ body: @Sendable (GuestSystem) async throws -> Result
    ) async throws -> Result {
        try await SystemScenario.with(variant: InstanceVariant(suite: "system", guests: .allowedWithOperator, tokenlessReads: tokenlessReads)) { scenario in
            try await scenario.proxy.enableGuestStrict()
            try await scenario.proxy.setProfiles(profile.profiles, for: .userAgentPrefix("Fabric"))
            let guests = GuestSystem(scenario: scenario, operatorAccount: try await scenario.instance.admin())
            return try await body(guests)
        }
    }

    /// The password every upgrade of the tests chooses.
    static let password = "chosen-pw-1"

    /// The scenario's own data root.
    var home: TestMac {
        TestMac(root: scenario.root, center: scenario.center)
    }

    /// Signs a guest in through `app`'s `guestSignIn` line and waits until `owner` (the app unless given) owns it and
    /// committed its first sync; returns the guest with the token the proxy learned from its registration.
    func signInGuest(through app: SystemHost, on mac: TestMac? = nil, name: String = "Ada", owner: SystemHost? = nil) async throws -> SystemGuest {
        let before = Set(try await scenario.proxy.guestState().guestTokens)
        let result = try await app.command(
            "guestSignIn", ["homeserver": .string(scenario.homeserver.absoluteString), "name": .string(name)], timeout: .seconds(120))
        let key = try result.decode(AccountKey.self, at: "account")
        let issued = Set(try await scenario.proxy.guestState().guestTokens).subtracting(before)
        guard issued.count == 1, let token = issued.first else {
            throw HarnessFailure.malformed(what: "the guest's token", reason: "the proxy learned \(issued.count) new guest tokens")
        }
        guard let row = try registry(on: mac).first(where: { $0.account == key }) else {
            throw HarnessFailure.malformed(what: "the guest's registry row", reason: "none for \(key.rawValue)")
        }
        let guest = SystemGuest(key: key, user: TestAccount(userID: row.user, deviceID: row.device, accessToken: token, password: Self.password))
        let owning = owner ?? app
        try await owning.waitForOwning(key, timeout: .seconds(90))
        try await eventually("the guest's owner commits its first sync", timeout: .seconds(90), interval: .milliseconds(100)) {
            try await owning.syncToken(of: key) != nil
        }
        return guest
    }

    /// Makes the proxy perform the upgrade the next attempt asks for as `answer` says, the guest's token treated as
    /// `oldToken` says.
    func emulate(_ answer: GuestUpgradeAnswer, oldToken: GuestOldToken) async throws {
        try await scenario.proxy.emulateGuestUpgrade(
            answer, oldToken: oldToken, operator: operatorAccount, registrationToken: scenario.instance.registrationToken)
    }

    /// Runs one upgrade attempt of `guest` through `app`'s `upgradeGuest` line (the process runtime's `GuestUpgrade`);
    /// returns the outcome's case name.
    func upgrade(_ guest: SystemGuest, through app: SystemHost) async throws -> String {
        let answer = try await app.command(
            "upgradeGuest",
            [
                "account": .string(guest.key.rawValue), "password": .string(Self.password),
                "registrationToken": .string(scenario.instance.registrationToken),
            ], timeout: .seconds(180))
        return try answer.decode(String.self, at: "outcome")
    }

    /// "Finish creating your account" of an interrupted guest through `app`'s `finishGuestUpgrade` line; returns the
    /// outcome's description.
    func finish(_ guest: SystemGuest, through app: SystemHost) async throws -> String {
        let answer = try await app.command(
            "finishGuestUpgrade", ["account": .string(guest.key.rawValue), "password": .string(Self.password)], timeout: .seconds(180))
        return try answer.decode(String.self, at: "outcome")
    }

    /// Every registry row of `mac` (the scenario's own root unless given) as the system's `sqlite3` reads it.
    func registry(on mac: TestMac? = nil) throws -> [GuestRegistryRow] {
        try DatabaseWriteLock.values(
            of: """
                SELECT account_key || '|' || user_id || '|' || device_id || '|' || stage || '|' || coalesce(hex(stage_detail), '') || '|' \
                || access || '|' || coalesce(replaces, '') FROM account ORDER BY ordinal
                """, in: (mac ?? home).root.appending(path: "registry.sqlite", directoryHint: .notDirectory)
        ).map(GuestRegistryRow.init(line:))
    }

    /// The row of `account` in `mac`'s registry, `nil` when the registry has none.
    func row(of account: AccountKey, on mac: TestMac? = nil) throws -> GuestRegistryRow? {
        try registry(on: mac).first { $0.account == account }
    }

    /// Waits until `account`'s row is in `stage`; returns the row.
    @discardableResult
    func waitForStage(_ stage: RegistryStage, of account: AccountKey, on mac: TestMac? = nil, timeout: Duration = .seconds(90)) async throws
        -> GuestRegistryRow
    {
        try await eventuallyFinds("\(account.rawValue) reaches \(stage)", timeout: timeout, interval: .milliseconds(100)) {
            try row(of: account, on: mac).flatMap { $0.stage == stage ? $0 : nil }
        }
    }

    /// The `/register` requests that carry no `kind=guest` (upgrade attempts) since `mark`.
    func upgradeRequests(since mark: Int) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log(since: mark).filter { $0.method == "POST" && $0.path.hasSuffix("/register") && $0.query["kind"] != "guest" }
    }

    /// `accounts/<key>/` of `mac`.
    func directory(of account: AccountKey, on mac: TestMac? = nil) -> URL {
        (mac ?? home).root.appending(path: "accounts", directoryHint: .isDirectory).appending(path: account.rawValue, directoryHint: .isDirectory)
    }

    /// Whether `mac`'s host keychain holds an item for `account`.
    func hasItem(_ account: AccountKey, on mac: TestMac? = nil) throws -> Bool {
        let file = (mac ?? home).root.appending(path: "host-keychain.json", directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return false
        }
        let items = try JSONDocument.parse(try Data(contentsOf: file)).root.member("items").elements()
        return try items.contains { try $0.decode(String.self, at: "account") == account.rawValue }
    }

    /// The membership `user`'s member event states in `room`, read by `reader` directly at tuwunel.
    func membership(of user: UserId, in room: RoomId, as reader: TestAccount) async throws -> String {
        let response = try await scenario.instance.request(
            RawAdminRequest(
                method: .get, path: "/_matrix/client/v3/rooms/\(Self.encoded(room.rawValue))/state/m.room.member/\(Self.encoded(user.rawValue))"),
            as: reader)
        return (try? response.document().root.decode(String.self, at: "membership")) ?? "status \(response.status)"
    }

    /// A room `creator` makes at tuwunel that guests may join (`m.room.guest_access` `can_join`), encrypted when asked,
    /// with `invite` invited.
    func guestRoom(by creator: TestAccount, encrypted: Bool = false, invite: [UserId] = [], direct: Bool = false) async throws -> RoomId {
        var state: [JSONValue] = [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]]
        if encrypted {
            state.append(["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]])
        }
        let body: JSONValue = [
            "preset": direct ? "trusted_private_chat" : "public_chat", "initial_state": .array(state),
            "invite": .array(invite.map { .string($0.rawValue) }), "is_direct": .bool(direct),
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: creator)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// A plain text message `sender` sends to `room` at tuwunel; returns its event ID.
    func send(_ body: String, to room: RoomId, as sender: TestAccount) async throws -> EventId {
        let text = try await scenario.instance.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/rooms/\(Self.encoded(room.rawValue))/send/m.room.message/\(UUID().uuidString)",
                body: ["msgtype": "m.text", "body": .string(body)]), as: sender
        ).requiring(status: 200..<300, path: "send").document().root.decode(String.self, at: "event_id")
        return try EventId(text)
    }

    /// The `m.direct` document of `user` at tuwunel, room IDs by user; empty when none is stored.
    func directChats(of user: TestAccount) async throws -> [String: [String]] {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/user/\(Self.encoded(user.userID.rawValue))/account_data/m.direct"), as: user)
        guard response.status == 200 else {
            return [:]
        }
        var chats: [String: [String]] = [:]
        for member in try response.document().root.members() {
            chats[member.key.rawValue] = try member.value.elements().map { try $0.string() }
        }
        return chats
    }

    /// Arms `rule` in `app` and runs an upgrade attempt of `guest` there until the app dies at it.
    func killUpgrade(_ guest: SystemGuest, through app: SystemHost, at rule: String) async throws {
        try await app.arm(rule)
        let attempt = Task { try await upgrade(guest, through: app) }
        guard try await app.waitForCrashPoint(timeout: .seconds(120)) else {
            attempt.cancel()
            throw HarnessFailure.timedOut(what: "the upgrade to reach \(rule)")
        }
        _ = await attempt.result
    }

    /// Joins `guest` to each of `rooms` through `host`'s production membership command and waits until `reader` sees it
    /// joined at tuwunel.
    func join(_ guest: SystemGuest, to rooms: [RoomId], through host: SystemHost, seenBy reader: TestAccount) async throws {
        for room in rooms {
            try await host.submitMembership("join", room: room, account: guest.key)
        }
        for room in rooms {
            try await eventually("the guest joins \(room.rawValue)", timeout: .seconds(90), interval: .milliseconds(200)) {
                try await membership(of: guest.user.userID, in: room, as: reader) == "join"
            }
        }
    }

    /// Waits until `host`'s store of `guest` holds each of `rooms` with an own membership.
    func waitUntilHeld(_ rooms: [RoomId], of guest: SystemGuest, through host: SystemHost) async throws {
        for room in rooms {
            try await eventually("the guest's store holds \(room.rawValue)", timeout: .seconds(90), interval: .milliseconds(200)) {
                !(try await host.probe("room", account: guest.key, room: room).member("own").isNull)
            }
        }
    }

    /// The `pending_guest_leave` rows of `account` in `mac`'s registry.
    func pendingLeaves(of account: AccountKey, on mac: TestMac? = nil) throws -> Int {
        let values = try DatabaseWriteLock.values(
            of: "SELECT count(*) FROM pending_guest_leave WHERE account_key = '\(account.rawValue)'",
            in: (mac ?? home).root.appending(path: "registry.sqlite", directoryHint: .notDirectory))
        return values.first.flatMap { Int($0) } ?? 0
    }

    /// The requests `guest`'s token sent since `mark` whose path ends with `suffix`.
    func requests(of guest: SystemGuest, endingWith suffix: String, since mark: Int) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log(since: mark).filter { $0.accessToken == guest.user.accessToken && $0.path.hasSuffix(suffix) }
    }

    /// The requests `guest_strict` refused (403 by the proxy's guest rule), as `METHOD path`.
    func strictRefusals() async throws -> [String] {
        try await scenario.proxy.log().filter { $0.faults.contains("guest_rule") && $0.status == 403 }.map { "\($0.method) \($0.path)" }
    }

    /// The `/logout` requests since `mark`, of any token.
    func logouts(since mark: Int) async throws -> [ProxyLogEntry] {
        try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/logout") || $0.path.hasSuffix("/logout/all") }
    }

    /// A path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

/// A guest of a scenario: its account key and the server's user, device and guest token.
struct SystemGuest: Sendable {
    /// The account key in the root.
    let key: AccountKey
    /// The user, device and guest token at tuwunel; the password is the one an upgrade chooses.
    let user: TestAccount
}

/// One registry row: key, user, device, stage, access and the guest it replaces.
struct GuestRegistryRow: Sendable, Equatable, CustomStringConvertible {
    /// The account.
    let account: AccountKey
    /// The user.
    let user: UserId
    /// The device.
    let device: DeviceId
    /// The stage.
    let stage: RegistryStage
    /// `account.access`: 1 member, 2 guest.
    let access: Int64
    /// The guest this row replaces, `nil` for none.
    let replaces: AccountKey?

    /// A row from a `|`-separated line of `GuestSystem.registry()`.
    init(line: String) throws {
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 7, let code = Int64(parts[3]), let access = Int64(parts[5]) else {
            throw HarnessFailure.malformed(what: "a registry row", reason: line)
        }
        account = try AccountKey(parts[0])
        user = try UserId(parts[1])
        device = try DeviceId(parts[2])
        stage = RegistryStage(code: code, detail: parts[4])
        self.access = access
        replaces = parts[6].isEmpty ? nil : try AccountKey(parts[6])
    }

    /// Whether the row can be owned (`active` or `softLoggedOut`).
    var isOwnable: Bool {
        stage.code == 2 || stage.code == 3
    }

    /// `<key> <stage> access <n>`.
    var description: String {
        "\(account.rawValue) \(stage) access \(access) replaces \(replaces?.rawValue ?? "-")"
    }

    /// The `access` code of a member.
    static let member: Int64 = 1
    /// The `access` code of a guest.
    static let guest: Int64 = 2
}

/// A stored stage: its code and its `stage_detail` in hex (EI 1.5).
struct RegistryStage: Sendable, Hashable, CustomStringConvertible {
    /// `account.stage`.
    let code: Int64
    /// `hex(account.stage_detail)`, empty for `NULL`.
    let detail: String

    /// `creating`, either step.
    static func isCreating(_ stage: RegistryStage) -> Bool {
        stage.code == 1
    }

    /// `active`.
    static let active = RegistryStage(code: 2, detail: "")
    /// `softLoggedOut(.upgradeInterrupted)`.
    static let upgradeInterrupted = RegistryStage(code: 3, detail: "03")
    /// `retired(.replacedAtUpgrade)`.
    static let replacedAtUpgrade = RegistryStage(code: 4, detail: "07")
    /// `retired(.storeMissing)`.
    static let storeMissing = RegistryStage(code: 4, detail: "05")
    /// `retired(.deviceRevoked(.hardLogout))`.
    static let revokedHardLogout = RegistryStage(code: 4, detail: "0301")

    /// `<code> <detail>`.
    var description: String {
        "\(code) \(detail)"
    }
}

/// Reads the registry every 100 milliseconds while a scenario runs and keeps every reading that breaks EI 1.8's
/// invariant: two ownable rows of one user, or a row that became `active` while another row of its user that it
/// replaces is still ownable. A sampled check: it catches a state that lasts across one read, which a transition that
/// is not one compare-and-set leaves for a whole commit.
final class RegistryWatch: Sendable {
    /// What the readings found, shared with the reading task.
    private let state = WatchState()
    /// The reading task.
    private let task: Task<Void, Never>

    /// Starts reading the registry of `guests`' `mac`.
    init(_ guests: GuestSystem, on mac: TestMac? = nil) {
        let state = state
        task = Task {
            while !Task.isCancelled {
                if let rows = try? guests.registry(on: mac) {
                    for row in rows where RegistryStage.isCreating(row.stage) {
                        _ = state.creating.withLock { $0.insert(row.account) }
                    }
                    for row in rows where row.stage.code == 5 {
                        _ = state.loggingOut.withLock { $0.insert(row.account) }
                    }
                    let ownable = Dictionary(grouping: rows.filter(\.isOwnable), by: \.user)
                    for (user, rows) in ownable where rows.count > 1 {
                        state.violations.withLock { $0.append("two ownable rows of \(user.rawValue): \(rows)") }
                    }
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Stops reading; returns the violations seen.
    func stop() async -> [String] {
        task.cancel()
        await task.value
        return state.violations.withLock { $0 }
    }

    /// Every account seen `creating`.
    var creatingAccounts: Set<AccountKey> {
        state.creating.withLock { $0 }
    }

    /// Every account seen `loggingOut`.
    var loggingOutAccounts: Set<AccountKey> {
        state.loggingOut.withLock { $0 }
    }
}

/// The readings of a `RegistryWatch`, shared with its task.
private final class WatchState: Sendable {
    /// The readings that broke the invariant, as text.
    let violations = Mutex<[String]>([])
    /// Every `creating` row ever seen.
    let creating = Mutex<Set<AccountKey>>([])
    /// Every `loggingOut` row ever seen.
    let loggingOut = Mutex<Set<AccountKey>>([])
}

extension SystemHost {
    /// The `guest` probe of `account`'s store: its upgrade journal, access, gate basis and what it carried.
    func guestState(of account: AccountKey) async throws -> GuestStoreReading {
        let answer = try await probe("guest", account: account)
        return GuestStoreReading(
            journal: try answer.decode(String.self, at: "journal"), access: try answer.decode(Int64.self, at: "access"),
            gateBasis: try answer.decode(Int64.self, at: "gateBasis"), carriedFrom: try answer.decode([String].self, at: "carriedFrom"),
            directHeld: try answer.decode(Int64.self, at: "directHeld"), heldMarkers: try answer.decode(Int64.self, at: "heldMarkers"))
    }

    /// Writes the production membership command of `action` (`join`, `leave`, `invite`, `kick`, `ban`, `unban`) for
    /// `room` into `account`'s inbox; a join goes through the servers of `via` when given.
    func submitMembership(_ action: String, room: RoomId, user: UserId? = nil, via: [String] = [], account: AccountKey) async throws {
        var membership: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: .string(room.rawValue)), JSONObject.Member(key: "action", value: .string(action)),
        ]
        if let user {
            membership.append(JSONObject.Member(key: "user", value: .string(user.rawValue)))
        }
        if !via.isEmpty {
            membership.append(JSONObject.Member(key: "via", value: .array(via.map { .string($0) })))
        }
        try await command("submit", ["account": .string(account.rawValue), "membership": .object(JSONObject(members: membership))])
    }

    /// Shows `room` with `event` visible to an attentive user (the receipt gate's evidence, PN 1.11.3) until the guest's
    /// store holds the read position locally, then shows nothing.
    func read(_ event: EventId, in room: RoomId, guest: SystemGuest) async throws {
        try await showRoom(room, rows: [event], account: SystemAccount(user: guest.user, key: guest.key))
        try await eventually("the guest holds its read position", timeout: .seconds(60), interval: .milliseconds(100)) {
            try await guestState(of: guest.key).heldMarkers > 0
        }
        try await command("attention", ["none": true])
    }

    /// The confirmation `removeAccount` shows for `account` (the case name of `GuestRemovalConfirmation`) without
    /// removing anything.
    func removalConfirmation(of account: AccountKey) async throws -> String {
        try await command("removeAccount", ["account": .string(account.rawValue), "confirm": false]).decode(String.self, at: "confirmation")
    }

    /// Removes `account` through `GuestRemoval` as the Accounts pane does; returns the outcome's description.
    func removeAccount(_ account: AccountKey, leaveConversations: Bool) async throws -> String {
        try await command(
            "removeAccount", ["account": .string(account.rawValue), "leaveConversations": .bool(leaveConversations), "confirm": true],
            timeout: .seconds(120)
        ).decode(String.self, at: "outcome")
    }

    /// Types `text` into the production composer of `room` (a reply to `replyTo`, in the thread of `thread`, or an edit
    /// of the own message `edit`) and sends it; returns the composer's outcome.
    @discardableResult
    func compose(
        _ text: String, in room: RoomId, account: AccountKey, replyTo: EventId? = nil, thread: EventId? = nil, edit: EventId? = nil
    ) async throws -> String {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "account", value: .string(account.rawValue)), JSONObject.Member(key: "room", value: .string(room.rawValue)),
            JSONObject.Member(key: "text", value: .string(text)),
        ]
        if let replyTo {
            arguments.append(JSONObject.Member(key: "replyTo", value: .string(replyTo.rawValue)))
        }
        if let thread {
            arguments.append(JSONObject.Member(key: "thread", value: .string(thread.rawValue)))
        }
        if let edit {
            arguments.append(JSONObject.Member(key: "edit", value: .string(edit.rawValue)))
        }
        return try await command("compose", .object(JSONObject(members: arguments))).decode(String.self, at: "outcome")
    }

    /// Arms `rule` (`name` kills, `name=fail` fails) in this host.
    func arm(_ rule: String) async throws {
        try await command("crashAt", ["rule": .string(rule)])
    }
}

/// What a store's `guest` probe shows.
struct GuestStoreReading: Sendable, Equatable {
    /// The `guest_upgrade` step: `none`, `requested`, `credentialsCommitted` or `answeredOnAnotherDevice`.
    let journal: String
    /// `credentials.access`: 1 member, 2 guest.
    let access: Int64
    /// `identity_binding.gate_basis`.
    let gateBasis: Int64
    /// The retired guest stores `sync.carryHeld` recorded.
    let carriedFrom: [String]
    /// The `direct_held` rows.
    let directHeld: Int64
    /// The receipt-outbox rows not yet sent.
    let heldMarkers: Int64
}

/// What a failed guest step shows: the guest's registry row and the proxy's log of its token, for the failure's text.
enum GuestDiagnosis {
    /// A failure naming `what`, `cause`, the guest's row and the last requests of its token (method, path, status, faults).
    static func failure(_ what: String, guest: SystemGuest, in guests: GuestSystem, on mac: TestMac? = nil, cause: any Error) async throws -> HarnessFailure {
        let row = try guests.row(of: guest.key, on: mac)
        let log = try await guests.scenario.proxy.log().filter { $0.accessToken == guest.user.accessToken || $0.path.hasSuffix("/register") }.suffix(40)
        let lines = log.map { "\($0.method) \($0.path) \($0.status.map(String.init) ?? "-") \($0.faults)" }
        return HarnessFailure.malformed(what: what, reason: "\(cause); row \(row.map(\.description) ?? "none"); requests \(lines)")
    }
}
