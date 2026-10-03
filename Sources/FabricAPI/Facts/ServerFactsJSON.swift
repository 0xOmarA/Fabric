import FabricCore
package import FabricJSON

/// Facts persist in the account's `edge` module as one JSON document; every fact keeps its knowledge state,
/// so a restart sees "never fetched" and "fetched, absent" as different things (a failed refresh never
/// overwrites a known value with a negative one, STARTUP-10).
extension ServerFacts: JSONCodable {
    /// Decodes the persisted document.
    package init(json: JSONView) throws(JSONDecodingError) {
        let counter: CommitSeq
        do {
            counter = try CommitSeq(try json.decode(Int64.self, at: "refreshed_at"))
        } catch {
            throw JSONDecodingError(
                path: [.key("refreshed_at")], failure: .constraint(JSONConstraintViolation(rule: "serverFacts.refreshedAt")))
        }
        self.init(
            versions: try KnowledgeJSON.decode(SupportedVersions.self, json, at: "versions"),
            capabilities: try KnowledgeJSON.decode(ServerCapabilities.self, json, at: "capabilities"),
            mediaConfig: try KnowledgeJSON.decode(MediaConfig.self, json, at: "media_config"),
            authMetadata: try KnowledgeJSON.decode(AuthServerMetadata.self, json, at: "auth_metadata"), refreshedAt: counter)
    }

    /// Encodes the persisted document.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "versions", value: KnowledgeJSON.encode(versions)),
                JSONObject.Member(key: "capabilities", value: KnowledgeJSON.encode(capabilities)),
                JSONObject.Member(key: "media_config", value: KnowledgeJSON.encode(mediaConfig)),
                JSONObject.Member(key: "auth_metadata", value: KnowledgeJSON.encode(authMetadata)),
                JSONObject.Member(key: "refreshed_at", value: refreshedAt.value.jsonValue()),
            ], extensions: JSONObject())
    }
}

/// The persisted form of `Knowledge`: `{"state": "known", "value": ...}`, `{"state": "confirmedAbsent"}`,
/// `{"state": "unknown", "reason": ...}` or `{"state": "unavailable", "reason": ...}`.
enum KnowledgeJSON {
    /// Encodes a fact with its state.
    static func encode<Value: JSONEncodable>(_ knowledge: Knowledge<Value>) -> JSONValue {
        switch knowledge {
        case .known(let value):
            state("known", extra: [JSONObject.Member(key: "value", value: value.jsonValue())])
        case .confirmedAbsent:
            state("confirmedAbsent", extra: [])
        case .unknown(let reason):
            state("unknown", extra: [JSONObject.Member(key: "reason", value: .string(name(of: reason)))])
        case .unavailable(let reason):
            state("unavailable", extra: [JSONObject.Member(key: "reason", value: .string(name(of: reason)))])
        }
    }

    /// Decodes the member `key` of `json` as a fact; a missing member is `unknown(.notYetLoaded)`, which is
    /// what a store written before the fact existed knows about it.
    static func decode<Value: JSONDecodable & Sendable>(
        _ type: Value.Type, _ json: JSONView, at key: JSONKey
    ) throws(JSONDecodingError) -> Knowledge<Value> {
        guard let member = json[key] else {
            return .unknown(.notYetLoaded)
        }
        do throws(JSONDecodingError) {
            switch try member.decode(String.self, at: "state") {
            case "known": return .known(try member.decode(Value.self, at: "value"))
            case "confirmedAbsent": return .confirmedAbsent
            case "unknown": return .unknown(try reason(try member.decode(String.self, at: "reason")))
            case "unavailable": return .unavailable(try unavailability(try member.decode(String.self, at: "reason")))
            default: throw JSONDecodingError(path: [.key("state")], failure: .constraint(JSONConstraintViolation(rule: "knowledge.state")))
            }
        } catch {
            throw error.prefixed(with: .key(key))
        }
    }

    /// An object with the state name first.
    private static func state(_ name: String, extra: [JSONObject.Member]) -> JSONValue {
        .object(JSONObject(members: [JSONObject.Member(key: "state", value: .string(name))] + extra))
    }

    /// The persisted name of an unknown reason.
    private static func name(of reason: UnknownReason) -> String {
        switch reason {
        case .notYetLoaded: "notYetLoaded"
        case .partialData: "partialData"
        case .notReportedByServer: "notReportedByServer"
        case .staleAfterContinuityLoss: "staleAfterContinuityLoss"
        }
    }

    /// The reason a persisted name stands for.
    private static func reason(_ name: String) throws(JSONDecodingError) -> UnknownReason {
        switch name {
        case "notYetLoaded": .notYetLoaded
        case "partialData": .partialData
        case "notReportedByServer": .notReportedByServer
        case "staleAfterContinuityLoss": .staleAfterContinuityLoss
        default: throw JSONDecodingError(path: [.key("reason")], failure: .constraint(JSONConstraintViolation(rule: "knowledge.unknownReason")))
        }
    }

    /// The persisted name of an unavailability.
    private static func name(of reason: Unavailability) -> String {
        switch reason {
        case .locked: "locked"
        case .interactionRequired: "interactionRequired"
        case .denied: "denied"
        case .transient(let code): "transient:\(code)"
        case .storeFailed(let store): "storeFailed:\(name(of: store))"
        }
    }

    /// The persisted name of a store failure class.
    private static func name(of store: StoreUnavailability) -> String {
        switch store {
        case .transient: "transient"
        case .full: "full"
        case .fatal: "fatal"
        case .ownershipLost: "ownershipLost"
        case .localFault: "localFault"
        }
    }

    /// The unavailability a persisted name stands for.
    private static func unavailability(_ name: String) throws(JSONDecodingError) -> Unavailability {
        switch name {
        case "locked": return .locked
        case "interactionRequired": return .interactionRequired
        case "denied": return .denied
        default:
            if let store = StoreUnavailability.allCases.first(where: { self.name(of: .storeFailed($0)) == name }) {
                return .storeFailed(store)
            }
            guard name.hasPrefix("transient:"), let code = Int32(name.dropFirst("transient:".count)) else {
                throw JSONDecodingError(path: [.key("reason")], failure: .constraint(JSONConstraintViolation(rule: "knowledge.unavailability")))
            }
            return .transient(code: code)
        }
    }
}
