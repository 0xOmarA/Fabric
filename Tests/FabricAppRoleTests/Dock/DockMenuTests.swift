import AppKit
import FabricAppRole
import FabricCore
import Foundation
import Testing
import FabricTestScratchTesting

/// The Dock menu's Not Delivered section, temporary states and VoiceOver announcements.
@MainActor
struct DockMenuTests {
    /// The first account.
    static let personal = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// The second account.
    static let work = try! AccountKey("fedcba9876543210fedcba9876543210")
    /// Its user.
    static let me = try! UserId("@me:example.org")
    /// The second account's user.
    static let ada = try! UserId("@ada:work.example")

    /// Highlights are available in Activity and do not populate the Dock menu, even across accounts.
    @Test func highlightsDoNotCreateADockMenuSection() {
        // Arrange
        let facts = DockMenuFacts(
            accounts: [
                Self.account(Self.personal, Self.me, "Omar", mentions: [Self.conversation(Self.personal, "Book Club", recency: 10)]),
                Self.account(Self.work, Self.ada, "Ada", mentions: [Self.conversation(Self.work, "Design", recency: 20)]),
            ], newMessageEnabled: true)
        // Act
        let titles = Self.titles(Self.menu(facts))

        // Assert
        #expect(titles == ["New Message"])
    }

    /// While a readable account holds an undelivered message the menu starts with the "Not Delivered" header and up to
    /// five conversations with the newest failures first, followed by New Message. Unavailable accounts are omitted.
    @Test func notDeliveredSectionAndTemporaryStatesFollowTheFacts() throws {
        // Arrange
        let failed = (0..<6).map { index in Self.conversation(Self.personal, "Failed \(index)", recency: Int64(index)) }
        let facts = DockMenuFacts(
            accounts: [
                Self.account(Self.personal, Self.me, "Omar", undelivered: failed),
                DockAccount(
                    key: Self.work, user: Self.ada, name: "@ada:work.example", standing: .locked,
                    mentions: [Self.conversation(Self.work, "Secret", recency: 99)], undelivered: [Self.conversation(Self.work, "Hidden", recency: 99)]),
            ], newMessageEnabled: true)
        let unreadable = DockMenuFacts(
            accounts: [
                DockAccount(
                    key: Self.personal, user: Self.me, name: "@me:example.org", standing: .storeUnavailable,
                    mentions: [Self.conversation(Self.personal, "Kept", recency: 1)], undelivered: [])
            ], newMessageEnabled: false)
        let quiet = DockMenuFacts(accounts: [Self.account(Self.personal, Self.me, "Omar")], newMessageEnabled: true)

        // Act
        let menu = Self.menu(facts)
        let single = Self.menu(unreadable)
        let none = Self.menu(quiet)

        // Assert
        #expect(
            Self.titles(menu) == [
                "[Not Delivered]", "Failed 5", "Failed 4", "Failed 3", "Failed 2", "Failed 1", "---", "New Message",
            ])
        #expect(try checked(1, of: menu.items, "the Dock menu").subtitle == "Omar")
        #expect(Self.titles(single) == ["New Message"])
        #expect(try checked(0, of: single.items, "the Dock menu").isEnabled == false)
        #expect(Self.titles(none) == ["New Message"])
    }

    /// Across accounts the Not Delivered section is newest failure first by the Dock read that first showed each
    /// failure, never by the stores' commit numbers: a long-used account's store past commit 90,000 holds five
    /// week-old failures, a newer account's store at commit 500 one that failed since, and that one leads the section
    /// while the older account's oldest leaves it. A new failure in a listed conversation moves it up; an account that
    /// cannot be read for a while keeps its conversations' places for when it can.
    @Test func notDeliveredOrdersFailuresByWhenTheyWereReadAcrossAccounts() {
        // Arrange
        var order = DockFailureOrder()
        let old = (0..<5).reversed().map { index in Self.conversation(Self.personal, "Old \(index)", recency: 90_000 + Int64(index)) }
        let fresh = Self.conversation(Self.work, "Fresh", recency: 500)
        let failedAgain = [Self.conversation(Self.personal, "Old 0", recency: 90_100)] + old.dropLast()
        let unreadable = DockAccount(key: Self.personal, user: Self.me, name: "Omar", standing: .storeUnavailable, mentions: [], undelivered: [])

        // Act
        let first = order.stamp([Self.account(Self.personal, Self.me, "Omar", undelivered: old), Self.account(Self.work, Self.ada, "Ada")])
        let second = order.stamp([
            Self.account(Self.personal, Self.me, "Omar", undelivered: old), Self.account(Self.work, Self.ada, "Ada", undelivered: [fresh]),
        ])
        let third = order.stamp([
            Self.account(Self.personal, Self.me, "Omar", undelivered: failedAgain), Self.account(Self.work, Self.ada, "Ada", undelivered: [fresh]),
        ])
        _ = order.stamp([unreadable, Self.account(Self.work, Self.ada, "Ada", undelivered: [fresh])])
        let readableAgain = order.stamp([
            Self.account(Self.personal, Self.me, "Omar", undelivered: failedAgain), Self.account(Self.work, Self.ada, "Ada", undelivered: [fresh]),
        ])

        // Assert
        #expect(Self.notDelivered(first) == ["Old 4", "Old 3", "Old 2", "Old 1", "Old 0"])
        #expect(Self.notDelivered(second) == ["Fresh", "Old 4", "Old 3", "Old 2", "Old 1"])
        #expect(Self.notDelivered(third) == ["Old 0", "Fresh", "Old 4", "Old 3", "Old 2"])
        #expect(Self.notDelivered(readableAgain) == ["Old 0", "Fresh", "Old 4", "Old 3", "Old 2"])
    }

    /// A store lists its five newest conversations with a failure, so an older one comes back when Try Again sends a
    /// newer one, or when a sixth, newer failure that pushed it out is sent; it stays below the conversations whose
    /// failures are newer (newest failure first). A conversation the last read could not have left out (the store
    /// listed fewer than five) failed since, and leads, though its message was created before a listed one.
    @Test func aConversationBackFromBelowTheFiveStaysBelowNewerFailures() {
        // Arrange
        let six = (1...6).map { index in Self.conversation(Self.personal, "C\(index)", recency: Int64(index * 10)) }
        let read = { (numbers: [Int]) in [Self.account(Self.personal, Self.me, "Omar", undelivered: numbers.map { six[$0 - 1] })] }
        let listed = Self.conversation(Self.personal, "Listed", recency: 50)
        let late = Self.conversation(Self.personal, "Late", recency: 40)
        var sent = DockFailureOrder()
        var pushed = DockFailureOrder()
        var fresh = DockFailureOrder()

        // Act
        _ = sent.stamp(read([6, 5, 4, 3, 2]))
        let afterTryAgain = sent.stamp(read([5, 4, 3, 2, 1]))
        _ = pushed.stamp(read([5, 4, 3, 2, 1]))
        let afterSixth = pushed.stamp(read([6, 5, 4, 3, 2]))
        let afterSixthSent = pushed.stamp(read([5, 4, 3, 2, 1]))
        _ = fresh.stamp([Self.account(Self.personal, Self.me, "Omar", undelivered: [listed])])
        let failedSince = fresh.stamp([Self.account(Self.personal, Self.me, "Omar", undelivered: [listed, late])])

        // Assert
        #expect(Self.notDelivered(afterTryAgain) == ["C5", "C4", "C3", "C2", "C1"])
        #expect(Self.notDelivered(afterSixth) == ["C6", "C5", "C4", "C3", "C2"])
        #expect(Self.notDelivered(afterSixthSent) == ["C5", "C4", "C3", "C2", "C1"])
        #expect(Self.notDelivered(failedSince) == ["Late", "Listed"])
    }

    /// Conversations of several accounts first read together keep their stores' order and take turns: each account's
    /// first, then each account's second, so one account's older conversations never push out another's newest.
    @Test func equalRecenciesTakeEachAccountInTurn() {
        // Arrange
        var order = DockFailureOrder()
        let personal = (0..<3).map { index in Self.conversation(Self.personal, "Mine \(index)", recency: 90_000 - Int64(index)) }
        let work = (0..<3).map { index in Self.conversation(Self.work, "Work \(index)", recency: 500 - Int64(index)) }

        // Act
        let read = order.stamp([
            Self.account(Self.personal, Self.me, "Omar", undelivered: personal), Self.account(Self.work, Self.ada, "Ada", undelivered: work),
        ])

        // Assert
        #expect(Self.notDelivered(read) == ["Mine 0", "Work 0", "Mine 1", "Work 1", "Mine 2"])
    }

    /// VoiceOver announces a failed conversation and its account in a menu covering multiple accounts.
    @Test func dockMenuItemsAreAnnounced() {
        // Arrange
        let undelivered = [Self.conversation(Self.personal, "Family", recency: 1)]
        let personal = Self.account(Self.personal, Self.me, "Personal", undelivered: undelivered)
        let several = DockAccount(key: Self.work, user: Self.ada, name: "Work", standing: .locked, mentions: [], undelivered: [])
        let one = DockMenuFacts(accounts: [personal], newMessageEnabled: false)
        let two = DockMenuFacts(accounts: [personal, several], newMessageEnabled: true)

        // Act
        let single = Self.menu(one).items.filter { !$0.isSeparatorItem }.map(DockMenuAnnouncement.text)
        let multiple = Self.menu(two).items.filter { !$0.isSeparatorItem }.map(DockMenuAnnouncement.text)

        // Assert
        #expect(single == ["Not Delivered", "Family", "New Message, dimmed"])
        #expect(multiple == ["Not Delivered", "Family, Personal", "New Message"])
    }

    /// With no account signed in the Mentions section is absent: New Message alone, disabled.
    @Test func dockMenuWithoutAnAccountHasNoMentionsSection() throws {
        // Arrange
        let facts = DockMenuFacts(accounts: [], newMessageEnabled: false)

        // Act
        let menu = Self.menu(facts)

        // Assert
        #expect(Self.titles(menu) == ["New Message"])
        #expect(try checked(0, of: menu.items, "the Dock menu").isEnabled == false)
    }

    /// The menu of `facts`, with actions that do nothing.
    static func menu(_ facts: DockMenuFacts) -> NSMenu {
        DockMenuBuilder.menu(
            DockMenuContent.entries(facts), actions: DockMenuActions(open: { _, _, _ in }, showMentions: { _ in }, newMessage: {}),
            locale: Locale(identifier: "en_US"))
    }

    /// The titles of the Not Delivered section's conversations in the menu of `accounts`.
    static func notDelivered(_ accounts: [DockAccount]) -> [String] {
        DockMenuContent.entries(DockMenuFacts(accounts: accounts, newMessageEnabled: true)).compactMap { entry in
            guard case .conversation(let conversation, section: .notDelivered, _) = entry else {
                return nil
            }
            return conversation.name
        }
    }

    /// The items' titles, headers in brackets and separators as "---".
    static func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { item in
            if item.isSeparatorItem {
                return "---"
            }
            return item.isSectionHeader ? "[\(item.title)]" : item.title
        }
    }

    /// A readable account.
    static func account(
        _ key: AccountKey, _ user: UserId, _ name: String, mentions: [DockConversation] = [], undelivered: [DockConversation] = []
    ) -> DockAccount {
        DockAccount(key: key, user: user, name: name, standing: .readable, mentions: mentions, undelivered: undelivered)
    }

    /// A conversation named `name` of `account`.
    static func conversation(_ account: AccountKey, _ name: String, recency: Int64) -> DockConversation {
        DockConversation(account: account, room: try! RoomId("!\(name.filter(\.isLetter))\(recency):example.org"), name: name, recency: recency)
    }
}
