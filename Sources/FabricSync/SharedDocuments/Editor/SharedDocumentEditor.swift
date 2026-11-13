package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricWork

/// The remote sub-steps of DC 13.2, `fetchLatest` and `put`, which `sync.sharedDocumentEdit` runs as its
/// steps and EI's identity-operation kind runs inside its own steps with its own `resumption` (EI 1.28).
///
/// Each call is exactly one request. `fetchLatest` always asks the server (never the synced copy, C22) and
/// never joins another caller's read, because a copy fetched before someone's write is exactly the stale base
/// the algorithm exists to avoid; a 404 is a confirmed absence. `put` sends the frozen request once; whoever
/// calls it must not resend it after a failure without fetching and merging again (attack R1-IC-07).
///
/// ```swift
/// let editor = SharedDocumentEditor(account: me, accountKey: key, sender: coordinator)
/// let latest = try await editor.fetchLatest(edit.key, trace: trace)
/// if case .write(let request) = SharedDocumentMerge.merge(edit, onto: latest, policy: .waitForUser) {
///     try await editor.put(request, to: edit.key, trace: trace)
/// }
/// ```
package struct SharedDocumentEditor: Sendable {
    /// The account whose documents these are.
    private let account: UserId
    /// The account the requests are sent for.
    private let accountKey: AccountKey
    /// The request coordinator.
    private let sender: any RequestSender

    /// An editor of `account`'s documents sending through `sender`.
    package init(account: UserId, accountKey: AccountKey, sender: any RequestSender) {
        self.account = account
        self.accountKey = accountKey
        self.sender = sender
    }

    /// `GET` the document; 404 is `.absent`.
    package func fetchLatest(_ key: SharedDocumentKey, trace: TraceID) async throws(RemoteFailure) -> LatestDocument {
        do {
            return try await latest(of: key, trace: trace)
        } catch {
            switch error {
            case .notFound: return .absent
            case .failed(let failure): throw failure
            }
        }
    }

    /// The device IDs the server lists for the account (`GET /devices`), so a document keyed by device can drop the
    /// entries of devices that no longer exist; `nil` when the list could not be read, which drops nothing.
    package func accountDevices(trace: TraceID) async -> Set<String>? {
        do {
            return Set((try await get(GetDevices(), trace: trace).devices ?? []).map(\.deviceId.rawValue))
        } catch {
            return nil
        }
    }

    /// Sends the frozen request once.
    package func put(_ write: SharedDocumentWrite, to key: SharedDocumentKey, trace: TraceID) async throws(RemoteFailure) {
        do {
            try await send(write, to: key, trace: trace)
        } catch {
            switch error {
            case .notFound(let failure): throw RemoteFailure(failure)
            case .failed(let failure): throw failure
            }
        }
    }

    /// The latest copy of `key`'s document, a 404 reported as `notFound`.
    private func latest(of key: SharedDocumentKey, trace: TraceID) async throws(EditorRequestFailure) -> LatestDocument {
        switch key {
        case .globalAccountData(let type):
            return .present(try await get(GetAccountData(userId: account, type: type.rawValue), trace: trace))
        case .roomAccountData(let room, let type):
            return .present(try await get(GetAccountDataPerRoom(userId: account, roomId: room, type: type.rawValue), trace: trace))
        case .state(let room, let type, let stateKey):
            let content = try await get(GetRoomStateWithKey(roomId: room, eventType: type, stateKey: stateKey), trace: trace)
            return try Self.object(of: content)
        case .pushRule:
            return try Self.object(of: try await get(GetPushRulesGlobal(), trace: trace).jsonValue())
        case .roomTags(let room):
            return try Self.object(of: try await get(GetRoomTags(userId: account, roomId: room), trace: trace).jsonValue())
        }
    }

    /// The one request that writes `write` to `key`'s document; a write of another document's shape is a
    /// Fabric bug.
    private func send(_ write: SharedDocumentWrite, to key: SharedDocumentKey, trace: TraceID) async throws(EditorRequestFailure) {
        switch (key, write) {
        case (.globalAccountData(let type), .content(let content)):
            try await send(SetAccountData(userId: account, type: type.rawValue, content: content), trace: trace)
        case (.roomAccountData(let room, let type), .content(let content)):
            try await send(SetAccountDataPerRoom(userId: account, roomId: room, type: type.rawValue, content: content), trace: trace)
        case (.state(let room, let type, let stateKey), .content(let content)):
            try await send(SetRoomStateWithKey(roomId: room, eventType: type, stateKey: stateKey, content: content), trace: trace)
        case (.pushRule(let kind, let rule), .pushRule(let request)):
            try await sendPushRule(request, kind: kind, rule: rule, trace: trace)
        case (.roomTags(let room), .tag(.put(let tag, let content))):
            let entry = FabricAPI.RoomTagEntry(order: content["order"], extensions: content.setting("order", nil))
            try await send(SetRoomTag(userId: account, roomId: room, tag: tag.wireValue, request: entry), trace: trace)
        case (.roomTags(let room), .tag(.delete(let tag))):
            try await send(DeleteRoomTag(userId: account, roomId: room, tag: tag.wireValue), trace: trace)
        case (.globalAccountData, .pushRule), (.globalAccountData, .tag), (.roomAccountData, .pushRule), (.roomAccountData, .tag),
            (.state, .pushRule), (.state, .tag), (.pushRule, .content), (.pushRule, .tag), (.roomTags, .content), (.roomTags, .pushRule):
            throw .failed(.classified(.localFault))
        }
    }

    /// One request of the per-rule endpoints.
    private func sendPushRule(
        _ request: PushRuleRequest, kind: SharedDocumentKey.RuleKind, rule: SharedDocumentKey.RuleID, trace: TraceID
    ) async throws(EditorRequestFailure) {
        switch request {
        case .setEnabled(let state):
            try await send(
                SetPushRuleEnabled(
                    kind: SetPushRuleEnabledKind(wireValue: kind.rawValue), ruleId: rule.rawValue,
                    request: SetPushRuleEnabledRequest(enabled: state.flag)), trace: trace)
        case .setActions(let actions):
            let body = try Self.decoded(SetPushRuleActionsRequest.self, from: ["actions": .array(actions)])
            try await send(
                SetPushRuleActions(kind: SetPushRuleActionsKind(wireValue: kind.rawValue), ruleId: rule.rawValue, request: body), trace: trace)
        case .put(let body, let placement):
            let request = try Self.decoded(SetPushRuleRequest.self, from: body.jsonValue())
            let anchors = PushRuleAnchors(placement)
            try await send(
                SetPushRule(
                    kind: SetPushRuleKind(wireValue: kind.rawValue), ruleId: rule.rawValue, before: anchors.before, after: anchors.after,
                    request: request), trace: trace)
        case .delete:
            try await send(DeletePushRule(kind: DeletePushRuleKind(wireValue: kind.rawValue), ruleId: rule.rawValue), trace: trace)
        }
    }

    /// One read sent as a plain request (no single flight, no coordinator retries).
    private func get<E: Endpoint>(_ endpoint: E, trace: TraceID) async throws(EditorRequestFailure) -> E.Response {
        do {
            return try await sender.send(endpoint, scope: .account(accountKey), options: SendOptions(trace: trace)).value
        } catch .rejected(.notFound, let status) {
            throw .notFound(.rejected(.notFound, status: status))
        } catch {
            throw .failed(RemoteFailure(error))
        }
    }

    /// One write.
    private func send<E: Endpoint>(_ endpoint: E, trace: TraceID) async throws(EditorRequestFailure) {
        do {
            _ = try await sender.send(endpoint, scope: .account(accountKey), options: SendOptions(trace: trace))
        } catch {
            throw .failed(RemoteFailure(error))
        }
    }

    /// The object of a response model; anything else is a protocol violation.
    private static func object(of value: JSONValue) throws(EditorRequestFailure) -> LatestDocument {
        guard case .object(let object) = value else {
            throw .failed(.classified(.protocolViolation))
        }
        return .present(object)
    }

    /// A request model decoded from JSON Fabric built; a refusal is a Fabric bug.
    private static func decoded<T: JSONDecodable>(_ type: T.Type, from value: JSONValue) throws(EditorRequestFailure) -> T {
        do {
            return try T(json: try JSONDocument.parse(value.encoded()).root)
        } catch {
            throw .failed(.classified(.localFault))
        }
    }
}

/// The `before` and `after` query parameters of a placement.
private struct PushRuleAnchors {
    /// `before`.
    let before: String?
    /// `after`.
    let after: String?

    /// The parameters of `placement`.
    init(_ placement: PushRulePlacement) {
        switch placement {
        case .unspecified:
            before = nil
            after = nil
        case .before(let rule):
            before = rule.rawValue
            after = nil
        case .after(let rule):
            before = nil
            after = rule.rawValue
        }
    }
}

/// How one editor request failed, before the editor maps it.
private enum EditorRequestFailure: Error {
    /// The server answered 404 `M_NOT_FOUND`: for a read, a confirmed absence.
    case notFound(NetworkFailure)
    /// Any other failure, classified.
    case failed(RemoteFailure)
}
