import AppKit
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A message menu open when the room's rules are read gains what they allow (DESIGN.md C65): Delete, Pin and Unpin show
/// only once the rules are known, the rules are a read that may land after the menu opened, and the menu never waits to
/// open. The items it gains come as its last group, in the menu's order, and nothing above them moves; a menu opened
/// with the rules read, or whose rules refuse, gains nothing. Read through the menu's own model (`MessageMenu`,
/// `MessageMenuGrowth`); no menu pops up and AppKit's menu tracking never runs.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageMenuGrowthTests {
    /// The account.
    nonisolated static let me = try! UserId("@me:example.org")
    /// The room's creator.
    nonisolated static let alice = try! UserId("@alice:example.org")

    /// The account's rules in a room version 11 room Alice created, `levels` its power levels' content.
    static func rules(_ levels: String) throws -> RowRoomCapabilities {
        let version = KnownRoomVersion.v11.rules
        let creators = try version.creators(createSender: alice, content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let facts = try version.powerLevels(from: try JSONDocument.parse(Array(levels.utf8)).root, creators: creators)
        return .read(
            RoomCapabilities(
                user: me, powerReading: .known(RoomPowerFacts(rules: version, creators: creators, levels: facts)), membership: .joined,
                encryption: .unencrypted))
    }

    /// Rules under which the account is a moderator: it may redact anyone's message and pin.
    static func moderator() throws -> RowRoomCapabilities {
        try rules(#"{"users":{"@me:example.org":50}}"#)
    }

    /// Rules that refuse the account every redaction and every pin.
    static func refusing() throws -> RowRoomCapabilities {
        try rules(#"{"events":{"m.room.redaction":50,"m.room.pinned_events":50}}"#)
    }

    /// A message `event` by `sender`, the account's own when `sender` is the account.
    static func message(_ event: String, from sender: UserId) throws -> TimelineItem {
        let id = try EventId(event)
        let header = EventHeader(
            event: id, sender: sender, senderLabel: .named(UserText(sender == me ? "Me" : "Alice")), authorship: sender == me ? .own : .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let content = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "launch at noon"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(id)), content: .message(content))
    }

    /// The actions `item` offers under `room`.
    static func actions(of item: TimelineItem, under room: RowRoomCapabilities) -> [TimelineRowAction] {
        TimelineRowAction.available(for: item, capabilities: .member, room: room)
    }

    /// The menu of `item` opened under `room`, and its growth, its items sending to `target`.
    static func open(_ item: TimelineItem, under room: RowRoomCapabilities, target: MenuTarget) throws -> MessageMenuGrowth {
        let offered = actions(of: item, under: room)
        let menu = try #require(MessageMenu.menu(of: offered, target: target, selector: #selector(MenuTarget.act(_:))) { $0 })
        return MessageMenuGrowth(
            item: item.id, menu: menu, offered: offered, rulesRead: room.rulesRead, target: target, selector: #selector(MenuTarget.act(_:))
        ) { $0 }
    }

    /// The menu's rows as they read: a title, or "—" for a separator.
    static func rows(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
    }

    /// The account's own message's menu, opened before the room's rules were read, lacks Delete and Pin; the rules
    /// arrive allowing both, and the open menu adds Pin to conversation and Delete message…, in the menu's order, after
    /// a separator below everything it showed, which stays as it was; the new items act as the menu's own.
    @Test func aMenuOpenWhenTheRulesArriveGainsWhatTheyAllowLastAndInOrder() async throws {
        // Arrange
        let item = try Self.message("$mine:example.org", from: Self.me)
        let target = MenuTarget()
        let growth = try Self.open(item, under: .notRead, target: target)
        let before = Self.rows(growth.menu)

        // Act
        let gained = growth.rulesArrived(offering: Self.actions(of: item, under: try Self.moderator()))
        let after = Self.rows(growth.menu)
        let delete = try #require(growth.menu.items.last)
        _ = (delete.target as? MenuTarget)?.act(delete)

        // Assert
        #expect(!before.contains(L10n.messageMenuDelete()) && !before.contains(L10n.messageMenuPin()))
        #expect(gained == [.pin, .delete])
        #expect(Array(after.prefix(before.count)) == before)
        #expect(Array(after.dropFirst(before.count)) == ["—", L10n.messageMenuPin(), L10n.messageMenuDelete()])
        #expect(delete.identifier == MenuCard.destructive)
        #expect(target.chosen == [.delete])
    }

    /// A moderator's menu on another person's message, opened before the rules were read, gains Delete (the removal a
    /// moderator may make) and Pin as its last group once they arrive.
    @Test func aModeratorsMenuOnAnotherPersonsMessageGainsDeleteWhenTheRulesArrive() async throws {
        // Arrange
        let item = try Self.message("$theirs:example.org", from: Self.alice)
        let growth = try Self.open(item, under: .notRead, target: MenuTarget())
        let before = Self.rows(growth.menu)

        // Act
        let gained = growth.rulesArrived(offering: Self.actions(of: item, under: try Self.moderator()))

        // Assert
        #expect(gained == [.pin, .delete])
        #expect(Array(Self.rows(growth.menu).dropFirst(before.count)) == ["—", L10n.messageMenuPin(), L10n.messageMenuDelete()])
    }

    /// A menu opened once the rules were read shows what they allow and nothing more: here they refuse Delete and Pin.
    /// Rules allowing more reaching it later (a promotion while it shows) add nothing: only a menu opened before the
    /// rules were read grows.
    @Test func aMenuOpenedWithTheRulesReadGainsNothing() async throws {
        // Arrange
        let item = try Self.message("$mine:example.org", from: Self.me)
        let growth = try Self.open(item, under: try Self.refusing(), target: MenuTarget())
        let before = Self.rows(growth.menu)

        // Act
        let gained = growth.rulesArrived(offering: Self.actions(of: item, under: try Self.moderator()))

        // Assert
        #expect(!before.contains(L10n.messageMenuDelete()))
        #expect(gained.isEmpty)
        #expect(Self.rows(growth.menu) == before)
    }

    /// Rules that refuse every redaction and pin arrive while the menu is open: it adds nothing, not even a separator,
    /// and a later arrival adds nothing either.
    @Test func rulesThatRefuseAddNothing() async throws {
        // Arrange
        let item = try Self.message("$mine:example.org", from: Self.me)
        let growth = try Self.open(item, under: .notRead, target: MenuTarget())
        let before = Self.rows(growth.menu)

        // Act
        let refused = growth.rulesArrived(offering: Self.actions(of: item, under: try Self.refusing()))
        let later = growth.rulesArrived(offering: Self.actions(of: item, under: try Self.moderator()))

        // Assert
        #expect(refused.isEmpty && later.isEmpty)
        #expect(Self.rows(growth.menu) == before)
    }

    /// In the timeline: the own message's card opens from the hover bar's More while the room's rules are not read, and
    /// lacks Delete; when the timeline takes the rules, the card's menu ends with Delete message…, everything above it
    /// as it was.
    @Test func theTimelinesOpenCardGainsDeleteWhenTheRoomsRulesAreRead() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!grow:example.org")
        try await store.join(room, name: "Grow", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000)])
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        await window.run { window.timeline.shownRoomCapabilities.rulesRead }
        let read = window.timeline.rowContext
        window.timeline.refreshContext(read.with(room: .notRead))
        let row = try #require(window.rowViews().values.first { $0.item?.id == .item(.event(try EventId("$m1"))) })
        _ = window.timeline.openMessageMenu(of: row, at: NSPoint(x: 120, y: 20))
        let card = try #require(MenuCard.showing(in: window.window))
        let before = Self.rows(card.view.cardMenu)

        // Act
        window.timeline.refreshContext(read)
        let after = Self.rows(card.view.cardMenu)
        card.close(.cancelled)
        window.close()
        await store.release()

        // Assert
        #expect(!before.contains(L10n.messageMenuDelete()))
        #expect(Array(after.prefix(before.count)) == before)
        #expect(after.last == L10n.messageMenuDelete())
    }
}

extension MessageMenuGrowthTests {
    /// A secondary click on the own message opens the More card at the pointer, not the system's menu (H14); the card,
    /// built while the room's rules are not read, ends with Delete message… once the timeline takes the rules.
    @Test func aSecondaryClickOpensTheCardAtThePointerAndItGainsDelete() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!growctx:example.org")
        try await store.join(room, name: "Grow", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$m1", in: room, from: ListsStore.me, body: "mine", at: 1_700_000_101_000)])
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        await window.run { window.timeline.shownRoomCapabilities.rulesRead }
        let read = window.timeline.rowContext
        window.timeline.refreshContext(read.with(room: .notRead))
        let row = try #require(window.rowViews().values.first { $0.item?.id == .item(.event(try EventId("$m1"))) })
        let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))

        // Act
        let systemMenu = row.menu(for: event)
        let card = try #require(MenuCard.showing(in: window.window))
        let frame = card.view.convert(card.view.bounds, to: nil)
        let before = Self.rows(card.view.cardMenu)
        window.timeline.refreshContext(read)
        let after = Self.rows(card.view.cardMenu)
        card.close(.cancelled)
        window.close()
        await store.release()

        // Assert
        #expect(systemMenu == nil)
        #expect(min(abs(frame.minX - point.x), abs(frame.maxX - point.x)) < 2, "card \(frame) for a click at \(point)")
        #expect(!before.contains(L10n.messageMenuDelete()))
        #expect(Array(after.prefix(before.count)) == before)
        #expect(after.last == L10n.messageMenuDelete())
    }
}

/// Where a test menu's items send their action.
@MainActor
final class MenuTarget: NSObject {
    /// The actions chosen, in order.
    private(set) var chosen: [TimelineRowAction] = []

    /// Records the item's action.
    @objc func act(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? TimelineRowAction {
            chosen.append(action)
        }
    }
}

extension TimelineRowContext {
    /// This context with the room's rules `room`.
    func with(room: RowRoomCapabilities) -> TimelineRowContext {
        TimelineRowContext(
            backward: backward, gaps: gaps, freshness: freshness, names: names, locale: locale, capabilities: capabilities, room: room,
            forwarding: forwarding, thread: thread, today: today, intro: intro, liveCall: liveCall, introPresence: introPresence, remedies: remedies)
    }
}
