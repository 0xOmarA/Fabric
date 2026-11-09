internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import Synchronization

/// Each person's push rules on a design world (DESIGN.md 5.2 row 7: Noor's Hide Alerts in Fabric Community), as
/// tuwunel keeps them: the server-default rules a new account gets (`DesignRoutes.pushRules(of:)`), changed by the
/// push-rule API (`push_notifications.md`, "Push Rules: API"): reads of the whole set, one rule, its `actions` or its
/// `enabled`; a user rule added or replaced (`PUT /pushrules/global/{kind}/{ruleId}`, first among the kind's user rules
/// unless `before` or `after` names another); its `actions` or `enabled` set; and its deletion. A rule the account does
/// not have reads 404 `M_NOT_FOUND`; a server-default rule cannot be replaced or deleted (400 `M_INVALID_PARAM`).
/// Fabric's shared-document edit of the rules reads them, writes one rule and reads back (backbone 4.5, Law 16), so the
/// read-back shows the change. `designCorpusScriptsMatchTuwunel` compares each answer with tuwunel's.
final class DesignPushRules: Sendable {
    /// Each user's rule set (`{"global": {...}}`), made from the defaults on first use.
    private let sets = Mutex<[String: JSONObject]>([:])

    /// An empty store.
    init() {}

    /// Puts a copy of every user's rule set into `other`, a fork's store.
    func copy(into other: DesignPushRules) {
        let sets = sets.withLock { $0 }
        other.sets.withLock { $0 = sets }
    }

    /// `user`'s rule set now (`{"global": {...}}`), the content of their `m.push_rules` account data.
    func rules(of user: String) -> JSONValue {
        .object(sets.withLock { $0[user] } ?? Self.defaults(of: user))
    }

    /// The routes: reads, writes and deletions under `/pushrules/`.
    func routes(user: @escaping @Sendable (ServerRequest) -> String?) -> [MemoryRoute] {
        let prefix = "/_matrix/client/v3/pushrules"
        let methods: [HTTPMethod] = [.get, .put, .delete]
        return methods.map { method in
            MemoryRoute("design.pushRules", serving: RequestPattern(method, pathPrefix: prefix)) { [self] request, _ in
                guard let owner = user(request) else {
                    return .answer(.response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "Unknown access token.")))
                }
                return .answer(.response(answer(request, of: owner)))
            }
        }
    }

    /// The answer to one push-rule request of `user`.
    private func answer(_ request: ServerRequest, of user: String) -> ServerResponse {
        let segments = (ModelRequest(request)?.segments ?? []).filter { !$0.isEmpty }
        return sets.withLock { sets in
            var set = sets[user] ?? Self.defaults(of: user)
            defer { sets[user] = set }
            switch (request.method, segments.count) {
            case (.get, 1):
                return .ok(.object(set))
            case (.get, 2) where segments[1] == "global":
                return .ok(set["global"] ?? .object(JSONObject()))
            case (_, 4...5) where segments[1] == "global":
                return Self.rule(request, kind: segments[2], id: segments[3], attribute: segments.count == 5 ? segments[4] : nil, in: &set)
            default:
                return .matrixError(status: 400, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")
            }
        }
    }

    /// The answer to a request on one rule (or one of its attributes, `actions` or `enabled`), changing `set` for a
    /// write.
    private static func rule(_ request: ServerRequest, kind: String, id: String, attribute: String?, in set: inout JSONObject) -> ServerResponse {
        let notFound = ServerResponse.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "Push rule not found.")
        guard kinds.contains(kind) else {
            return .matrixError(status: 400, errcode: "M_UNRECOGNIZED", message: "Unknown push rule kind.")
        }
        var global = set["global"]?.objectValue ?? JSONObject()
        defer { set["global"] = .object(global) }
        var rules = global[JSONKey(kind)]?.arrayValue ?? []
        defer { global[JSONKey(kind)] = .array(rules) }
        let index = rules.firstIndex { $0.objectValue?["rule_id"] == .string(id) }
        let body: JSONObject? =
            if case .value(let value) = ModelRequest(request)?.json { value.objectValue } else { nil }
        switch (request.method, attribute) {
        case (.get, nil):
            return index.map { .ok(rules[$0]) } ?? notFound
        case (.get, let attribute?) where ["actions", "enabled"].contains(attribute):
            guard let index, let value = rules[index].objectValue?[JSONKey(attribute)] else {
                return notFound
            }
            return .ok(.object(JSONObject(members: [JSONObject.Member(key: JSONKey(attribute), value: value)])))
        case (.put, nil):
            guard let body, let actions = body["actions"] else {
                return .matrixError(status: 400, errcode: "M_BAD_JSON", message: "Missing actions.")
            }
            if let index, rules[index].objectValue?["default"] == .bool(true) {
                return .matrixError(status: 400, errcode: "M_INVALID_PARAM", message: "Cannot replace a server-default rule.")
            }
            var made = JSONObject(members: [
                JSONObject.Member(key: "actions", value: actions), JSONObject.Member(key: "default", value: .bool(false)),
                JSONObject.Member(key: "enabled", value: .bool(true)), JSONObject.Member(key: "rule_id", value: .string(id)),
            ])
            if let conditions = body["conditions"], ["override", "underride"].contains(kind) {
                made["conditions"] = conditions
            }
            if let pattern = body["pattern"], kind == "content" {
                made["pattern"] = pattern
            }
            if let index {
                rules.remove(at: index)
            }
            rules.insert(.object(made), at: position(for: request, in: rules))
            return .ok(.object(JSONObject()))
        case (.put, let attribute?) where ["actions", "enabled"].contains(attribute):
            guard let index, var rule = rules[index].objectValue else {
                return notFound
            }
            guard let value = body?[JSONKey(attribute)] else {
                return .matrixError(status: 400, errcode: "M_BAD_JSON", message: "Missing \(attribute).")
            }
            rule[JSONKey(attribute)] = value
            rules[index] = .object(rule)
            return .ok(.object(JSONObject()))
        case (.delete, nil):
            guard let index else {
                return notFound
            }
            guard rules[index].objectValue?["default"] != .bool(true) else {
                return .matrixError(status: 400, errcode: "M_INVALID_PARAM", message: "Cannot delete a server-default rule.")
            }
            rules.remove(at: index)
            return .ok(.object(JSONObject()))
        default:
            return .matrixError(status: 400, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")
        }
    }

    /// Where a new user rule goes among `rules`: before the rule `before` names, after the one `after` names, or else
    /// first in its kind, after the master rule only (user rules outrank the server-default rules of their kind).
    private static func position(for request: ServerRequest, in rules: [JSONValue]) -> Int {
        let ids = rules.map { $0.objectValue?["rule_id"] }
        if let before = request.queryValue("before"), let index = ids.firstIndex(of: .string(before)) {
            return index
        }
        if let after = request.queryValue("after"), let index = ids.firstIndex(of: .string(after)) {
            return index + 1
        }
        return rules.firstIndex { $0.objectValue?["rule_id"] != .string(".m.rule.master") } ?? rules.count
    }

    /// The push-rule kinds.
    private static let kinds = ["override", "content", "room", "sender", "underride"]

    /// The defaults of `user` as an object.
    private static func defaults(of user: String) -> JSONObject {
        DesignRoutes.pushRules(of: user).objectValue ?? JSONObject()
    }
}

/// The two reads of a rule set the push-rule store makes.
extension JSONValue {
    /// The object of an object value; nil for other values.
    fileprivate var objectValue: JSONObject? {
        guard case .object(let object) = self else {
            return nil
        }
        return object
    }

    /// The elements of an array value; nil for other values.
    fileprivate var arrayValue: [JSONValue]? {
        guard case .array(let elements) = self else {
            return nil
        }
        return elements
    }
}
