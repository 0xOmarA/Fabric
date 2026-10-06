package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricPush
package import FabricSync
internal import FabricWork

/// Computes the minimal push-rule edits of a notification setting from the latest server rules (PN 1.12; pure).
///
/// Settings never write catch-all overrides and nothing here changes a rule the user did not choose (N15). Each
/// edit is a DC shared-document edit (read latest, minimal patch, PUT, read back; backbone 4.5, Law 16), so the
/// result is submitted as `SharedDocumentEdit` commands. "Notifications on this Mac" is local only
/// (`LedgerPreferences`), never a push rule.
///
/// | Choice | Push rule edit |
/// |--------|----------------|
/// | Room: all messages | room rule `<room>` with notify and the default sound; the room's mute override removed |
/// | Room: mentions and keywords | room rule `<room>` with no actions; the mute override removed |
/// | Room: mute | override `<room>` matching `room_id`, no actions |
/// | Room: default | the room rule and the mute override removed |
/// | Group rooms: mentions and keywords only | `.m.rule.message` and `.m.rule.encrypted` disabled (enabled to undo) |
/// | Direct chats | `.m.rule.room_one_to_one` and `.m.rule.encrypted_room_one_to_one` enabled or disabled |
/// | Keywords | content rules with the pattern, notify, default sound, highlight |
/// | Calls, invites | `.m.rule.call`, `.m.rule.invite_for_me` enabled or disabled |
/// | Everything off on every device | `.m.rule.master` disabled; Fabric never enables it |
///
/// ```swift
/// let edits = NotificationSettingsEditor.edits(for: .room(room, .mute), rules: latest)
/// ```
package enum NotificationSettingsEditor {
    /// The edits that apply `choice` to `rules`; empty when the rules already say so.
    package static func edits(for choice: NotificationSettingChoice, rules: PushRuleset) -> [SharedDocumentEdit] {
        switch choice {
        case .room(let room, let setting):
            return roomEdits(room, setting, rules: rules)
        case .groupRooms(let setting):
            let state: PushRuleState = setting == .mentionsAndKeywordsOnly ? .disabled : .enabled
            return [".m.rule.message", ".m.rule.encrypted"].compactMap { enable($0, kind: .underride, state, rules: rules) }
        case .directChats(let switched):
            let state: PushRuleState = switched == .on ? .enabled : .disabled
            return [".m.rule.room_one_to_one", ".m.rule.encrypted_room_one_to_one"].compactMap { enable($0, kind: .underride, state, rules: rules) }
        case .calls(let switched):
            return [enable(".m.rule.call", kind: .underride, switched == .on ? .enabled : .disabled, rules: rules)].compactMap { $0 }
        case .invites(let switched):
            return [enable(".m.rule.invite_for_me", kind: .override, switched == .on ? .enabled : .disabled, rules: rules)].compactMap { $0 }
        case .addKeyword(let keyword):
            guard !keyword.isEmpty, !rules.content.contains(where: { $0.ruleId.rawValue == keyword }) else {
                return []
            }
            let body = PushRuleBody(actions: notifyWithSound + [["set_tweak": "highlight"]], conditions: nil, pattern: keyword)
            return [.pushRule(PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID(keyword)), .add(body, .unspecified))]
        case .removeKeyword(let keyword):
            guard rules.content.contains(where: { $0.ruleId.rawValue == keyword }) else {
                return []
            }
            return [.pushRule(PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID(keyword)), .delete)]
        case .disableEverythingOff:
            return [enable(".m.rule.master", kind: .override, .disabled, rules: rules)].compactMap { $0 }
        }
    }

    /// The room's current setting as the rules say it.
    package static func roomSetting(of room: RoomId, rules: PushRuleset) -> RoomNotificationSetting {
        if let mute = rules.override.first(where: { $0.ruleId.rawValue == room.rawValue }), mute.enablement == .enabled, mute.actions.notify == .silent {
            return .mute
        }
        guard let rule = rules.room.first(where: { $0.ruleId.rawValue == room.rawValue }), rule.enablement == .enabled else {
            return .defaultSetting
        }
        return rule.actions.notify == .notify ? .allMessages : .mentionsAndKeywords
    }

    /// Whether every notification is off on every device (`.m.rule.master` enabled).
    package static func everythingOff(_ rules: PushRuleset) -> Bool {
        rules.override.contains { $0.ruleId.rawValue == ".m.rule.master" && $0.enablement == .enabled }
    }

    /// The edits of one room's setting.
    private static func roomEdits(_ room: RoomId, _ setting: RoomNotificationSetting, rules: PushRuleset) -> [SharedDocumentEdit] {
        let roomRule = rules.room.first { $0.ruleId.rawValue == room.rawValue }
        let muteRule = rules.override.first { $0.ruleId.rawValue == room.rawValue }
        let roomTarget = PushRuleTarget(kind: .room, rule: SharedDocumentKey.RuleID(room.rawValue))
        let muteTarget = PushRuleTarget(kind: .override, rule: SharedDocumentKey.RuleID(room.rawValue))
        let removeMute: [SharedDocumentEdit] = muteRule == nil ? [] : [.pushRule(muteTarget, .delete)]
        switch setting {
        case .allMessages, .mentionsAndKeywords:
            let actions = setting == .allMessages ? notifyWithSound : []
            let roomEdit: SharedDocumentEdit =
                roomRule == nil
                ? .pushRule(roomTarget, .add(PushRuleBody(actions: actions, conditions: nil, pattern: nil), .unspecified))
                : .pushRule(roomTarget, .setActions(actions))
            return [roomEdit] + removeMute
        case .mute:
            guard muteRule == nil else {
                return []
            }
            let condition: JSONValue = ["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]
            return [.pushRule(muteTarget, .add(PushRuleBody(actions: [], conditions: [condition], pattern: nil), .unspecified))]
        case .defaultSetting:
            return (roomRule == nil ? [] : [.pushRule(roomTarget, .delete)]) + removeMute
        }
    }

    /// The edit that switches a predefined rule, when it is not already in that state.
    private static func enable(_ id: String, kind: SharedDocumentKey.RuleKind, _ state: PushRuleState, rules: PushRuleset) -> SharedDocumentEdit? {
        let list: [PushRule] =
            switch kind {
            case .override: rules.override
            case .underride: rules.underride
            case .content: rules.content
            case .room: rules.room
            case .sender: rules.sender
            }
        if let rule = list.first(where: { $0.ruleId.rawValue == id }) {
            let current: PushRuleState = rule.enablement == .enabled ? .enabled : .disabled
            guard current != state else {
                return nil
            }
        }
        return .pushRule(PushRuleTarget(kind: kind, rule: SharedDocumentKey.RuleID(id)), .setEnabled(state))
    }

    /// `["notify", {"set_tweak": "sound", "value": "default"}]`.
    private static let notifyWithSound: [JSONValue] = ["notify", ["set_tweak": "sound", "value": "default"]]
}

/// A notification setting the user chooses.
package enum NotificationSettingChoice: Sendable, Equatable {
    /// One room's setting.
    case room(RoomId, RoomNotificationSetting)
    /// What group rooms notify for.
    case groupRooms(GroupRoomsSetting)
    /// Direct chats on or off.
    case directChats(SettingSwitch)
    /// Calls on or off.
    case calls(SettingSwitch)
    /// Invites on or off.
    case invites(SettingSwitch)
    /// A keyword to notify for.
    case addKeyword(String)
    /// A keyword to stop notifying for.
    case removeKeyword(String)
    /// Turn off "everything off on every device" (`.m.rule.master`).
    case disableEverythingOff
}

/// What group rooms notify for.
package enum GroupRoomsSetting: Sendable, Equatable {
    /// Every message (the defaults).
    case everyMessage
    /// Mentions and keywords only.
    case mentionsAndKeywordsOnly
}

/// A switch's position.
package enum SettingSwitch: Sendable, Equatable {
    /// On.
    case on
    /// Off.
    case off
}

/// A room's notification setting (PN 1.12).
package enum RoomNotificationSetting: Sendable, Equatable {
    /// Every message.
    case allMessages
    /// Mentions and keywords only.
    case mentionsAndKeywords
    /// Nothing.
    case mute
    /// The account's defaults.
    case defaultSetting
}
