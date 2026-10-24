import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// What the salvage system tests read and do around a member account (EI 1.11, 1.12; PLAN W12.5): its device as the
/// registry names it, its store's bytes, the revocation of its device by another session of its user, and the host
/// probes of the new store (`retiredSalvage`, `megolmSessions`, `deviceBootstrap`, `pins`).
struct SalvageRig {
    /// The scenario.
    let scenario: SystemScenario

    /// The device the registry names for `account`, read by the system's `sqlite3`.
    func device(of account: AccountKey) throws -> DeviceId {
        let values = try DatabaseWriteLock.values(of: "SELECT device_id FROM account WHERE account_key = '\(account.rawValue)'", in: registry)
        guard let text = values.first else {
            throw HarnessFailure.malformed(what: "the registry row of \(account.rawValue)", reason: "missing")
        }
        return try DeviceId(text)
    }

    /// `account`'s registry `stage` code and payload in hex (EI 1.5: 4 is `retired`, payload `03 xx` `deviceRevoked`).
    func stage(of account: AccountKey) throws -> String? {
        try DatabaseWriteLock.values(
            of: "SELECT stage || ' ' || coalesce(hex(stage_detail), '') FROM account WHERE account_key = '\(account.rawValue)'", in: registry
        ).first
    }

    /// Waits until the server lists `device` of `user` with its keys (its owner ran the first key upload).
    func waitForDeviceKeys(of user: TestAccount, device: DeviceId) async throws {
        try await eventually("the device keys of \(device.rawValue) are published", timeout: .seconds(90), interval: .milliseconds(100)) {
            let response = try await scenario.instance.request(
                RawAdminRequest(method: .post, path: "/_matrix/client/v3/keys/query", body: ["device_keys": [JSONKey(user.userID.rawValue): []]]),
                as: user
            ).requiring(status: 200..<300, path: "keys/query")
            return try response.document().root.member("device_keys").member(JSONKey(user.userID.rawValue))[JSONKey(device.rawValue)] != nil
        }
    }

    /// Deletes `device` of `user` from another session of the user (its registration device), answering the password
    /// stage, as a client signed in as the user elsewhere does; the device's tokens die with it.
    func revoke(_ device: DeviceId, of user: TestAccount) async throws {
        let path = "/_matrix/client/v3/devices/\(device.rawValue)"
        let challenge = try await scenario.instance.request(RawAdminRequest(method: .delete, path: path, body: [:]), as: user)
        guard challenge.status == 401, let session = try? challenge.document().root.decode(String.self, at: "session") else {
            throw HarnessFailure.malformed(what: "the device deletion's challenge", reason: challenge.text)
        }
        let auth: JSONValue = [
            "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)], "password": .string(user.password),
            "session": .string(session),
        ]
        _ = try await scenario.instance.request(RawAdminRequest(method: .delete, path: path, body: ["auth": auth]), as: user)
            .requiring(status: 200..<300, path: "devices delete")
    }

    /// The digests of `account`'s store files (the database and its write-ahead log; the shared-memory index is rebuilt
    /// by any reader and is no part of the store's content).
    func storeDigests(of account: AccountKey) throws -> [String: [UInt8]] {
        try RootFiles.digests(
            of: ["store.sqlite", "store.sqlite-wal"],
            in: scenario.root.appending(path: "accounts", directoryHint: .isDirectory).appending(path: account.rawValue, directoryHint: .isDirectory))
    }

    /// The root's registry.
    private var registry: URL {
        scenario.root.appending(path: "registry.sqlite", directoryHint: .notDirectory)
    }
}

/// One row of a host's `retiredSalvage` probe.
struct SalvageReading: Sendable, Equatable {
    /// The retired store's account key.
    let source: String
    /// The cursor.
    let after: Int64
    /// `running`, `done` or `unreadable`.
    let state: String
    /// Sessions stored or improved.
    let merged: Int64
}

/// One row of a host's `megolmSessions` probe.
struct SessionReading: Sendable, Equatable {
    /// The session ID.
    let session: String
    /// The stored provenance payload.
    let provenance: String
    /// Whether a backup holds it.
    let backedUp: Bool
}

/// One row of a host's `pins` probe.
struct PinReading: Sendable, Equatable {
    /// The pinned user.
    let user: String
    /// The pin's state by name.
    let state: String
    /// The pinned master key, Base64.
    let master: String
}

/// One row of a host's `sessions` line.
struct SessionListing: Sendable, Equatable {
    /// The device.
    let device: String
    /// Whether it is this device.
    let current: Bool
    /// Whether it is an old session of this Mac.
    let old: Bool
    /// Whether the server lists it.
    let serverListsIt: Bool
}

extension SystemHost {
    /// The salvage rows of `account`'s store.
    func salvage(of account: AccountKey) async throws -> [SalvageReading] {
        try await probe("retiredSalvage", account: account).member("sources").elements().map { row in
            SalvageReading(
                source: try row.decode(String.self, at: "source"), after: try row.decode(Int64.self, at: "after"),
                state: try row.decode(String.self, at: "state"), merged: try row.decode(Int64.self, at: "merged"))
        }
    }

    /// The inbound Megolm sessions of `account`'s store.
    func sessions(of account: AccountKey) async throws -> [SessionReading] {
        try await probe("megolmSessions", account: account).member("sessions").elements().map { row in
            SessionReading(
                session: try row.decode(String.self, at: "session"), provenance: try row.decode(String.self, at: "provenance"),
                backedUp: try row.decode(Bool.self, at: "backedUp"))
        }
    }

    /// The identity pins of `account`'s store.
    func pins(of account: AccountKey) async throws -> [PinReading] {
        try await probe("pins", account: account).member("pins").elements().map { row in
            PinReading(user: try row.decode(String.self, at: "user"), state: try row.decode(String.self, at: "state"), master: try row.decode(String.self, at: "master"))
        }
    }

    /// The state of checklist `item` in `account`'s store (`pending`, `done`, `declined`), `nil` when absent.
    func bootstrapState(_ item: String, of account: AccountKey) async throws -> String? {
        try await probe("deviceBootstrap", account: account).member("items").elements().first { row in
            (try? row.decode(String.self, at: "item")) == item
        }.map { try $0.decode(String.self, at: "state") }
    }

    /// The sessions list of `account` as the pane shows it (owner).
    func sessionList(of account: AccountKey) async throws -> [SessionListing] {
        try await command("sessions", ["account": .string(account.rawValue)]).member("sessions").elements().map { row in
            SessionListing(
                device: try row.decode(String.self, at: "device"), current: try row.decode(Bool.self, at: "current"),
                old: try row.decode(Bool.self, at: "old"), serverListsIt: try row.decode(Bool.self, at: "serverListsIt"))
        }
    }

    /// Back-paginates `room` of `account` (owner) until every one of `events` is placed or no gap is left; returns the
    /// events' states.
    func paginate(_ room: RoomId, of account: AccountKey, until events: [EventId]) async throws -> [EventState] {
        for _ in 0..<60 {
            let states = try await eventStates(events, account: account)
            if states.allSatisfy({ $0.placements > 0 }) {
                return states
            }
            let answer = try await command(
                "paginate", ["account": .string(account.rawValue), "room": .string(room.rawValue), "pages": 5, "visibleItems": 200], timeout: .seconds(120))
            guard !(try answer.member("demands").elements().isEmpty) else {
                return states
            }
        }
        return try await eventStates(events, account: account)
    }
}
