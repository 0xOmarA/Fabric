import AppKit
import FabricAppRole
import FabricCore
import Foundation
import Testing
import FabricTestScratchTesting

/// The Dock menu as built from its facts (DESIGN.md 3.28.2, 3.28.3): the order of its sections, the accounts' submenu,
/// the Not Delivered section, the temporary states and what VoiceOver reads from each item.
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

    /// One account: the Mentions header, its conversations newest first and at most five, Show All Mentions in the
    /// section above the separator, then New Message; with two accounts Show All Mentions is a submenu of both accounts
    /// in the account menu's order, each with its user ID as subtitle and no checkmark, and each conversation carries
    /// its account's name.
    @Test func dockMenuOrdersMentionsShowAllThenNewMessage() throws {
        // Arrange
        let mentions = (0..<7).map { index in Self.conversation(Self.personal, "Room \(index)", recency: Int64(index)) }
        let one = DockMenuFacts(accounts: [Self.account(Self.personal, Self.me, "Omar", mentions: mentions)], newMessageEnabled: true)
        let two = DockMenuFacts(
            accounts: [
                Self.account(Self.personal, Self.me, "Omar", mentions: [Self.conversation(Self.personal, "Book Club", recency: 10)]),
                Self.account(Self.work, Self.ada, "Ada", mentions: [Self.conversation(Self.work, "Design", recency: 20)]),
            ], newMessageEnabled: true)

        // Act
        let single = Self.menu(one)
        let several = Self.menu(two)

        // Assert
        #expect(
            Self.titles(single) == [
                "[Mentions]", "Room 6", "Room 5", "Room 4", "Room 3", "Room 2", "Show All Mentions", "---", "New Message",
            ])
        #expect(single.items.allSatisfy { $0.image == nil && $0.state == .off })
        #expect(Self.titles(several) == ["[Mentions]", "Design", "Book Club", "Show All Mentions", "---", "New Message"])
        #expect(try checked(1, of: several.items, "the Dock menu").subtitle == "Ada" && checked(2, of: several.items, "the Dock menu").subtitle == "Omar")
        let submenu = try checked(3, of: several.items, "the Dock menu").submenu
        #expect(submenu?.items.map(\.title) == ["Omar", "Ada"])
        #expect(submenu?.items.map(\.subtitle) == ["@me:example.org", "@ada:work.example"])
        #expect(submenu?.items.allSatisfy { $0.state == .off && $0.isEnabled } == true)
    }

    /// While a readable account holds an undelivered message the menu starts with the "Not Delivered" header and up to
    /// five such conversations, newest failure first, then a separator before "Mentions"; with none it is absent. A
    /// locked account and one whose store cannot be read list neither section's conversations, and their Show All
    /// Mentions entry is disabled, not removed, while the others' are unaffected.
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
                "[Not Delivered]", "Failed 5", "Failed 4", "Failed 3", "Failed 2", "Failed 1", "---", "[Mentions]", "Show All Mentions", "---",
                "New Message",
            ])
        #expect(try checked(1, of: menu.items, "the Dock menu").subtitle == "Omar")
        #expect(try checked(8, of: menu.items, "the Dock menu").submenu?.items.map(\.isEnabled) == [true, false])
        #expect(Self.titles(single) == ["[Mentions]", "Show All Mentions", "---", "New Message"])
        #expect(try checked(1, of: single.items, "the Dock menu").isEnabled == false && checked(3, of: single.items, "the Dock menu").isEnabled == false)
        #expect(Self.titles(none) == ["[Mentions]", "Show All Mentions", "---", "New Message"])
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

    /// VoiceOver reads the headers, each conversation's name then its account with several accounts ("Book Club,
    /// Personal"), "Show All Mentions, menu" with several accounts then each account's name, and a disabled entry as
    /// dimmed; with one account no conversation names an account.
    @Test func dockMenuItemsAreAnnounced() {
        // Arrange
        let one = DockMenuFacts(
            accounts: [
                Self.account(
                    Self.personal, Self.me, "Personal", mentions: [Self.conversation(Self.personal, "Book Club", recency: 1)],
                    undelivered: [Self.conversation(Self.personal, "Family", recency: 1)])
            ], newMessageEnabled: false)
        let two = DockMenuFacts(
            accounts: [
                Self.account(Self.personal, Self.me, "Personal", mentions: [Self.conversation(Self.personal, "Book Club", recency: 1)]),
                DockAccount(key: Self.work, user: Self.ada, name: "Work", standing: .locked, mentions: [], undelivered: []),
            ], newMessageEnabled: true)

        // Act
        let single = Self.menu(one).items.filter { !$0.isSeparatorItem }.map(DockMenuAnnouncement.text)
        let severalMenu = Self.menu(two)
        let several = severalMenu.items.filter { !$0.isSeparatorItem }.map(DockMenuAnnouncement.text)
        let accounts = severalMenu.items.first { $0.hasSubmenu }?.submenu?.items.map(DockMenuAnnouncement.text)

        // Assert
        #expect(single == ["Not Delivered", "Family", "Mentions", "Book Club", "Show All Mentions", "New Message, dimmed"])
        #expect(several == ["Mentions", "Book Club, Personal", "Show All Mentions, menu", "New Message"])
        #expect(accounts == ["Personal, @me:example.org", "Work, Locked, dimmed"])
    }

    /// Show All Mentions names each account once (C-222): a display name over its user ID, a nameless account by its ID
    /// alone, and an account that cannot be chosen by its ID over why, Locked or not readable now, dimmed.
    @Test func showAllMentionsNamesEachAccountOnceAndSaysWhyOneIsDimmed() throws {
        // Arrange
        let third = try AccountKey("11111111111111111111111111111111")
        let fourth = try AccountKey("22222222222222222222222222222222")
        let lee = try UserId("@lee:example.org")
        let kim = try UserId("@kim:example.org")
        let facts = DockMenuFacts(
            accounts: [
                Self.account(Self.personal, Self.me, "Personal"),
                Self.account(Self.work, Self.ada, Self.ada.rawValue),
                DockAccount(key: third, user: lee, name: lee.rawValue, standing: .locked, mentions: [], undelivered: []),
                DockAccount(key: fourth, user: kim, name: kim.rawValue, standing: .storeUnavailable, mentions: [], undelivered: []),
            ], newMessageEnabled: true)

        // Act
        let accounts = Self.menu(facts).items.first { $0.hasSubmenu }?.submenu?.items.map(DockMenuAnnouncement.text)

        // Assert
        #expect(accounts == [
            "Personal, @me:example.org", "@ada:work.example", "@lee:example.org, Locked, dimmed",
            "@kim:example.org, Can't be read right now, dimmed",
        ])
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
