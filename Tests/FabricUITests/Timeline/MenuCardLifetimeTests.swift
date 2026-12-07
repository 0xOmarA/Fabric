import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A message's menu card lives no longer than what it was opened on (lifetimes audit L1): the card the thread card's ⋯
/// opens (`openMessageMenuCard`) closes when its timeline is hidden, and a card closes when its message leaves the
/// transcript; an item kept from a card whose timeline then showed another room acts on nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MenuCardLifetimeTests {
    /// The room.
    static let room = try! RoomId("!lifetime:example.org")
    /// The room shown next.
    static let next = try! RoomId("!next:example.org")

    /// A window showing Alice's two messages, the first's menu card open; the card and the first message's row.
    static func scene() async throws -> (store: ListsStore, window: TimelineWindow, card: MenuCard, first: TimelineRowID) {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Lifetime", members: [ListsStore.alice])
        try await store.join(next, name: "Next", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$elsewhere", in: next, from: ListsStore.alice, body: "elsewhere", at: 1_700_000_050_000)])
        try await store.sync([
            ListsMessage("$one", in: room, from: ListsStore.alice, body: "one", at: 1_700_000_100_000),
            ListsMessage("$two", in: room, from: ListsStore.alice, body: "two", at: 1_700_000_200_000),
        ])
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused && HoverBarCells.sendPermission(window.timeline.rowContext) == .allowed }
        let first = TimelineRowID.item(.event(try EventId("$one")))
        let anchor = try #require(window.timeline.shownRowView(of: first))
        #expect(window.timeline.openMessageMenuCard(of: first, from: anchor))
        let card = try #require(MenuCard.showing(in: window.window))
        return (store, window, card, first)
    }

    /// The card closes when its timeline stops showing (the thread card closing, the conversation hidden), and Reply kept
    /// from it and chosen once another room shows performs nothing, on either room.
    @Test func aCardClosesWithItsTimelineAndItsItemsActOnNothingAfter() async throws {
        // Arrange
        let scene = try await Self.scene()
        let menu = scene.card.view.cardMenu
        let reply = try #require(menu.items.firstIndex { $0.title == TimelineRowAction.reply.title }, "no Reply in \(menu.items.map(\.title))")

        // Act
        scene.window.timeline.hide()
        let shown = (scene.card.isShown, MenuCard.showing(in: scene.window.window) != nil)
        _ = await scene.window.show(Self.next)
        menu.performActionForItem(at: reply)
        let performed = scene.window.actions.performed
        scene.window.close()
        await scene.store.release()

        // Assert
        #expect(shown == (false, false), "\(shown)")
        #expect(performed.isEmpty, "\(performed)")
    }

    /// A change of appearance or text size shows the same conversation again from nothing (`showAgain`): the card stays,
    /// and Reply chosen from it still acts on its message; another room shown in its place closes it.
    @Test func aCardStaysWhenItsConversationShowsAgainAndClosesWhenAnotherRoomShows() async throws {
        // Arrange
        let scene = try await Self.scene()
        let timeline = scene.window.timeline
        let model = try #require(timeline.model)
        let menu = scene.card.view.cardMenu
        let reply = try #require(menu.items.firstIndex { $0.title == TimelineRowAction.reply.title }, "no Reply in \(menu.items.map(\.title))")

        // Act
        timeline.showAgain(model, history: scene.window.pagination)
        await scene.window.run { !timeline.displayed.isEmpty }
        let kept = (scene.card.isShown, MenuCard.showing(in: scene.window.window) === scene.card)
        menu.performActionForItem(at: reply)
        let performed = scene.window.actions.performed
        _ = await scene.window.show(Self.next)
        let afterNext = (scene.card.isShown, MenuCard.showing(in: scene.window.window) != nil)
        scene.window.close()
        await scene.store.release()

        // Assert
        #expect(kept == (true, true), "showing the same conversation again closed its menu: \(kept)")
        #expect(performed == [PerformedAction(action: .reply, row: scene.first)], "\(performed)")
        #expect(afterNext == (false, false), "\(afterNext)")
    }

    /// The card closes when an update takes its message out of the transcript, and stays while one keeps it.
    @Test func aCardClosesWhenItsMessageLeavesTheTranscript() async throws {
        // Arrange
        let scene = try await Self.scene()
        let timeline = scene.window.timeline
        let model = try #require(timeline.model)
        let width = try #require(timeline.layoutWidth)

        // Act
        timeline.apply(timeline.displayed, context: timeline.rowContext, width: width, model: model)
        let kept = scene.card.isShown
        timeline.apply(timeline.displayed.filter { $0.id != scene.first }, context: timeline.rowContext, width: width, model: model)
        let afterLeaving = (scene.card.isShown, MenuCard.showing(in: scene.window.window) != nil)
        scene.window.close()
        await scene.store.release()

        // Assert
        #expect(kept, "an update that kept the message closed its menu")
        #expect(afterLeaving == (false, false), "\(afterLeaving)")
    }

    /// The hover bar's More leaves out what the bar offers, as Slack's More menu does, while the row's own menu keeps it.
    @Test func theMoreMenuLeavesTheBarsActionsToTheBar() async throws {
        // Arrange
        let scene = try await Self.scene()
        let row = try #require(scene.window.timeline.shownRowView(of: scene.first) as? TimelineRowView)
        scene.card.close(.cancelled)
        let onBar: Set<TimelineRowAction> = [.react, .reply, .replyInThread, .forward]

        // Act
        let full = (row.messageMenu()?.items ?? []).map(\.title)
        let more = (row.messageMenu(leaving: onBar)?.items ?? []).map(\.title)
        scene.window.close()
        await scene.store.release()

        // Assert
        let barTitles = onBar.map(\.title)
        #expect(full.contains(TimelineRowAction.reply.title), "\(full)")
        #expect(!more.contains { barTitles.contains($0) }, "\(more)")
        #expect(more.first != "", "\(more)")
    }

    /// A row view's own menu (a secondary click's, the hover bar's More) kept while another room took the timeline's place
    /// and AppKit reused the row view for that room's message: Reply chosen from it then performs nothing, neither on the
    /// message it was opened for nor on the one the row view shows now.
    @Test func aRowsMenuChosenAfterItsViewShowsAnotherRoomsMessageActsOnNothing() async throws {
        // Arrange
        let scene = try await Self.scene()
        let timeline = scene.window.timeline
        let row = try #require(timeline.shownRowView(of: scene.first) as? TimelineRowView)
        let menu = try #require(row.messageMenu())
        let reply = try #require(menu.items.firstIndex { $0.title == TimelineRowAction.reply.title }, "no Reply in \(menu.items.map(\.title))")
        scene.card.close(.cancelled)

        // Act
        _ = await scene.window.show(Self.next)
        let elsewhere = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(try EventId("$elsewhere"))) })
        row.prepareForReuse()
        row.configure(try #require(timeline.configuration(at: elsewhere)))
        menu.performActionForItem(at: reply)
        let performed = scene.window.actions.performed
        scene.window.close()
        await scene.store.release()

        // Assert
        #expect(performed.isEmpty, "\(performed)")
    }
}

