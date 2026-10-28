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
/// | Keyword added | a content rule with the keyword as its pattern, notify, default sound, highlight; its ID is the keyword when the spec allows it, else derived; an existing rule of that pattern is re-enabled or made to notify instead |
/// | Keyword removed | every content rule of that pattern deleted, whatever its ID |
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
            return addKeywordEdits(keyword, rules: rules)
        case .removeKeyword(let keyword):
            return rules.content.filter { rule in keywordPattern(of: rule).map { sameKeyword($0, keyword) } ?? false }
                .map { .pushRule(PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID($0.ruleId.rawValue)), .delete) }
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

    /// The keywords the account notifies for: the patterns of its own (non-dot) content rules that are enabled and
    /// notify, once each case-insensitively (the spec matches patterns case-insensitively), in rule order. Patterns, not
    /// rule IDs, so a rule another client stored under a derived ID shows its text.
    package static func keywords(of rules: PushRuleset) -> [String] {
        var seen = Set<String>()
        return rules.content.filter { $0.enablement == .enabled && $0.actions.notify == .notify }.compactMap(keywordPattern(of:))
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// The rule ID a new keyword rule takes: the keyword itself when the spec allows it as a user rule ID and no content
    /// rule has it (as other clients do, so their lists agree), else the unpadded URL-safe base64 of its UTF-8 bytes
    /// (the spec's own examples of content rule IDs), with `-2`, `-3` and so on appended while that ID is taken.
    static func keywordRuleId(for keyword: String, taken: Set<String>) -> SharedDocumentKey.RuleID {
        if SharedDocumentKey.RuleID.isUserDefinable(keyword), !taken.contains(keyword) {
            return SharedDocumentKey.RuleID(keyword)
        }
        let base = unpaddedBase64URL(Array(keyword.utf8))
        let free = (1...(taken.count &+ 1)).lazy.map { $0 == 1 ? base : "\(base)-\($0)" }.first { !taken.contains($0) }
        return SharedDocumentKey.RuleID(free ?? base)
    }

    /// The edits that make `keyword` notify. A content rule with the same pattern (case-insensitively, under any ID) is
    /// reused: nothing when it already notifies, otherwise its actions set and it is enabled, so the list never holds a
    /// keyword twice. Otherwise one content rule is added whose pattern is the keyword unchanged: Matrix globs have no
    /// escape, so `*` and `?` in it stay wildcards (PN 1.12).
    private static func addKeywordEdits(_ keyword: String, rules: PushRuleset) -> [SharedDocumentEdit] {
        guard !keyword.isEmpty else {
            return []
        }
        let same = rules.content.filter { rule in keywordPattern(of: rule).map { sameKeyword($0, keyword) } ?? false }
        guard let existing = same.first else {
            let id = keywordRuleId(for: keyword, taken: Set(rules.content.map(\.ruleId.rawValue)))
            let body = PushRuleBody(actions: keywordActions, conditions: nil, pattern: keyword)
            return [.pushRule(PushRuleTarget(kind: .content, rule: id), .add(body, .unspecified))]
        }
        guard !same.contains(where: { $0.enablement == .enabled && $0.actions.notify == .notify }) else {
            return []
        }
        let target = PushRuleTarget(kind: .content, rule: SharedDocumentKey.RuleID(existing.ruleId.rawValue))
        let actions: [SharedDocumentEdit] = existing.actions.notify == .notify ? [] : [.pushRule(target, .setActions(keywordActions))]
        let enabling: [SharedDocumentEdit] = existing.enablement == .enabled ? [] : [.pushRule(target, .setEnabled(.enabled))]
        return actions + enabling
    }

    /// The pattern of a user-defined content rule (one whose ID does not start with a dot); `nil` for a server-default
    /// rule or one without a pattern.
    private static func keywordPattern(of rule: PushRule) -> String? {
        guard !rule.ruleId.rawValue.hasPrefix("."), rule.conditions.count == 1, case .eventMatch(let key, let pattern)? = rule.conditions.first,
            key.isContentBody
        else {
            return nil
        }
        return pattern.source
    }

    /// Whether two keywords are the same to the spec's case-insensitive matching.
    private static func sameKeyword(_ pattern: String, _ keyword: String) -> Bool {
        pattern.lowercased() == keyword.lowercased()
    }

    /// Unpadded URL-safe base64 (spec appendices): only `A`-`Z`, `a`-`z`, `0`-`9`, `-` and `_`, so never a dot, slash or
    /// backslash.
    private static func unpaddedBase64URL(_ bytes: [UInt8]) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)
        let characters = stride(from: 0, to: bytes.count, by: 3).flatMap { start -> [UInt8] in
            let chunk = bytes[start..<min(start &+ 3, bytes.count)]
            let value = chunk.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (16 &- 8 &* UInt32($1.offset)) }
            return (0..<(chunk.count &+ 1)).map { alphabet[Int((value >> (18 &- 6 &* UInt32($0))) & 0x3F)] }
        }
        return String(decoding: characters, as: UTF8.self)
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

    /// A keyword's actions: notify with the default sound, highlighted.
    private static let keywordActions: [JSONValue] = notifyWithSound + [["set_tweak": "highlight"]]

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
