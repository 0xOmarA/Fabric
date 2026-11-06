package import FabricAccount
package import FabricCore
package import FabricJSON
package import FabricWork

/// A grant option stored by its name: an unknown name is refused, never read as a default, so a body written by a
/// later build with an option this build does not know fails to open as a whole rather than granting less or more.
package protocol GrantOptionName: RawRepresentable, JSONCodable where RawValue == String {}

extension GrantOptionName {
    /// Decodes the option's name.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let value = Self(rawValue: try json.string()) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.grant.option")))
        }
        self = value
    }

    /// Encodes the option's name.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// Whether a grant includes encrypted conversations (agent access 4.2, 4.10): on by default (owner decision 17).
package enum EncryptedConversations: String, Sendable, Hashable, CaseIterable, GrantOptionName {
    /// Encrypted conversations are read like any other.
    case included
    /// Encrypted conversations are absent from every listing, event, resource and read.
    case excluded
}

/// Whether a kind of action waits for the user's Allow in Fabric's step sheet (agent access 4.2).
package enum AskFirst: String, Sendable, Hashable, CaseIterable, GrantOptionName {
    /// The action waits for the user's Allow.
    case ask
    /// The action runs on the grant alone.
    case dontAsk
}

/// Whether Fabric posts a notice when the client sends (agent access 4.2, "Notify me when it sends").
package enum SendNotices: String, Sendable, Hashable, CaseIterable, GrantOptionName {
    /// "Claude Code sent a message in Design", coalesced (on by default).
    case notify
    /// No notice.
    case silent
}

/// Whether events are pushed into Claude Code sessions (agent access 4.2, 8.7), and with how much.
package enum PushEvents: String, Sendable, Hashable, CaseIterable, GrantOptionName {
    /// No channel pushes (the default).
    case off
    /// Pushes with counts and references only.
    case referencesOnly
    /// Pushes with a delimited paragraph of names and text ("Include names and message text in pushes").
    case withNamesAndText
}

/// The options of one grant (agent access 4.2's table), sealed in the grant's body with its scope.
package struct GrantOptions: Sendable, Hashable, JSONCodable {
    /// "Include encrypted conversations".
    package let encrypted: EncryptedConversations
    /// "Ask before messaging someone new" (Read and Send only).
    package let newPeople: AskFirst
    /// "Ask before joining conversations" (Read and Send only).
    package let joining: AskFirst
    /// "Ask before sending files from this Mac".
    package let files: AskFirst
    /// "Notify me when it sends".
    package let sends: SendNotices
    /// "Push events into Claude Code sessions" and "Include names and message text in pushes".
    package let pushes: PushEvents

    /// The defaults of 4.2: encrypted conversations included, no confirmations, files asked, sends notified, no pushes.
    package static let defaults = GrantOptions(
        encrypted: .included, newPeople: .dontAsk, joining: .dontAsk, files: .ask, sends: .notify, pushes: .off)

    /// Options from their parts.
    package init(
        encrypted: EncryptedConversations, newPeople: AskFirst, joining: AskFirst, files: AskFirst, sends: SendNotices, pushes: PushEvents
    ) {
        self.encrypted = encrypted
        self.newPeople = newPeople
        self.joining = joining
        self.files = files
        self.sends = sends
        self.pushes = pushes
    }

    /// Decodes the sealed form.
    package init(json: JSONView) throws(JSONDecodingError) {
        encrypted = try json.decode(EncryptedConversations.self, at: "encrypted")
        newPeople = try json.decode(AskFirst.self, at: "new_people")
        joining = try json.decode(AskFirst.self, at: "joining")
        files = try json.decode(AskFirst.self, at: "files")
        sends = try json.decode(SendNotices.self, at: "sends")
        pushes = try json.decode(PushEvents.self, at: "pushes")
    }

    /// The sealed form.
    package func jsonValue() -> JSONValue {
        [
            "encrypted": encrypted.jsonValue(), "new_people": newPeople.jsonValue(), "joining": joining.jsonValue(), "files": files.jsonValue(),
            "sends": sends.jsonValue(), "pushes": pushes.jsonValue(),
        ]
    }
}

/// What one grant's sealed body holds (agent access 4.3): `{scope, options, consented_classes, granted_at}`. It is
/// sealed under the account's sealing key with the row's client, account and generation bound, so a body copied from
/// another row, another account or another generation never opens.
package struct GrantBody: Sendable, Hashable, JSONCodable {
    /// What the client may do on the account.
    package let scope: AccessScope
    /// The options.
    package let options: GrantOptions
    /// The classes whose clauses the user read when granting (4.2: no silent widening).
    package let consentedClasses: Set<ActionClass>
    /// When the user granted it, on the account's homeserver clock (Law 14: no local instant is persisted); `nil` when
    /// the app had no reading of that clock yet.
    package let grantedAt: ServerInstant?

    /// A body.
    package init(scope: AccessScope, options: GrantOptions, consentedClasses: Set<ActionClass>, grantedAt: ServerInstant?) {
        self.scope = scope
        self.options = options
        self.consentedClasses = consentedClasses
        self.grantedAt = grantedAt
    }

    /// Decodes the opened form.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let scope = AccessScope(rawValue: try json.decode(String.self, at: "scope")) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "agentAccess.grant.scope")))
        }
        self.scope = scope
        options = try json.decode(GrantOptions.self, at: "options")
        var classes: Set<ActionClass> = []
        for element in try json.member("consented_classes").elements() {
            classes.insert(try element.decode(ActionClass.self))
        }
        consentedClasses = classes
        grantedAt = try json.decodeIfPresent(Int64.self, at: "granted_at").map(ServerInstant.init(milliseconds:))
    }

    /// The form that is sealed: classes sorted, so one body always seals the same plaintext.
    package func jsonValue() -> JSONValue {
        var object: JSONObject = [
            "scope": .string(scope.rawValue), "options": options.jsonValue(),
            "consented_classes": .array(consentedClasses.map(\.rawValue).sorted().map(JSONValue.string)),
        ]
        if let grantedAt {
            object["granted_at"] = grantedAt.milliseconds.jsonValue()
        }
        return .object(object)
    }
}

/// The user's decision on a client (agent access 4.3 `access_client.state`).
package enum ClientDecision: Int64, Sendable, Hashable, CaseIterable {
    /// Allowed: the client holds the grants written with it.
    case approved = 1
    /// Don't Allow: the client's requests are silenced until the user removes the row.
    case denied = 2
}

/// The identity of a client as the app copied it from the request row whose MAC verified (agent access 4.3, 4.5): its
/// measured code, host kind, display name and icon path. The key is always computed from the code, never read.
package struct ClientIdentity: Sendable, Hashable {
    /// The measured code.
    package let code: ClientCode
    /// Its host kind.
    package let kind: ClientHostKind
    /// The display name of 3.5, never the declared `clientInfo` name.
    package let displayName: String
    /// The bundle's icon file, or `nil` for the generic executable icon.
    package let iconPath: String?

    /// An identity.
    package init(code: ClientCode, kind: ClientHostKind, displayName: String, iconPath: String?) {
        self.code = code
        self.kind = kind
        self.displayName = displayName
        self.iconPath = iconPath
    }

    /// The client key, computed from the code (3.5).
    package var key: ClientKey {
        code.key
    }
}

/// One `access_client` row as read (agent access 4.3).
package struct AccessClientRecord: Sendable, Hashable {
    /// Who the client is.
    package let identity: ClientIdentity
    /// The user's decision.
    package let decision: ClientDecision
    /// The module generation of the write that made the decision.
    package let generation: Int64

    /// A record.
    package init(identity: ClientIdentity, decision: ClientDecision, generation: Int64) {
        self.identity = identity
        self.decision = decision
        self.generation = generation
    }
}

/// One `access_grant` row as stored, before its body is opened (agent access 4.3).
package struct StoredGrantRow: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// The account.
    package let account: AccountKey
    /// The generation the body is bound to.
    package let generation: Int64
    /// The sealed body.
    package let body: [UInt8]

    /// A row.
    package init(client: ClientKey, account: AccountKey, generation: Int64, body: [UInt8]) {
        self.client = client
        self.account = account
        self.generation = generation
        self.body = body
    }

    /// The row key of the body's associated data: `<client_key><account_key><generation>` (4.3).
    package var bodyRowKey: [UInt8] {
        Array("\(client.hex)\(account.rawValue)\(generation)".utf8)
    }

    /// One entry of the anchor's canonical list: `client_key|account_key|generation`.
    var anchorEntry: String {
        "\(client.hex)|\(account.rawValue)|\(generation)"
    }
}

/// One grant whose body opened under its account's key and whose account's grant set the anchor authenticated
/// (agent access 4.3).
package struct VerifiedGrant: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// The account.
    package let account: AccountKey
    /// The grant's generation, which every request checks (4.6).
    package let generation: Int64
    /// The opened body.
    package let body: GrantBody

    /// A verified grant.
    package init(client: ClientKey, account: AccountKey, generation: Int64, body: GrantBody) {
        self.client = client
        self.account = account
        self.generation = generation
        self.body = body
    }
}
