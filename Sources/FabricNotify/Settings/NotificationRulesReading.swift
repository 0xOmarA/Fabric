package import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
package import FabricStore
package import FabricSync

/// The account's push rules as the notification pane and the quit sheet read them (ES 1.8.11, PN 1.10.4, 1.12): the
/// same reading as the ledger's (`AccountPushFacts`), from a reader snapshot instead of the ledger's transaction, so the
/// pane shows the rules the ledger decides with: the spec defaults while `m.push_rules` is absent or undecodable.
///
/// ```swift
/// let summary = try NotificationRulesReading.summary(of: me, in: snapshot)
/// let state = try NotificationRulesReading.room(room, of: me, in: snapshot)   // state.alertsHidden
/// let edits = try NotificationRulesReading.edits(for: .calls(.off), of: me, in: snapshot)
/// ```
package enum NotificationRulesReading {
    /// What the rules of `account`'s user say, as the notification pane shows it.
    package static func summary(of account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> NotificationRuleSummary {
        let rules = try rules(of: account, in: snapshot)
        var seen = Set<RoomId>()
        let rooms = (rules.room + rules.override).compactMap { try? RoomId($0.ruleId.rawValue) }.filter { seen.insert($0).inserted }
        return NotificationRuleSummary(
            groupRooms: enabled(".m.rule.message", in: rules.underride) ? .everyMessage : .mentionsAndKeywordsOnly,
            directChats: enabled(".m.rule.room_one_to_one", in: rules.underride) ? .on : .off,
            calls: enabled(".m.rule.call", in: rules.underride) ? .on : .off,
            invites: enabled(".m.rule.invite_for_me", in: rules.override) ? .on : .off,
            keywords: NotificationSettingsEditor.keywords(of: rules),
            rooms: rooms.compactMap { room in
                let setting = NotificationSettingsEditor.roomSetting(of: room, rules: rules)
                return setting == .defaultSetting ? nil : RoomNotificationRule(room: room, setting: setting)
            },
            everythingOff: NotificationSettingsEditor.everythingOff(rules))
    }

    /// One room's notification state (PN 1.12, DESIGN 3.4 and 3.13): its own setting, which the room and override rules
    /// say for any room, one without a rule included, and the level the account's defaults give it, so the window can
    /// show and change Hide Alerts and Notify for Every Message for every conversation. Reads the store only.
    ///
    /// The default level is what push evaluation of a plain message in the room reaches among the default underrides
    /// (`defaultLevel(of:rules:)`). A room whose joined count is not known is read as a group, as
    /// `room_member_count == 2` does not hold until the count is known, and a room whose encryption is not known yet as
    /// unencrypted.
    package static func room(_ room: RoomId, of account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RoomNotificationState
    {
        let rules = try rules(of: account, in: snapshot)
        let envelope: MessageEnvelope =
            switch try RoomFacts(account: account).encryption(of: room, in: snapshot) {
            case .encrypted: .encrypted
            case .unencrypted, .unknown: .clear
            }
        let shape = RoomShape(size: try joinedCount(of: room, in: snapshot) == .known(2) ? .twoMembers : .other, envelope: envelope)
        return RoomNotificationState(
            room: room, setting: NotificationSettingsEditor.roomSetting(of: room, rules: rules), defaultLevel: defaultLevel(of: shape, rules: rules))
    }

    /// The inputs whose commits can change a room's notification state: push rules (its setting and the defaults),
    /// membership (the joined count) and room state (encryption). A window surface subscribes to these on its feed and
    /// reads `room(_:of:in:)` again when `touches(_:room:)` says a commit concerns the room.
    package static let roomInterest: Set<InputKind> = [.pushRules, .membership, .roomState]

    /// Whether `changes` can change `room`'s notification state: a mark of `roomInterest` inside the room or at account
    /// scope (push rules are account-wide; another process's coarse record marks every kind there).
    package static func touches(_ changes: DirtySet, room: RoomId) -> Bool {
        !changes.restricted(to: roomInterest, .room(room)).isEmpty || roomInterest.contains { changes.scopes(of: $0).contains(.account) }
    }

    /// The level the account's default underrides give a plain message in a room of `shape`, as push evaluation reaches
    /// it (spec push rules, PN 1.6.2): the underrides in the account's order, disabled ones skipped (a disabled rule
    /// never matches), and the first enabled default whose shape matches decides, every message when it notifies and
    /// mentions and keywords only when it does not. A rule the ruleset lacks is never reached, and when no default
    /// matches the message does not notify. So with the one-to-one rules off (Direct chats off), a two-member room's
    /// messages still reach `.m.rule.message` or `.m.rule.encrypted`.
    static func defaultLevel(of shape: RoomShape, rules: PushRuleset) -> RoomDefaultLevel {
        guard let rule = rules.underride.first(where: { $0.enablement == .enabled && matchesMessages(of: shape, rule: $0) }) else {
            return .mentionsAndKeywordsOnly
        }
        return rule.actions.notify == .notify ? .everyMessage : .mentionsAndKeywordsOnly
    }

    /// Whether the default underride `rule` matches a plain message in a room of `shape`, by the conditions the spec
    /// fixes for its ID (clients change only a predefined rule's actions and enablement): the one-to-one rules need
    /// `room_member_count == 2`, and `m.room.encrypted` or `m.room.message` picks the encrypted or the clear rule.
    /// `.m.rule.call` (`m.call.invite`) and any rule that is not a default underride do not decide a room's level;
    /// user-defined underrides are left out because their conditions need the event itself, and Fabric writes none.
    private static func matchesMessages(of shape: RoomShape, rule: PushRule) -> Bool {
        switch rule.ruleId.rawValue {
        case ".m.rule.encrypted_room_one_to_one": shape.size == .twoMembers && shape.envelope == .encrypted
        case ".m.rule.room_one_to_one": shape.size == .twoMembers && shape.envelope == .clear
        case ".m.rule.encrypted": shape.envelope == .encrypted
        case ".m.rule.message": shape.envelope == .clear
        default: false
        }
    }

    /// The room's joined member count, read as the ledger reads it (`RoomPushFacts.joinedCount`); a room the store never
    /// saw is not known.
    private static func joinedCount(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Knowledge<Int> {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return .unknown(.notYetLoaded)
        }
        let coverage: Completeness =
            switch try RoomMetaStore.presence(of: nid, in: snapshot) {
            case .known(let meta): meta.memberCoverage
            case .unseen: .partial(.notYetLoaded)
            }
        return try RoomPushFacts.joinedCount(room: nid, coverage: coverage, in: snapshot)
    }

    /// The minimal push-rule edits that apply `choice` to the stored rules of `account`'s user.
    package static func edits(for choice: NotificationSettingChoice, of account: UserId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [SharedDocumentEdit]
    {
        NotificationSettingsEditor.edits(for: choice, rules: try rules(of: account, in: snapshot))
    }

    /// `room`'s notification setting as `account`'s stored push rules say it (Conversation › Hide Alerts, DESIGN.md 3.29).
    package static func roomSetting(of room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> RoomNotificationSetting
    {
        NotificationSettingsEditor.roomSetting(of: room, rules: try rules(of: account, in: snapshot))
    }

    /// Which of `rooms` read Hide Alerts on (`RoomNotificationState.alertsHidden`) under `account`'s stored push rules,
    /// the rules read once for them all: the room list's muted rows (DESIGN.md 3.4.4) in the list's own snapshot.
    package static func roomsWithAlertsHidden(_ rooms: [RoomId], account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> Set<RoomId>
    {
        let rules = try rules(of: account, in: snapshot)
        return Set(
            rooms.filter { room in
                RoomNotificationState(room: room, setting: NotificationSettingsEditor.roomSetting(of: room, rules: rules), defaultLevel: .everyMessage)
                    .alertsHidden
            })
    }

    /// The push rules of `account`'s user in `snapshot`.
    static func rules(of account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PushRuleset {
        try snapshot.query(GlobalAccountDataQuery.ofType, "m.push_rules").first
            .flatMap { bytes in
                (try? RawJSON(bytes: bytes).document().root).flatMap { try? EventContentView($0) }
                    .flatMap { try? PushRulesetDefinition.global(of: $0) }
            }
            .map { PushRuleset($0, ownUserId: account) } ?? PushRuleset.specDefaults(for: account)
    }

    /// Whether the rule `id` of `rules` is enabled; a predefined rule the server never sent is enabled, as the spec's
    /// defaults are.
    private static func enabled(_ id: String, in rules: [PushRule]) -> Bool {
        rules.first { $0.ruleId.rawValue == id }.map { $0.enablement == .enabled } ?? true
    }
}

/// What the account's push rules say, in the notification pane's terms.
package struct NotificationRuleSummary: Sendable, Equatable {
    /// What group rooms notify for.
    package let groupRooms: GroupRoomsSetting
    /// Direct chats.
    package let directChats: SettingSwitch
    /// Calls.
    package let calls: SettingSwitch
    /// Invites.
    package let invites: SettingSwitch
    /// The keywords the account notifies for: the patterns of its own content rules that are enabled and notify, once
    /// each (case-insensitively), in rule order.
    package let keywords: [String]
    /// The rooms with a setting of their own, in rule order.
    package let rooms: [RoomNotificationRule]
    /// Whether every notification is off on every device (`.m.rule.master` enabled).
    package let everythingOff: Bool
}

/// One room's notification state, as the window's Hide Alerts, Notify for Every Message and muted marks read it (PN 1.12,
/// DESIGN 3.4, 3.13).
package struct RoomNotificationState: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its own setting from the room and override rules; `.defaultSetting` when it has none.
    package let setting: RoomNotificationSetting
    /// What the account's default underrides give the room's messages; Notify for Every Message is offered only where
    /// this is mentions and keywords only (DESIGN 3.13).
    package let defaultLevel: RoomDefaultLevel

    /// A state of its parts.
    package init(room: RoomId, setting: RoomNotificationSetting, defaultLevel: RoomDefaultLevel) {
        self.room = room
        self.setting = setting
        self.defaultLevel = defaultLevel
    }

    /// Whether Hide Alerts reads on: the mute override, or the room rule without `notify` that Hide Alerts writes while
    /// "Notify me when my name is mentioned" is on. Both stay hidden whatever that setting says later (DESIGN 3.13: a
    /// rule stays as it was written).
    package var alertsHidden: Bool {
        switch setting {
        case .mute, .mentionsAndKeywords: true
        case .allMessages, .defaultSetting: false
        }
    }
}

/// What a room's messages notify for under the account's default rules.
package enum RoomDefaultLevel: Sendable, Equatable {
    /// Every message.
    case everyMessage
    /// Only mentions and keywords: the first enabled default underride that matches the room's messages does not
    /// notify, or none matches.
    case mentionsAndKeywordsOnly
}

/// Which of the spec's default underrides applies to a room's messages.
struct RoomShape: Sendable, Equatable {
    /// Two members (the one-to-one underrides, `room_member_count == 2`) or any other or unknown count.
    let size: RoomSize
    /// How the room's messages arrive, which picks the encrypted or the clear underride.
    let envelope: MessageEnvelope
}

/// How a room's messages arrive.
enum MessageEnvelope: Sendable, Equatable {
    /// As `m.room.encrypted` (an encrypted room).
    case encrypted
    /// In the clear (an unencrypted room, or one whose encryption is not known yet).
    case clear
}

/// One room with a notification setting of its own.
package struct RoomNotificationRule: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its setting.
    package let setting: RoomNotificationSetting
}
