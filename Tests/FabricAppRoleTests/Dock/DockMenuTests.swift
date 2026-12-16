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

    /// Identical titles in different accounts still route to the selected failure.
    @Test func choosingAFailedConversationUsesItsAccount() throws {
        // Arrange
        let room = Self.conversation(Self.work, "Plans", recency: 10)
        let facts = DockMenuFacts(accounts: [
            DockAccount(key: Self.personal, name: "Personal", undelivered: [Self.conversation(Self.personal, "Plans", recency: 11)]),
            DockAccount(key: Self.work, name: "Work", undelivered: [room]),
        ], newMessageEnabled: true)
        var opened: [(AccountKey, RoomId)] = []
        let menu = DockMenuBuilder.menu(facts, open: { opened.append(($0, $1)) }, newMessage: {})

        // Act
        let item = try #require(menu.items.first { $0.subtitle == "Work" })
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)

        // Assert
        #expect(opened.count == 1)
        #expect(opened.first?.0 == Self.work && opened.first?.1 == room.room)
    }

    /// While a readable account holds an undelivered message the menu starts with the "Not Delivered" header and up to
    /// five conversations with the newest failures first, followed by New Message. Unavailable accounts are omitted.
    @Test func notDeliveredSectionAndTemporaryStatesFollowTheFacts() throws {
        // Arrange
        let failed = (0..<6).map { index in Self.conversation(Self.personal, "Failed \(index)", recency: Int64(index)) }
        let facts = DockMenuFacts(
            accounts: [
                DockAccount(key: Self.personal, name: "Omar", undelivered: failed),
                DockAccount(
                    key: Self.work, name: "@ada:work.example", standing: .locked,
                    undelivered: [Self.conversation(Self.work, "Hidden", recency: 99)]),
            ], newMessageEnabled: true)
        let unreadable = DockMenuFacts(
            accounts: [
                DockAccount(key: Self.personal, name: "@me:example.org", standing: .storeUnavailable),
            ], newMessageEnabled: false)
        let quiet = DockMenuFacts(accounts: [DockAccount(key: Self.personal, name: "Omar")], newMessageEnabled: true)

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
        let unreadable = DockAccount(key: Self.personal, name: "Omar", standing: .storeUnavailable)

        // Act
        let first = order.stamp([DockAccount(key: Self.personal, name: "Omar", undelivered: old), DockAccount(key: Self.work, name: "Ada")])
        let second = order.stamp([
            DockAccount(key: Self.personal, name: "Omar", undelivered: old), DockAccount(key: Self.work, name: "Ada", undelivered: [fresh]),
        ])
        let third = order.stamp([
            DockAccount(key: Self.personal, name: "Omar", undelivered: failedAgain), DockAccount(key: Self.work, name: "Ada", undelivered: [fresh]),
        ])
        _ = order.stamp([unreadable, DockAccount(key: Self.work, name: "Ada", undelivered: [fresh])])
        let readableAgain = order.stamp([
            DockAccount(key: Self.personal, name: "Omar", undelivered: failedAgain), DockAccount(key: Self.work, name: "Ada", undelivered: [fresh]),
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
        let read = { (numbers: [Int]) in [DockAccount(key: Self.personal, name: "Omar", undelivered: numbers.map { six[$0 - 1] })] }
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
        _ = fresh.stamp([DockAccount(key: Self.personal, name: "Omar", undelivered: [listed])])
        let failedSince = fresh.stamp([DockAccount(key: Self.personal, name: "Omar", undelivered: [listed, late])])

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
            DockAccount(key: Self.personal, name: "Omar", undelivered: personal), DockAccount(key: Self.work, name: "Ada", undelivered: work),
        ])

        // Assert
        #expect(Self.notDelivered(read) == ["Mine 0", "Work 0", "Mine 1", "Work 1", "Mine 2"])
    }

    /// AppKit uses the native title, subtitle and enabled state when announcing these items.
    @Test func dockRowsNameTheirAccountOnlyWhenNeeded() throws {
        // Arrange
        let failed = Self.conversation(Self.personal, "Family", recency: 1)
        let personal = DockAccount(key: Self.personal, name: "Personal", undelivered: [failed])
        let work = DockAccount(key: Self.work, name: "Work", standing: .locked)

        // Act
        let single = Self.menu(DockMenuFacts(accounts: [personal], newMessageEnabled: false))
        let both = Self.menu(DockMenuFacts(accounts: [personal, work], newMessageEnabled: true))

        // Assert
        let title = try #require(single.items.first { $0.title == "Family" })
        #expect(title.subtitle == nil)
        #expect(both.items.first { $0.title == "Family" }?.subtitle == "Personal")
        #expect(single.items.last?.isEnabled == false && both.items.last?.isEnabled == true)
    }

    /// A signed-out menu contains only a disabled New Message.
    @Test func signedOutMenuDisablesNewMessage() throws {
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
        DockMenuBuilder.menu(facts, open: { _, _ in }, newMessage: {})
    }

    /// The titles of the Not Delivered section's conversations in the menu of `accounts`.
    static func notDelivered(_ accounts: [DockAccount]) -> [String] {
        DockMenuFacts(accounts: accounts, newMessageEnabled: true).undelivered.map(\.name)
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

    /// A conversation named `name` of `account`.
    static func conversation(_ account: AccountKey, _ name: String, recency: Int64) -> DockConversation {
        DockConversation(account: account, room: try! RoomId("!\(name.filter(\.isLetter))\(recency):example.org"), name: name, recency: recency)
    }
}
