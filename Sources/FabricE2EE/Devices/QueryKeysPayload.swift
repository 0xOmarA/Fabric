package import FabricCore
package import FabricJSON
internal import FabricStore
package import FabricWork

/// The persisted state of one `e2ee.queryKeys` intent (EI 1.14, 1.34).
///
/// JSON form `{"phase": "idle"}`, `{"phase": "changes", "from": token, "to": token}` or
/// `{"phase": "query", "users": [{"nid": n, "user": id, "gen": g}]}`: the users of the batch carry the dirty
/// generation they had when the batch was prepared, which the recording transaction compares (EI 1.14).
package struct QueryKeysPayload: IntentPayload {
    /// Where the intent stands.
    package let phase: QueryKeysPhase

    /// A payload in `phase`.
    package init(phase: QueryKeysPhase) {
        self.phase = phase
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "phase") {
        case "idle":
            phase = .idle
        case "changes":
            phase = .changesSince(from: try json.decode(SyncToken.self, at: "from"), to: try json.decode(SyncToken.self, at: "to"))
        case "query":
            phase = .querying(try json.member("users").elements().map(PendingQuery.init(payload:)))
        default:
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.queryKeys.phase")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch phase {
        case .idle:
            ["phase": "idle"]
        case .changesSince(let from, let to):
            ["phase": "changes", "from": from.jsonValue(), "to": to.jsonValue()]
        case .querying(let batch):
            ["phase": "query", "users": .array(batch.map(\.payload))]
        }
    }
}

/// Where an `e2ee.queryKeys` intent stands.
package enum QueryKeysPhase: Sendable, Hashable {
    /// The next `prepare` picks the users whose lists need a query.
    case idle
    /// `GET /keys/changes` between two sync tokens comes first (a stream restarted from scratch, EI 1.14).
    case changesSince(from: SyncToken, to: SyncToken)
    /// A prepared batch, with each user's generation at issue.
    case querying([PendingQuery])
}

/// The steps of `e2ee.queryKeys`.
package enum QueryKeysStep: String, IntentStep {
    /// Picks the next batch of up to 250 users (local).
    case prepare
    /// `GET /keys/changes` (remote).
    case fetchChanges
    /// `POST /keys/query` for the batch (remote).
    case query
}

/// A pending query as a payload member.
extension PendingQuery {
    /// `{"nid": n, "user": id, "gen": g}`.
    fileprivate var payload: JSONValue {
        ["nid": .number(JSONNumber(nid.value)), "user": user.jsonValue(), "gen": .number(JSONNumber(generation.value))]
    }

    /// Decodes the payload member form.
    fileprivate init(payload view: JSONView) throws(JSONDecodingError) {
        let user = try view.decode(UserId.self, at: "user")
        guard let nid = try? UserNid(try view.decode(Int64.self, at: "nid")),
            let generation = try? DirtyGeneration(try view.decode(Int64.self, at: "gen"))
        else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.queryKeys.user")))
        }
        self.init(nid: nid, user: user, generation: generation)
    }
}
