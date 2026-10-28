import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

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
