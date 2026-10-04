package import FabricJSON
package import FabricProtocol
package import FabricWork

/// The latest server copy of a shared document as `fetchLatest` read it (DC 13.2): a 404 is confirmed absent,
/// an empty base, never a fallback to the synced copy (C22).
///
/// For account data and state events the object is the content; for push rules it is the global ruleset
/// (`{"override": [...], "content": [...], ...}`); for room tags it is the `/tags` response
/// (`{"tags": {...}}`).
package enum LatestDocument: Sendable, Hashable, JSONCodable {
    /// The server has no such document.
    case absent
    /// The document's object.
    case present(JSONObject)

    /// The object to edit: the document's, or an empty one for an absent document.
    var object: JSONObject {
        switch self {
        case .absent: JSONObject()
        case .present(let object): object
        }
    }

    /// Whether the document is absent or `{}`, which account data uses for "deleted".
    var isAbsentOrEmpty: Bool {
        switch self {
        case .absent: true
        case .present(let object): object.members.isEmpty
        }
    }

    /// Decodes `null` (absent) or the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = json.isNull ? .absent : .present(try JSONObject(json: json))
    }

    /// Encodes `null` (absent) or the object.
    package func jsonValue() -> JSONValue {
        switch self {
        case .absent: .null
        case .present(let object): .object(object)
        }
    }
}

/// The result of merging a patch into the latest copy (DC 13.2 `merge`), returned to the calling kind.
package enum DocumentMergeOutcome: Sendable, Equatable {
    /// Freeze these exact bytes and send them once.
    case write(SharedDocumentWrite)
    /// The latest copy already shows the patch's effect: success without a write (a lost-response write that
    /// landed, or a value set elsewhere).
    case alreadyApplied
    /// The patch must change an entry the latest copy does not let Fabric decode: wait for the user ("replace
    /// this entry" or "cancel", `ParkReason.documentNeedsAttention`, C22).
    case needsAttention(SharedDocumentKey)
    /// The patch's precondition does not hold against this latest copy: no write; only the calling kind knows
    /// what it means (EI turns it into `concurrentRecoveryKeyChange`, `recoveryCreatedElsewhere` or a store
    /// retirement).
    case preconditionFailed(LatestDocument)
}

/// What a merge does with an entry it must change but cannot decode.
package enum UndecodableEntryPolicy: Sendable, Hashable, JSONCodable {
    /// Wait for the user (the default, C22).
    case waitForUser
    /// The user chose "replace this entry": the patch overwrites it.
    case replace

    /// Decodes `"waitForUser"` or `"replace"`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.string() {
        case "waitForUser": self = .waitForUser
        case "replace": self = .replace
        default: throw TaggedJSON.violation("undecodableEntryPolicy")
        }
    }

    /// Encodes the policy's name.
    package func jsonValue() -> JSONValue {
        switch self {
        case .waitForUser: "waitForUser"
        case .replace: "replace"
        }
    }
}

/// The exact request a merge froze (DC 13.2 `put`), sent to the edit's document.
package enum SharedDocumentWrite: Sendable, Hashable, JSONCodable {
    /// `PUT` the whole content (account data, room account data, a state event).
    case content(JSONObject)
    /// One request of the per-rule push-rule endpoints.
    case pushRule(PushRuleRequest)
    /// One request of the per-tag endpoints.
    case tag(TagRequest)

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "write")
        switch (tagged.tag, tagged.parts.count) {
        case ("content", 1): self = .content(try JSONObject(json: tagged.parts[0]))
        case ("pushRule", 1): self = .pushRule(try PushRuleRequest(json: tagged.parts[0]))
        case ("tag", 1): self = .tag(try TagRequest(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .content(let object): ["content", .object(object)]
        case .pushRule(let request): ["pushRule", request.jsonValue()]
        case .tag(let request): ["tag", request.jsonValue()]
        }
    }
}

/// A request of the per-rule push-rule endpoints.
package enum PushRuleRequest: Sendable, Hashable, JSONCodable {
    /// `PUT .../enabled`.
    case setEnabled(PushRuleState)
    /// `PUT .../actions`.
    case setActions([JSONValue])
    /// `PUT` the rule with `before`/`after`.
    case put(PushRuleBody, PushRulePlacement)
    /// `DELETE` the rule.
    case delete

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try PushRulePatch(json: json) {
        case .setEnabled(let state): self = .setEnabled(state)
        case .setActions(let actions): self = .setActions(actions)
        case .add(let body, let placement): self = .put(body, placement)
        case .delete: self = .delete
        }
    }

    /// Encodes the tagged form (the same as the patch it comes from).
    package func jsonValue() -> JSONValue {
        switch self {
        case .setEnabled(let state): PushRulePatch.setEnabled(state).jsonValue()
        case .setActions(let actions): PushRulePatch.setActions(actions).jsonValue()
        case .put(let body, let placement): PushRulePatch.add(body, placement).jsonValue()
        case .delete: PushRulePatch.delete.jsonValue()
        }
    }
}

/// A request of the per-tag endpoints.
package enum TagRequest: Sendable, Hashable, JSONCodable {
    /// `PUT .../tags/{tag}` with the tag's whole object (unknown keys kept).
    case put(TagName, JSONObject)
    /// `DELETE .../tags/{tag}`.
    case delete(TagName)

    /// Decodes `["put", tag, object]` or `["delete", tag]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "tagRequest")
        switch (tagged.tag, tagged.parts.count) {
        case ("put", 2): self = .put(try TagName(json: tagged.parts[0]), try JSONObject(json: tagged.parts[1]))
        case ("delete", 1): self = .delete(try TagName(json: tagged.parts[0]))
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .put(let tag, let object): ["put", tag.jsonValue(), .object(object)]
        case .delete(let tag): ["delete", tag.jsonValue()]
        }
    }
}
