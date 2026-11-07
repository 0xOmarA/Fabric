import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import Foundation

/// The user's push rules as another client of the user writes them on the rig's server (PN 1.6.1): the whole
/// `m.push_rules` global account data, which Fabric learns from its sync like any change made elsewhere. The rig's
/// server keeps no rule set of its own and evaluates nothing, so the test holds the rules it wrote here and each
/// `write` replaces the account data with all of them; Fabric fills the predefined rules the set lacks from the
/// spec's defaults (`PushRuleset`), as it does for a server's set.
struct RigPushRules: Sendable {
    /// `override` rules, in order.
    private(set) var override: [JSONValue] = []
    /// `content` rules, in order.
    private(set) var content: [JSONValue] = []
    /// `room` rules, in order.
    private(set) var room: [JSONValue] = []

    /// No rules beyond the spec's defaults.
    init() {}

    /// Adds a content rule that highlights messages containing `keyword`, with the default sound.
    mutating func keyword(_ keyword: String) {
        content.append(
            [
                "rule_id": .string("kw-\(keyword)"), "default": false, "enabled": true, "pattern": .string(keyword),
                "actions": ["notify", ["set_tweak": "highlight"], ["set_tweak": "sound", "value": "default"]],
            ])
    }

    /// Mutes `room`: an override rule matching its ID with no actions, which beats every default rule.
    mutating func mute(_ room: RoomId) {
        override.append(
            [
                "rule_id": .string("mute-\(room.rawValue)"), "default": false, "enabled": true,
                "conditions": [["kind": "event_match", "key": "room_id", "pattern": .string(room.rawValue)]], "actions": [],
            ])
    }

    /// Sets `room` to mentions and keywords only: a room rule without actions, as Element writes it, which ends the
    /// evaluation of every message the override and content rules let through.
    mutating func mentionsAndKeywordsOnly(_ room: RoomId) {
        self.room.append(["rule_id": .string(room.rawValue), "default": false, "enabled": true, "actions": []])
    }

    /// The master rule (`.m.rule.master`) enabled or not, as the spec defines it.
    mutating func master(enabled: Bool) {
        override.insert(["rule_id": ".m.rule.master", "default": true, "enabled": .bool(enabled), "conditions": [], "actions": []], at: 0)
    }

    /// The three rules the spec deprecated in v1.7 (`.m.rule.contains_display_name`, `.m.rule.roomnotif`,
    /// `.m.rule.contains_user_name` of `localpart`), as a server that still serves them writes them, enabled or not.
    mutating func deprecatedDefaults(enabled: Bool, localpart: String) {
        let highlight: JSONValue = ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight"]]
        override.append(
            [
                "rule_id": ".m.rule.contains_display_name", "default": true, "enabled": .bool(enabled),
                "conditions": [["kind": "contains_display_name"]], "actions": highlight,
            ])
        override.append(
            [
                "rule_id": ".m.rule.roomnotif", "default": true, "enabled": .bool(enabled),
                "conditions": [
                    ["kind": "event_match", "key": "content.body", "pattern": "@room"], ["kind": "sender_notification_permission", "key": "room"],
                ],
                "actions": ["notify", ["set_tweak": "highlight"]],
            ])
        content.append(
            [
                "rule_id": ".m.rule.contains_user_name", "default": true, "enabled": .bool(enabled), "pattern": .string(localpart),
                "actions": highlight,
            ])
    }

    /// Adds `rule` to the content rules as given, however malformed (a content rule without `pattern`, which a
    /// server's validation would refuse and a hostile one serves).
    mutating func content(raw rule: JSONValue) {
        content.append(rule)
    }

    /// The `m.push_rules` content of every rule so far.
    var accountData: JSONValue {
        [
            "global": [
                "override": .array(override), "content": .array(content), "room": .array(room), "sender": [], "underride": [],
            ]
        ]
    }

    /// Writes every rule so far as `account`'s `m.push_rules` at `server`.
    func write(for account: ModelAccount, on server: MemoryHomeserver) async throws {
        try await RigClient(server: server, account: account).call(
            .put, "user/\(RigPath.segment(account.userId.rawValue))/account_data/m.push_rules", body: accountData)
    }
}

extension HostRig {
    /// Signs `user`, registered at the server already, in as an account of the root through `host` (`provision`):
    /// what the server holds for the user before the sign-in (push rules) is part of the account's first sync.
    func signIn(_ user: ModelAccount, through host: RigHost) async throws -> RigAccount {
        let result = try await host.command(
            "provision",
            [
                "user": .string(user.userId.rawValue), "device": .string(user.deviceId.rawValue),
                "accessToken": .string(user.accessToken.revealForAuthorizationHeader()), "homeserver": .string(Self.homeserver),
            ])
        return RigAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
    }
}
