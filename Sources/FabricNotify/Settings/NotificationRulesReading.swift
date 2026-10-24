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
            keywords: rules.content.map(\.ruleId.rawValue).filter { !$0.hasPrefix(".") },
            rooms: rooms.compactMap { room in
                let setting = NotificationSettingsEditor.roomSetting(of: room, rules: rules)
                return setting == .defaultSetting ? nil : RoomNotificationRule(room: room, setting: setting)
            },
            everythingOff: NotificationSettingsEditor.everythingOff(rules))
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
    /// The keywords the account notifies for.
    package let keywords: [String]
    /// The rooms with a setting of their own, in rule order.
    package let rooms: [RoomNotificationRule]
    /// Whether every notification is off on every device (`.m.rule.master` enabled).
    package let everythingOff: Bool
}

/// One room with a notification setting of its own.
package struct RoomNotificationRule: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its setting.
    package let setting: RoomNotificationSetting
}
