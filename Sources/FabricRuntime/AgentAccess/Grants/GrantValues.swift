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

/// One kind of action a program asks the user about before doing it (agent access 4.2): each is something other people
/// see. A grant holds one choice per kind; every kind asks unless the user turned it off for that program in Settings.
package enum AskKind: String, Sendable, Hashable, CaseIterable {
    /// Messaging a person the user has no chat with ("Ask before messaging someone new").
    case newPeople = "new_people"
    /// Creating a room or a direct chat ("Ask before creating conversations").
    case creating
    /// Joining a conversation ("Ask before joining conversations").
    case joining
    /// Accepting or declining an invitation ("Ask before answering invitations").
    case invitations
    /// Renaming a conversation ("Ask before renaming conversations").
    case renaming
    /// Changing the user's display name ("Ask before changing your display name").
    case displayName = "display_name"
}

/// The ask choices of one grant (agent access 4.2): one `AskFirst` per `AskKind`. Stored as an object with every kind's
/// name; a missing or unknown value is refused, so a body never asks less than its writer chose.
package struct AskChoices: Sendable, Hashable, JSONCodable {
    /// The kinds the user turned off; every other kind asks.
    package let notAsked: Set<AskKind>

    /// Every kind asks: the default of a new grant, and what a grant written before the choices existed reads as.
    package static let everything = AskChoices(notAsked: [])

    /// Choices that ask about every kind but `notAsked`.
    package init(notAsked: Set<AskKind>) {
        self.notAsked = notAsked
    }

    /// The choice for `kind`.
    package subscript(kind: AskKind) -> AskFirst {
        notAsked.contains(kind) ? .dontAsk : .ask
    }

    /// Whether the action of any of `kinds` asks first: one step covers an action that is several kinds at once.
    package func asks(_ kinds: AskKind...) -> Bool {
        kinds.contains { !notAsked.contains($0) }
    }

    /// These choices with `kind` set to `choice`.
    package func setting(_ kind: AskKind, to choice: AskFirst) -> AskChoices {
        var off = notAsked
        switch choice {
        case .ask: off.remove(kind)
        case .dontAsk: off.insert(kind)
        }
        return AskChoices(notAsked: off)
    }

    /// Decodes `{new_people, creating, joining, invitations, renaming, display_name}`, each `ask` or `dontAsk`.
    package init(json: JSONView) throws(JSONDecodingError) {
        var off: Set<AskKind> = []
        for kind in AskKind.allCases where try json.decode(AskFirst.self, at: JSONKey(kind.rawValue)) == .dontAsk {
            off.insert(kind)
        }
        notAsked = off
    }

    /// Every kind's choice by name.
    package func jsonValue() -> JSONValue {
        var object = JSONObject()
        for kind in AskKind.allCases {
            object[JSONKey(kind.rawValue)] = self[kind].jsonValue()
        }
        return .object(object)
    }
}

/// The options of one grant (agent access 4.2's table), sealed in the grant's body with its scope.
///
/// The sealed form has two versions. The first (`agent_access` module version 2 and before) held `new_people` and
/// `joining` beside the other options; it opens with every ask on, whatever it said, because those choices defaulted to
/// not asking and a program approved then must ask afterwards (the owner's rule: asking first is the default, and an
/// upgrade turns nothing off). The second holds `asks` instead and no `new_people`: a build of the first form cannot
/// decode it, so an older build treats such a grant as damaged and serves nothing under it rather than serving it
/// without the asks, and never rewrites it.
package struct GrantOptions: Sendable, Hashable, JSONCodable {
    /// "Include encrypted conversations".
    package let encrypted: EncryptedConversations
    /// What the program asks about first (Read and Send only).
    package let asks: AskChoices
    /// "Ask before sending files from this Mac".
    package let files: AskFirst
    /// "Notify me when it sends".
    package let sends: SendNotices
    /// "Push events into Claude Code sessions" and "Include names and message text in pushes".
    package let pushes: PushEvents

    /// The defaults of 4.2: encrypted conversations included, every ask on, files asked, sends notified, no pushes.
    package static let defaults = GrantOptions(encrypted: .included, asks: .everything, files: .ask, sends: .notify, pushes: .off)

    /// Options from their parts.
    package init(encrypted: EncryptedConversations, asks: AskChoices, files: AskFirst, sends: SendNotices, pushes: PushEvents) {
        self.encrypted = encrypted
        self.asks = asks
        self.files = files
        self.sends = sends
        self.pushes = pushes
    }

    /// These options with `asks` in place of their own.
    package func with(asks: AskChoices) -> GrantOptions {
        GrantOptions(encrypted: encrypted, asks: asks, files: files, sends: sends, pushes: pushes)
    }

    /// These options with `pushes` in place of their own.
    package func with(pushes: PushEvents) -> GrantOptions {
        GrantOptions(encrypted: encrypted, asks: asks, files: files, sends: sends, pushes: pushes)
    }

    /// Decodes the sealed form, either version: the first opens with every ask on.
    package init(json: JSONView) throws(JSONDecodingError) {
        encrypted = try json.decode(EncryptedConversations.self, at: "encrypted")
        if let second = try json.decodeIfPresent(AskChoices.self, at: "asks") {
            asks = second
        } else {
            // The first version: its two choices are read and checked, then replaced by every ask on.
            _ = try json.decode(AskFirst.self, at: "new_people")
            _ = try json.decode(AskFirst.self, at: "joining")
            asks = .everything
        }
        files = try json.decode(AskFirst.self, at: "files")
        sends = try json.decode(SendNotices.self, at: "sends")
        pushes = try json.decode(PushEvents.self, at: "pushes")
    }

    /// The sealed form, second version.
    package func jsonValue() -> JSONValue {
        [
            "encrypted": encrypted.jsonValue(), "asks": asks.jsonValue(), "files": files.jsonValue(), "sends": sends.jsonValue(),
            "pushes": pushes.jsonValue(),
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
