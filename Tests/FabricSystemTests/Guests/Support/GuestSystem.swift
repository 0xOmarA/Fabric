import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A `ProcessRig` on a tuwunel that registers guests and has an operator (`guests: .allowedWithOperator`), each host
/// behind a listener of its own with the `guest_strict` rule on (EI 1.36, PN 1.3.7; PLAN W12.4): the starting point of
/// the guest system tests. A guest is signed in through an app host's `guestSignIn` line (the production
/// `SignInComposition`), so the account is created exactly as the app creates it, and every request a host makes passes
/// its listener, whose own oracle of the guest module refuses anything a guest may not send. Every reading follows a
/// settle of the rig.
///
/// ```swift
/// try await GuestSystem.with { guests in
///     let app = try await guests.launchApp(on: try guests.rig.anotherMac(named: "guest"))
///     let guest = try await guests.signInGuest(through: app, on: mac)
/// }
/// ```
struct GuestSystem: Sendable {
    /// The rig.
    let rig: ProcessRig
    /// tuwunel's operator, whose token the upgrade emulation sets the password with (EI T8).
    let operatorAccount: TestAccount

    /// Runs `body` against a fresh rig on a guest-registering tenant.
    static func with<Result: Sendable>(test: String = #function, file: String = #fileID, _ body: (GuestSystem) async throws -> Result) async throws -> Result {
        try await ProcessRig.with(configuration: ServerConfiguration(guests: .allowedWithOperator), test: test, file: file) { rig in
            try await body(GuestSystem(rig: rig, operatorAccount: try rig.tenant.operatorAccount()))
        }
    }

    /// The password every upgrade of the tests chooses.
    static let password = "chosen-pw-1"

    /// The longest first backoff of a deferred job's failed chunk (the drain's `maintenance` profile, 1 s × 2¹ at most;
    /// backbone 4.6): a salvage chunk that found the retired store's owner still holding its lock runs again within it
    /// (EI 1.11 build note d).
    static let salvageRetry = RetryPolicy.backoff(profile: .maintenance, attempt: .first, jitter: .none)

    /// An account loop's first restart backoff (`mustSucceed`, 1 s × 2¹; a host on a manual clock waits the full delay).
    static let syncRestart = RetryPolicy.backoff(profile: .mustSucceed, attempt: .first, jitter: .none)

    /// Launches an app host on `mac` with `crashPoints` armed in its environment and its listener's `guest_strict` rule
    /// on.
    func launchApp(on mac: TestMac, crashPoints: [CrashPointRule] = []) async throws -> ProcessRigHost {
        let host = try await rig.launch(.app, on: mac, crashPoints: crashPoints)
        _ = try await host.listener.enableGuestStrict()
        return host
    }

    /// Signs a guest in through `app`'s `guestSignIn` line, with `app`'s listener as its homeserver, and returns once
    /// `app` owns it and committed its first sync (the rig settled); returns the guest with the token the listener
    /// learned from its registration.
    func signInGuest(through app: ProcessRigHost, on mac: TestMac, name: String = "Ada") async throws -> SystemGuest {
        let before = Set(try await app.listener.guestState().guestTokens)
        let result = try await app.command("guestSignIn", ["homeserver": .string(app.listener.url.absoluteString), "name": .string(name)])
        let key = try result.decode(AccountKey.self, at: "account")
        let issued = Set(try await app.listener.guestState().guestTokens).subtracting(before)
        guard issued.count == 1, let token = issued.first else {
            throw HarnessFailure.malformed(what: "the guest's token", reason: "the listener learned \(issued.count) new guest tokens")
        }
        guard let row = try registry(on: mac).first(where: { $0.account == key }) else {
            throw HarnessFailure.malformed(what: "the guest's registry row", reason: "none for \(key.rawValue)")
        }
        let guest = SystemGuest(key: key, user: TestAccount(userID: row.user, deviceID: row.device, accessToken: token, password: Self.password))
        _ = try await app.waitForOwning(key)
        try await rig.settle()
        guard try await app.syncToken(of: key) != nil else {
            throw HarnessFailure.malformed(what: "the guest's first sync", reason: "no position committed once the rig settled")
        }
        return guest
    }

    /// Makes `app`'s listener perform the upgrade the next attempt asks for as `answer` says, the guest's token treated
    /// as `oldToken` says.
    func emulate(_ answer: GuestUpgradeAnswer, oldToken: GuestOldToken, on app: ProcessRigHost) async throws {
        try await app.listener.emulateGuestUpgrade(answer, oldToken: oldToken, operator: operatorAccount, registrationToken: rig.tenant.registrationToken)
    }

    /// Runs one upgrade attempt of `guest` through `app`'s `upgradeGuest` line (the process runtime's `GuestUpgrade`);
    /// returns the outcome's case name.
    func upgrade(_ guest: SystemGuest, through app: ProcessRigHost) async throws -> String {
        let answer = try await app.command(
            "upgradeGuest",
            ["account": .string(guest.key.rawValue), "password": .string(Self.password), "registrationToken": .string(rig.tenant.registrationToken)])
        return try answer.decode(String.self, at: "outcome")
    }

    /// Every registry row of `mac` as the system's `sqlite3` reads it.
    func registry(on mac: TestMac) throws -> [GuestRegistryRow] {
        try DatabaseWriteLock.values(
            of: """
                SELECT account_key || '|' || user_id || '|' || device_id || '|' || stage || '|' || coalesce(hex(stage_detail), '') || '|' \
                || access || '|' || coalesce(replaces, '') FROM account ORDER BY ordinal
                """, in: mac.root.appending(path: "registry.sqlite", directoryHint: .notDirectory)
        ).map(GuestRegistryRow.init(line:))
    }

    /// `accounts/<key>/` of `mac`.
    func directory(of account: AccountKey, on mac: TestMac) -> URL {
        mac.root.appending(path: "accounts", directoryHint: .isDirectory).appending(path: account.rawValue, directoryHint: .isDirectory)
    }

    /// The membership `user`'s member event states in `room`, read by `reader` directly at tuwunel.
    func membership(of user: UserId, in room: RoomId, as reader: TestAccount) async throws -> String {
        let response = try await rig.tenant.request(
            RawAdminRequest(
                method: .get, path: "/_matrix/client/v3/rooms/\(Self.encoded(room.rawValue))/state/m.room.member/\(Self.encoded(user.rawValue))"),
            as: reader)
        return (try? response.document().root.decode(String.self, at: "membership")) ?? "status \(response.status)"
    }

    /// A room `creator` makes at tuwunel that guests may join (`m.room.guest_access` `can_join`), encrypted when asked.
    func guestRoom(by creator: TestAccount, encrypted: Bool) async throws -> RoomId {
        var state: [JSONValue] = [["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]]]
        if encrypted {
            state.append(["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]])
        }
        let body: JSONValue = ["preset": "public_chat", "initial_state": .array(state)]
        let text = try await rig.tenant.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: creator)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Joins `guest` to `room` through `host`'s production membership command; once the rig settled, `reader` must see it
    /// joined at tuwunel.
    func join(_ guest: SystemGuest, to room: RoomId, through host: ProcessRigHost, seenBy reader: TestAccount) async throws {
        try await host.command(
            "submit", ["account": .string(guest.key.rawValue), "membership": ["room": .string(room.rawValue), "action": "join"]])
        try await rig.settle()
        let membership = try await membership(of: guest.user.userID, in: room, as: reader)
        guard membership == "join" else {
            throw HarnessFailure.malformed(what: "the guest's join of \(room.rawValue)", reason: "membership \(membership) once the rig settled")
        }
    }

    /// `owner`'s master key as tuwunel's `/keys/query` returns it to `asking`, with the IDs of the keys of `signer`'s
    /// user that signed it.
    func masterSignatures(of owner: UserId, signedBy signer: UserId, asking: TestAccount) async throws -> MasterSignatures {
        let ownerKey = JSONKey(owner.rawValue)
        let response = try await rig.tenant.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [ownerKey: [], JSONKey(signer.rawValue): []]]), as: asking
        ).requiring(status: 200..<300, path: "keys/query")
        let root = try response.document().root
        let master = try root["master_keys"]?[ownerKey]?["keys"]?.members().first.map { try $0.value.string() }
        let signers = try root["master_keys"]?[ownerKey]?["signatures"]?[JSONKey(signer.rawValue)]?.members().map(\.key.rawValue) ?? []
        let userSigning = try root["user_signing_keys"]?[JSONKey(signer.rawValue)]?["keys"]?.members().first.map { try $0.value.string() }
        return MasterSignatures(master: master, signers: Set(signers), signerUserSigningKey: userSigning)
    }

    /// A path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}

/// A guest of a rig: its account key and the server's user, device and guest token.
struct SystemGuest: Sendable {
    /// The account key in its Mac's root.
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

    /// A row from a `|`-separated line of `GuestSystem.registry(on:)`.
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

    /// `<key> <stage> access <n>`.
    var description: String {
        "\(account.rawValue) \(stage) access \(access) replaces \(replaces?.rawValue ?? "-")"
    }
}

/// A stored stage: its code and its `stage_detail` in hex (EI 1.5).
struct RegistryStage: Sendable, Hashable, CustomStringConvertible {
    /// `account.stage`.
    let code: Int64
    /// `hex(account.stage_detail)`, empty for `NULL`.
    let detail: String

    /// `active`.
    static let active = RegistryStage(code: 2, detail: "")
    /// `retired(.replacedAtUpgrade)`.
    static let replacedAtUpgrade = RegistryStage(code: 4, detail: "07")

    /// `<code> <detail>`.
    var description: String {
        "\(code) \(detail)"
    }
}

/// A master key's signatures as the server returns them.
struct MasterSignatures: Sendable, Equatable {
    /// The master key, unpadded Base64.
    let master: String?
    /// The key IDs (`ed25519:<key>`) of the signer's keys that signed it.
    let signers: Set<String>
    /// The signer's published user-signing key, unpadded Base64.
    let signerUserSigningKey: String?

    /// Whether the signer's current user-signing key signed it.
    var signedByCurrentUserSigningKey: Bool {
        signerUserSigningKey.map { signers.contains("ed25519:\($0)") } ?? false
    }
}
