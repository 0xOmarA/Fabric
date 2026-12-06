package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricWork

/// Settings' choices of activity lines for one account (DESIGN 3.8.8.3, 3.8.8.6): the account's global
/// `app.fabric.activity_lines` with its pending edits applied, as this Mac will see it once they land.
///
/// ```swift
/// let settings = try ActivityLineChoices.settings(in: snapshot)
/// settings.setting(of: .joinsAndLeaves)            // .show unless the account hides joins
/// ```
nonisolated package struct ActivityLineSettings: Sendable, Hashable {
    /// Each kind's standard choice: the account has no document, or one this build cannot read.
    package static let standard = ActivityLineSettings(stated: [:], origin: .readable)

    /// The kinds the account hides.
    package let hidden: Set<ActivityLineKind>
    /// Whether this build may change the document.
    package let origin: ActivityLinesOrigin

    /// Settings hiding `hidden`, read from a document of `origin`.
    package init(hidden: Set<ActivityLineKind>, origin: ActivityLinesOrigin) {
        self.hidden = hidden
        self.origin = origin
    }

    /// Settings from the choices a document of `origin` states, a kind it leaves out taking its standard choice.
    package init(stated: [ActivityLineKind: ActivityLineSetting], origin: ActivityLinesOrigin) {
        self.init(hidden: Set(ActivityLineKind.allCases.filter { (stated[$0] ?? $0.standardSetting) == .hide }), origin: origin)
    }

    /// Settings' choice for `kind`.
    package func setting(of kind: ActivityLineKind) -> ActivityLineSetting {
        hidden.contains(kind) ? .hide : .show
    }
}

/// One conversation's overrides of Settings (DESIGN 3.8.8.3): the room's `app.fabric.activity_lines` with its pending
/// edits applied.
nonisolated package struct ConversationActivityLines: Sendable, Hashable {
    /// No override: every kind follows Settings.
    package static let sameAsSettings = ConversationActivityLines(overrides: [:], origin: .readable)

    /// The overrides by kind; a kind absent follows Settings.
    package let overrides: [ActivityLineKind: ActivityLineOverride]
    /// Whether this build may change the document.
    package let origin: ActivityLinesOrigin

    /// Overrides read from a document of `origin`.
    package init(overrides: [ActivityLineKind: ActivityLineOverride], origin: ActivityLinesOrigin) {
        self.overrides = overrides
        self.origin = origin
    }

    /// Whether `kind`'s lines show in the conversation under `settings`: its override when it has one, otherwise
    /// Settings' choice, so a conversation that overrides nothing follows a later change of Settings.
    package func shows(_ kind: ActivityLineKind, under settings: ActivityLineSettings) -> Bool {
        switch overrides[kind] {
        case .alwaysShow?: true
        case .alwaysHide?: false
        case nil: settings.setting(of: kind) == .show
        }
    }
}

/// Which kinds of activity line one conversation's message list hides (DESIGN 3.8.8.3, 3.8.8.7): the value the list's
/// parameters carry, worked out by the session from Settings' choices and the conversation's overrides and worked out
/// again when the account's data changes. A line is hidden exactly when its kind (`ActivityLineKind.of`) is in `hidden`;
/// a line that kind names no kind for is never hidden (DESIGN 3.8.8.2).
///
/// ```swift
/// let visibility = ActivityLineVisibility(settings: settings, conversation: conversation)
/// visibility.hidden.contains(.joinsAndLeaves)   // true where joins are hidden here
/// ```
nonisolated package struct ActivityLineVisibility: Sendable, Hashable {
    /// Every kind shown: the default, and what a conversation shows while nothing was chosen.
    package static let everything = ActivityLineVisibility(hidden: [])

    /// The kinds the conversation hides.
    package let hidden: Set<ActivityLineKind>

    /// A visibility hiding `hidden`.
    package init(hidden: Set<ActivityLineKind>) {
        self.hidden = hidden
    }

    /// The visibility of a conversation with `conversation`'s overrides under `settings`.
    package init(settings: ActivityLineSettings, conversation: ConversationActivityLines) {
        hidden = Set(ActivityLineKind.allCases.filter { !conversation.shows($0, under: settings) })
    }
}

/// Whether this build can change a stored `app.fabric.activity_lines` (DESIGN 3.8.8.6).
nonisolated package enum ActivityLinesOrigin: Sendable, Hashable {
    /// Absent, or a version this build writes: its rows can be changed.
    case readable
    /// A newer build's version: read as absent and never written, its rows read-only.
    case newerVersion
}

/// Reads the account's activity line choices from the store, pending edits included (DC 13.2's overlay).
nonisolated package enum ActivityLineChoices {
    /// Settings' choices.
    package static func settings<Store: SharedDocumentReading & RoomStateQuerying & ~Copyable>(in store: borrowing Store)
        throws(StoreFailure) -> ActivityLineSettings
    {
        let synced = try document(try store.query(AccountDocumentQuery.global, ActivityLinesDocument.type).first)
        let document = try SharedDocumentPending.overlaid(try key(of: nil), synced: synced, in: store)
        let read = values(of: document, as: ActivityLineSetting.self)
        return ActivityLineSettings(stated: read.values, origin: read.origin)
    }

    /// The commit that last stored the account's global document as sync delivered it; nil while none is stored. A
    /// change made after a commit is the server's answer to it once a later commit stored the document.
    package static func settingsStored<Store: RoomStateQuerying & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> Int64? {
        try store.query(ActivityLinesStoredQuery.global, ActivityLinesDocument.type).first
    }

    /// `room`'s overrides.
    package static func conversation<Store: SharedDocumentReading & RoomStateQuerying & ~Copyable>(_ room: RoomId, in store: borrowing Store)
        throws(StoreFailure) -> ConversationActivityLines
    {
        let synced: LatestDocument
        switch try store.lookup(room) {
        case .interned(let nid):
            synced = try document(try store.query(RoomAccountDataQuery.content, Parameters(nid, ActivityLinesDocument.type)).first)
        case .notInterned: synced = .absent
        }
        let document = try SharedDocumentPending.overlaid(try key(of: room), synced: synced, in: store)
        let read = values(of: document, as: ActivityLineOverride.self)
        return ConversationActivityLines(overrides: read.values, origin: read.origin)
    }

    /// Every conversation that has choices, stored or pending, with them; a conversation absent follows Settings.
    package static func everyConversation<Store: SharedDocumentReading & RoomStateQuerying & ~Copyable>(in store: borrowing Store)
        throws(StoreFailure) -> [RoomId: ConversationActivityLines]
    {
        var rooms = Set(try store.query(ActivityLinesRoomsQuery.stored, ActivityLinesDocument.type).compactMap { try? RoomId($0) })
        for key in try SharedDocumentPending.liveDocuments(in: store) {
            if case .roomAccountData(let room, let type) = key, type.rawValue == ActivityLinesDocument.type {
                rooms.insert(room)
            }
        }
        var choices: [RoomId: ConversationActivityLines] = [:]
        for room in rooms {
            let read = try conversation(room, in: store)
            if !read.overrides.isEmpty || read.origin != .readable {
                choices[room] = read
            }
        }
        return choices
    }

    /// The values a document states, by kind, and whether this build may change it. A newer version reads as absent;
    /// a `v` or `kinds` this build cannot decode, and a value it does not know, read as the default.
    package static func values<Value: RawRepresentable<String>>(of document: LatestDocument, as _: Value.Type)
        -> (values: [ActivityLineKind: Value], origin: ActivityLinesOrigin)
    {
        let object = document.object
        switch ActivityLinesRule.version(of: object) {
        case .newer: return ([:], .newerVersion)
        case .undecodable: return ([:], .readable)
        case .readable: break
        }
        guard case .present(let kinds) = ActivityLinesRule.kinds(of: object) else {
            return ([:], .readable)
        }
        var values: [ActivityLineKind: Value] = [:]
        for kind in ActivityLineKind.allCases {
            if case .present(let text) = kinds.stringMember(JSONKey(kind.rawValue)), let value = Value(rawValue: text) {
                values[kind] = value
            }
        }
        return (values, .readable)
    }

    /// The stored document; content that is not an object reads as absent.
    static func document(_ bytes: [UInt8]?) throws(StoreFailure) -> LatestDocument {
        guard let bytes else {
            return .absent
        }
        guard let root = try? JSONDocument.parse(bytes).root, let object = try? JSONObject(json: root) else {
            return .absent
        }
        return .present(object)
    }

    /// The document key: the account's global one, or `room`'s.
    static func key(of room: RoomId?) throws(StoreFailure) -> SharedDocumentKey {
        let type: EventType
        do {
            type = try EventType(ActivityLinesDocument.type)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "app.fabric.activity_lines is not an event type"))
        }
        return room.map { .roomAccountData($0, type) } ?? .globalAccountData(type)
    }
}

/// The commit that last wrote a global account-data document of one type.
private enum ActivityLinesStoredQuery: StoreQuery {
    /// By type.
    case global

    /// The type.
    typealias Bindings = String
    /// The commit.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT updated_commit FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The rooms whose activity line document is stored.
private enum ActivityLinesRoomsQuery: StoreQuery {
    /// By type.
    case stored

    /// The type.
    typealias Bindings = String
    /// The room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM account_data AS a JOIN room_ref AS r ON r.room_nid = a.room_nid WHERE a.scope = 2 AND a.type = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

extension ActivityLineVisibility {
    /// What Show Joins and Leaves turned off left out before activity lines (3.8.2): joins, leaves, invitations and
    /// profile changes. The conversation's switch maps onto this until the choices replace it.
    package static let joinsAndLeavesOff = ActivityLineVisibility(hidden: [.joinsAndLeaves, .profileChanges])
}
