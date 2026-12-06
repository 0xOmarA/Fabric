package import FabricJSON

/// A kind of activity line: a line in a conversation that no person wrote (DESIGN 3.8.8.1). Each kind can be shown
/// or hidden in Settings, and each conversation can follow Settings or override it, kind by kind.
///
/// The order of the cases is the order of every list that shows them. The raw value is the key the account data
/// `app.fabric.activity_lines` stores the kind under (DESIGN 3.8.8.6); a later build adds a kind as a new key.
///
/// ```swift
/// for kind in ActivityLineKind.allCases { print(kind.rawValue) }   // "joins_and_leaves", "profile_changes", …
/// ```
nonisolated package enum ActivityLineKind: String, Sendable, Hashable, CaseIterable {
    /// People joining and leaving: joins, leaves, invitations, requests to join and their outcomes.
    case joinsAndLeaves = "joins_and_leaves"
    /// A member's display name or picture changed.
    case profileChanges = "profile_changes"
    /// People removed, banned or unbanned, and moderation policy rules.
    case removalsAndBans = "removals_and_bans"
    /// The conversation's name, topic, picture, address, join rule, history visibility, permissions, server list and
    /// policy server.
    case conversationChanges = "conversation_changes"
    /// The pinned messages changed.
    case pins
    /// "This message was deleted."
    case deletedMessages = "deleted_messages"
    /// An event Fabric cannot show.
    case unsupported

    /// Settings' choice while the document states none: pins hidden, as Slack adds no line when a message is pinned or
    /// unpinned (its tack and "Pinned by" label say it), and deleted messages hidden, as Slack removes a deleted message
    /// outright (a deleted thread root keeps its line, which no choice hides); every other kind shown.
    package var standardSetting: ActivityLineSetting {
        self == .pins || self == .deletedMessages ? .hide : .show
    }
}

/// Settings' choice for one kind of activity line (DESIGN 3.8.8.3): absent from the document means the kind's
/// `standardSetting`.
nonisolated package enum ActivityLineSetting: String, Sendable, Hashable, CaseIterable {
    /// The kind's lines show.
    case show
    /// The kind's lines are hidden.
    case hide
}

/// A conversation's override of Settings for one kind (DESIGN 3.8.8.3); a kind without one follows Settings.
nonisolated package enum ActivityLineOverride: String, Sendable, Hashable, CaseIterable {
    /// The kind's lines show in the conversation whatever Settings says.
    case alwaysShow = "always_show"
    /// The kind's lines are hidden in the conversation whatever Settings says.
    case alwaysHide = "always_hide"
}

/// The account data that keeps the choices: the type and its version (DESIGN 3.8.8.6).
nonisolated package enum ActivityLinesDocument {
    /// `app.fabric.activity_lines`, global for Settings' choices and per room for a conversation's.
    package static let type = "app.fabric.activity_lines"
    /// The document version this build reads and writes.
    package static let version: Int64 = 1
    /// `v`.
    static let versionKey: JSONKey = "v"
    /// `kinds`.
    static let kindsKey: JSONKey = "kinds"
}

/// An edit of the account's global `app.fabric.activity_lines` (DC 13.3): Settings' choice for one kind.
nonisolated package enum GlobalActivityLinesPatch: Sendable, Hashable, JSONCodable {
    /// Sets the kind's choice.
    case set(ActivityLineKind, ActivityLineSetting)

    /// Decodes `["set", kind, setting]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "globalActivityLinesPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("set", 2):
            guard let kind = ActivityLineKind(rawValue: try tagged.parts[0].string()),
                let setting = ActivityLineSetting(rawValue: try tagged.parts[1].string())
            else {
                throw TaggedJSON.violation("globalActivityLinesPatch")
            }
            self = .set(kind, setting)
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes `["set", kind, setting]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let kind, let setting): ["set", .string(kind.rawValue), .string(setting.rawValue)]
        }
    }

    /// The values the patch writes, by kind.
    var values: [ActivityLineKind: String?] {
        switch self {
        case .set(let kind, let setting): [kind: setting.rawValue]
        }
    }
}

/// An edit of one room's `app.fabric.activity_lines` (DC 13.3): a conversation's overrides, all the kinds its sheet
/// saves at once (DESIGN 3.8.8.5). A kind mapped to `nil` follows Settings again and leaves the document.
nonisolated package enum RoomActivityLinesPatch: Sendable, Hashable, JSONCodable {
    /// Sets each named kind's override, `nil` removing it; kinds not named stay as they are.
    case set([ActivityLineKind: ActivityLineOverride?])

    /// Decodes `["set", [[kind, override or null], …]]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "roomActivityLinesPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("set", 1):
            var changes: [ActivityLineKind: ActivityLineOverride?] = [:]
            for pair in try tagged.parts[0].elements() {
                let parts = try pair.elements()
                guard parts.count == 2, let kind = ActivityLineKind(rawValue: try parts[0].string()) else {
                    throw TaggedJSON.violation("roomActivityLinesPatch")
                }
                if parts[1].isNull {
                    changes[kind] = .some(nil)
                } else {
                    guard let choice = ActivityLineOverride(rawValue: try parts[1].string()) else {
                        throw TaggedJSON.violation("roomActivityLinesPatch")
                    }
                    changes[kind] = choice
                }
            }
            guard !changes.isEmpty else {
                throw TaggedJSON.violation("roomActivityLinesPatch")
            }
            self = .set(changes)
        default:
            throw tagged.unknown()
        }
    }

    /// Encodes `["set", [[kind, override or null], …]]`, the kinds in `ActivityLineKind`'s order.
    package func jsonValue() -> JSONValue {
        switch self {
        case .set(let changes):
            let pairs: [JSONValue] = ActivityLineKind.allCases.compactMap { kind in
                guard let change = changes[kind] else {
                    return nil
                }
                return [.string(kind.rawValue), change.map { .string($0.rawValue) } ?? .null]
            }
            return ["set", .array(pairs)]
        }
    }

    /// The values the patch writes, by kind (`nil` removes the kind).
    var values: [ActivityLineKind: String?] {
        switch self {
        case .set(let changes): changes.mapValues { $0?.rawValue }
        }
    }
}
