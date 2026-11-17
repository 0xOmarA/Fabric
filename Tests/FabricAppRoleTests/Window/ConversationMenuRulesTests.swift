import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricUI
import Testing

/// 3.29's one statement of the gated items' rules (CR-W14-24, CR-W14-26), checked over every state its tables name:
/// Jump to Date…'s server and account facts, and the toolbar call item [D26] in each call state, the placing items
/// beside it. The production window reads these rules; `ConversationMenuTests` checks it does.
@MainActor
@Suite
struct ConversationMenuRulesTests {
    /// A peer of the two-member conversation.
    nonisolated static let peer = try! UserId("@alice:fabric.test")

    /// The rules over a member (or `access`) account on a server advertising `versions`, a conversation `conversation`,
    /// the calls `calls` and the connection `connection`.
    static func rules(
        access: AccountAccess = .member, versions: [String] = ["v1.11"], conversation: MenuConversation = .joined(joined()),
        calls: AccountCallActivity = .none, connection: MenuConnection = .online
    ) -> ConversationMenuRules {
        let supported = SupportedVersions(versions: versions)
        return ConversationMenuRules(
            facts: WindowMenuFacts(
                capabilities: AccountCapabilities(access: access, versions: .known(supported)), conversation: conversation, calls: calls,
                connection: connection, registered: { _ in false }))
    }

    /// A joined conversation where a call can be placed unless `placing` says otherwise.
    static func joined(placing: CallPlacing = .placeable(peer: peer), tags: Set<TagName> = []) -> JoinedConversationFacts {
        JoinedConversationFacts(tags: StoredRoomTags(names: tags), placing: placing, alerts: .read(.alerting))
    }

    /// Jump to Date… shows where the server advertises v1.6 or later, never on v1.5 (with or without the unstable
    /// feature, which Fabric does not send), never for a guest, and never over a held conversation.
    @Test func jumpToDateFollowsTheServerAndTheAccount() {
        // Arrange
        let cases: [(String, ConversationMenuRules)] = [
            ("v1.6", Self.rules(versions: ["v1.6"])), ("v1.5", Self.rules(versions: ["v1.5"])),
            ("guest", Self.rules(access: .guest, versions: ["v1.11"])), ("held", Self.rules(conversation: .held)),
            ("none selected on v1.5", Self.rules(versions: ["v1.5"], conversation: .none)),
        ]

        // Act
        let shown = cases.map { name, rules in (name, rules.appearance(of: .action(.jumpToDate)) { _ in .shown }) }

        // Assert
        #expect(shown.map(\.0) == ["v1.6", "v1.5", "guest", "held", "none selected on v1.5"])
        #expect(shown.map(\.1) == [.shown, .absent, .absent, .absent, .absent])
    }

    /// [D26] in each of 3.29's call states: the `video` item with no call (disabled offline), the enabled Join that
    /// answers a call ringing for the user (disabled offline), the enabled Join that shows a call under way even offline
    /// and even where a placing fact has since failed, the disabled `video` item while another conversation's call is
    /// under way, where the user may not answer or where the account cannot send, and nothing over an invite or where the
    /// placing fact fails.
    @Test func callItemFollowsTheCallStates() {
        // Arrange
        let ring = { (answering: Bool, sending: AccountSending, connection: RingConnection) in
            AccountCallActivity.inThisConversation(.ringingForUser(RingResponse(answering: answering, standing: RingStanding(sending: sending, connection: connection))))
        }
        let cases: [ConversationMenuRules] = [
            Self.rules(), Self.rules(connection: .offline), Self.rules(calls: ring(true, .maySend, .online)),
            Self.rules(calls: ring(true, .maySend, .offline), connection: .offline),
            Self.rules(calls: .inThisConversation(.underWay), connection: .offline),
            Self.rules(conversation: .joined(Self.joined(placing: .refused(.notTwoMembers))), calls: .inThisConversation(.underWay)),
            Self.rules(calls: .elsewhere), Self.rules(calls: ring(false, .maySend, .online)), Self.rules(conversation: .invited),
            Self.rules(conversation: .joined(Self.joined(placing: .refused(.belowSendLevel)))), Self.rules(calls: ring(true, .cannotSend, .online)),
        ]

        // Act
        let items = cases.map(\.callItem)

        // Assert
        #expect(
            items == [
                .menu(.enabled), .menu(.disabled), .join(JoinItem(purpose: .answer, enablement: .enabled)),
                .join(JoinItem(purpose: .answer, enablement: .disabled)), .join(JoinItem(purpose: .showCall, enablement: .enabled)),
                .join(JoinItem(purpose: .showCall, enablement: .enabled)), .menu(.disabled), .menu(.disabled), .hidden, .hidden,
                .menu(.disabled),
            ])
    }

    /// The placing items agree with [D26]: drawn where it is the `video` item, enabled exactly when it is enabled, hidden
    /// where it is hidden, and disabled while any call of the account is under way.
    @Test func placingItemsAgreeWithTheToolbar() {
        // Arrange
        let cases: [ConversationMenuRules] = [
            Self.rules(), Self.rules(connection: .offline), Self.rules(calls: .elsewhere), Self.rules(conversation: .invited),
            Self.rules(conversation: .joined(Self.joined(placing: .refused(.belowSendLevel)))),
        ]

        // Act
        let readings = cases.map { rules in
            (rules.appearance(of: .action(.startVideoCall)) { _ in .shown }, rules.isEnabled(.startVideoCall), rules.callItem)
        }

        // Assert
        #expect(readings.map(\.0) == [.shown, .shown, .shown, .absent, .absent])
        #expect(readings.map(\.1) == [true, false, false, false, false])
        #expect(readings.map(\.2) == [.menu(.enabled), .menu(.disabled), .menu(.disabled), .hidden, .hidden])
    }

    /// Pin reads Unpin over a pinned conversation; Move to Low Priority reads Remove from Low Priority over a Low Priority
    /// one; with no joined conversation both read their first title and are disabled.
    @Test func tagItemTitlesFollowTheStoredTags() {
        // Arrange
        let pinned = Self.rules(conversation: .joined(Self.joined(tags: [.favourite])))
        let low = Self.rules(conversation: .joined(Self.joined(tags: [.lowPriority])))
        let none = Self.rules(conversation: .none)

        // Act
        let titles: [[MenuItemAppearance]] = [pinned, low, none].map { rules in
            [rules.appearance(of: .action(.togglePin)) { _ in .shown }, rules.appearance(of: .action(.toggleLowPriority)) { _ in .shown }]
        }

        // Assert
        #expect(titles[0] == [.titled("Unpin"), .titled("Move to Low Priority")])
        #expect(titles[1] == [.titled("Pin"), .titled("Remove from Low Priority")])
        #expect(titles[2] == [.titled("Pin"), .titled("Move to Low Priority")])
        #expect(none.isEnabled(.togglePin) == false)
        #expect(pinned.isEnabled(.toggleLowPriority))
    }
}
