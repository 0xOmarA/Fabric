import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A host a system test drives by control lines and reads by events (PN 4.4), whatever runs it: a `FabricHost` process
/// over its pipes (`SystemHost`, in `ProcessRig`) or a member composed in the test process (`RigHost`, in `HostRig`).
///
/// Test bodies are written against this protocol, so a body moves between the rigs by changing only where its hosts
/// come from. Every wait is event-driven: `next(event:where:)` resumes on the arrival of the event it waits for, the
/// waits of the extension are built on it, and none has a deadline (docs/TESTING.md 2 "Waiting"). A host that ends
/// before the event arrives fails the wait with its end.
///
/// ```swift
/// let generation = try await agent.waitForOwning(account.key)
/// let app = try await rig.launch(.app)
/// let next = try await app.waitForOwning(account.key, after: generation)
/// ```
protocol HostEndpoint: Sendable {
    /// The host's name in failures and pending waits: `app-1`, or the process's name.
    var name: String { get }

    /// Sends the control line `command` with `arguments` and returns the `result` of its answer; a refused line throws
    /// `HarnessFailure.counterpart`, and a host that ended throws its end.
    func command(_ command: String, _ arguments: JSONValue) async throws -> JSONView

    /// Every event named `name` the host wrote so far, oldest first.
    func events(named name: String) -> [PeerEvent]

    /// The first event named `name` whose data satisfies `predicate`, one that arrived before the call included, waiting
    /// for it while the host runs. `predicate` sees each event of that name once, in arrival order, so it may count.
    func next(event name: String, where predicate: (JSONView) -> Bool) async throws -> PeerEvent
}

extension HostEndpoint {
    /// Sends the control line `command` without arguments and returns its result.
    @discardableResult
    func command(_ command: String) async throws -> JSONView {
        try await self.command(command, [:])
    }

    /// Every ownership event of `account` so far, oldest first.
    func ownership(of account: AccountKey) -> [OwnershipEvent] {
        events(named: "ownership").compactMap { OwnershipEvent($0) }.filter { $0.account == account }
    }

    /// The generation of the host's first `owning` event of `account` above `previous` (any generation when `nil`),
    /// waiting for it.
    @discardableResult
    func waitForOwning(_ account: AccountKey, after previous: Int64? = nil) async throws -> Int64 {
        let event = try await next(event: "ownership") { data in
            guard let owning = OwnershipEvent(data: data), owning.account == account, owning.state == "owning", let generation = owning.generation
            else {
                return false
            }
            return previous.map { generation > $0 } ?? true
        }
        guard let generation = OwnershipEvent(data: event.data)?.generation else {
            throw HarnessFailure.malformed(what: "\(name)'s ownership event", reason: "an owning state without a generation")
        }
        return generation
    }

    /// The first ownership event of `account` in `state` after the account's first `skipping` events, waiting for it.
    @discardableResult
    func waitForState(_ state: String, of account: AccountKey, skipping: Int = 0) async throws -> OwnershipEvent {
        var seen = 0
        let event = try await next(event: "ownership") { data in
            guard let transition = OwnershipEvent(data: data), transition.account == account else {
                return false
            }
            seen += 1
            return seen > skipping && transition.state == state
        }
        return try Self.ownershipEvent(event, of: name)
    }

    /// The first ownership event of `account` in `observing` whose blocking reason names `block` (an `OwnershipBlock`
    /// case, such as `custody`), waiting for it. Until the block's cause changes the host does not try to acquire
    /// again, so the account stays unowned by this host from that event on.
    @discardableResult
    func waitForBlocked(_ account: AccountKey, by block: String) async throws -> OwnershipEvent {
        let event = try await next(event: "ownership") { data in
            guard let transition = OwnershipEvent(data: data), transition.account == account, transition.state == "observing",
                let reason = transition.reason
            else {
                return false
            }
            return reason.contains("blocked(") && reason.contains(block)
        }
        return try Self.ownershipEvent(event, of: name)
    }

    /// The first ownership event of `account` in `observing` after the host's `owning` event of `generation`: the
    /// lease of that generation ended and its `owner.lock` is released. Waits for both.
    @discardableResult
    func waitForLeaseEnd(_ account: AccountKey, generation: Int64) async throws -> OwnershipEvent {
        var owned = false
        let event = try await next(event: "ownership") { data in
            guard let transition = OwnershipEvent(data: data), transition.account == account else {
                return false
            }
            if transition.state == "owning", transition.generation == generation {
                owned = true
                return false
            }
            return owned && transition.state == "observing"
        }
        return try Self.ownershipEvent(event, of: name)
    }

    /// The answer of a store probe of `account`.
    func probe(_ probe: String, account: AccountKey, room: RoomId? = nil) async throws -> JSONView {
        var arguments: [JSONObject.Member] = [
            JSONObject.Member(key: "account", value: .string(account.rawValue)), JSONObject.Member(key: "probe", value: .string(probe)),
        ]
        if let room {
            arguments.append(JSONObject.Member(key: "room", value: .string(room.rawValue)))
        }
        return try await command("probe", .object(JSONObject(members: arguments)))
    }

    /// The main sequence of `room` in `account`'s store.
    func timeline(of room: RoomId, account: AccountKey) async throws -> [TimelineEntry] {
        try await probe("timeline", account: account, room: room).member("events").elements().map { element in
            TimelineEntry(
                event: try element.decode(String.self, at: "event"), type: try element.decode(String.self, at: "type"),
                body: try? element.decode(String.self, at: "body"))
        }
    }

    /// The placements, decrypted bodies and undecryptable reasons of `events` in `account`'s store, read without the rest
    /// of their rooms.
    func eventStates(_ events: [EventId], account: AccountKey) async throws -> [EventState] {
        try await command("probe", ["account": .string(account.rawValue), "probe": "events", "events": .array(events.map { .string($0.rawValue) })])
            .member("events").elements().map { element in
                EventState(
                    event: try element.decode(String.self, at: "event"), placements: try element.decode(Int64.self, at: "placements"),
                    body: try? element.decode(String.self, at: "body"), undecryptable: try? element.decode(String.self, at: "undecryptable"))
            }
    }

    /// The stored `next_batch` of `account`, `nil` before the first committed batch.
    func syncToken(of account: AccountKey) async throws -> String? {
        try? await probe("position", account: account).decode(String.self, at: "token")
    }

    /// Writes a text message to `room` into `account`'s inbox; returns its transaction ID.
    @discardableResult
    func submitText(_ body: String, to room: RoomId, account: AccountKey, transaction: String? = nil) async throws -> String {
        try await submitSend(body, to: room, account: account, transaction: transaction).transaction
    }

    /// Writes a text message to `room` into `account`'s inbox, under `commandKind` when given (the payload stays a
    /// `sync.sendRoomEvent` command's); returns the command and its transaction ID.
    func submitSend(_ body: String, to room: RoomId, account: AccountKey, transaction: String? = nil, commandKind: String? = nil)
        async throws -> SubmittedSend
    {
        var send: [JSONObject.Member] = [
            JSONObject.Member(key: "room", value: .string(room.rawValue)), JSONObject.Member(key: "body", value: .string(body)),
        ]
        if let transaction {
            send.append(JSONObject.Member(key: "transaction", value: .string(transaction)))
        }
        if let commandKind {
            send.append(JSONObject.Member(key: "commandKind", value: .string(commandKind)))
        }
        let result = try await command("submit", ["account": .string(account.rawValue), "send": .object(JSONObject(members: send))])
        return SubmittedSend(command: try result.decode(String.self, at: "command"), transaction: try result.decode(String.self, at: "transaction"))
    }

    /// The ownership event `event` carries; a malformed one fails as the host's.
    private static func ownershipEvent(_ event: PeerEvent, of name: String) throws -> OwnershipEvent {
        guard let transition = OwnershipEvent(event) else {
            throw HarnessFailure.malformed(what: "\(name)'s ownership event", reason: "it lacks its account, state or time")
        }
        return transition
    }
}
