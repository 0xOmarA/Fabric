package import FabricCore
package import FabricJSON

/// The kind of a push rule, which fixes its priority class and how it matches (spec `push.md` "Push
/// Rules"). Open: kinds a later spec adds (`postcontent` was proposed) are kept verbatim and not evaluated
/// (PN 1.6.1 `unevaluatedKinds`).
package enum PushRuleKind: Sendable, Hashable {
    /// `override`: highest priority, conditions.
    case override
    /// `content`: a glob `pattern` on `content.body`.
    case content
    /// `room`: the rule ID is a room ID.
    case room
    /// `sender`: the rule ID is a user ID.
    case sender
    /// `underride`: lowest priority, conditions.
    case underride
    /// A kind this spec version does not define, verbatim.
    case unknown(String)

    /// The five kinds of v1.19 in evaluation order (after `.m.rule.master`, PN 1.6.2).
    package static let evaluationOrder: [PushRuleKind] = [.override, .content, .room, .sender, .underride]

    /// The kind named by `rawValue`, compared by bytes.
    package init(rawValue: String) {
        self = Self.evaluationOrder.first { $0.rawValue.utf8.elementsEqual(rawValue.utf8) } ?? .unknown(rawValue)
    }

    /// The kind's wire name (the ruleset key and the `{kind}` path parameter).
    package var rawValue: String {
        switch self {
        case .override: "override"
        case .content: "content"
        case .room: "room"
        case .sender: "sender"
        case .underride: "underride"
        case .unknown(let name): name
        }
    }
}

/// Push rule kinds decode from and encode to their name.
extension PushRuleKind: JSONCodable {
    /// Decodes a kind name.
    package init(json: JSONView) throws(JSONDecodingError) {
        self.init(rawValue: try json.string())
    }

    /// The kind name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// A push rule ID: server-default rules start with a dot (`.m.rule.master`); room and sender rules use the
/// room or user ID (spec `push_rule.yaml`). Non-empty; compared by bytes.
package struct PushRuleId: ByteIdentified, JSONCodable {
    /// The rule ID text.
    package let rawValue: String

    /// Validates a rule ID: non-empty and without NUL.
    package init(_ rawValue: String) throws(IdentifierError) {
        guard !rawValue.isEmpty else {
            throw .empty
        }
        guard !rawValue.utf8.contains(0) else {
            throw .containsNul
        }
        self.rawValue = rawValue
    }

    /// Decodes a rule ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do {
            self = try PushRuleId(text)
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "identifier.pushRuleId.invalid")))
        }
    }
}

/// Whether a rule is one of the server's predefined rules (`default`).
package enum RuleOrigin: Sendable, Equatable {
    /// `default: true`: a predefined rule.
    case serverDefault
    /// `default: false`: created by the user.
    case userDefined
}

/// Whether a rule participates in evaluation (`enabled`).
package enum RuleEnablement: Sendable, Equatable {
    /// `enabled: true`.
    case enabled
    /// `enabled: false`: never matches.
    case disabled
}
