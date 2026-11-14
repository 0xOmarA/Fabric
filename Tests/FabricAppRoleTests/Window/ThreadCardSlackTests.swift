import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTextLayout
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The thread card beside the conversation as Slack draws its thread pane (the 2026 gallery's channel with its thread
/// open, `threads/002`), through the production composition: the open root tinted in the conversation until the thread
/// closes, the header that is Slack's title row only with the room after "Thread", replies that keep their text when
/// the window turns dark, and the card's rows reading the window's day.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadCardSlackTests {
    /// Opening a thread tints its root in the conversation, on the row view shown and on one the table makes again;
    /// closing the thread takes the tint off.
    @Test func openThreadRootIsTintedInTheConversationUntilItCloses() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = open.window
        let root = ThreadCardCompositionTests.root

        // Act
        let shown = try ThreadCardCompositionTests.rowView(of: root.rawValue, in: window.timeline)
        let opened = (root: window.timeline.openThreadRoot, row: shown.thread)
        window.timeline.table.reloadData()
        let remade = try ThreadCardCompositionTests.rowView(of: root.rawValue, in: window.timeline).thread
        window.closeThread()
        let closedRow = try ThreadCardCompositionTests.rowView(of: root.rawValue, in: window.timeline)
        let closed = (root: window.timeline.openThreadRoot, row: closedRow.thread)
        await open.close()

        // Assert
        #expect(opened.root == root)
        #expect(opened.row == .openBeside)
        #expect(remade == .openBeside)
        #expect(closed.root == nil)
        #expect(closed.row == .closed)
    }

    /// The card's header is Slack's title row and nothing under it (`threads/002`, `threads/009`): "Thread" and the
    /// thread's room after it, level with the conversation's title row, with no room row and no rule, so the thread's
    /// root starts right under it.
    @Test func threadHeaderIsSlacksTitleRowOnly() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = open.window

        // Act
        window.sideCard.view.layoutSubtreeIfNeeded()
        let header = window.threadCard.headerSlot.view
        let headerFrame = header.frame
        let bodyTop = window.sideCard.body.view.frame.minY
        let texts = header.subviews.filter { !$0.isHidden }.compactMap { ($0 as? NSTextField)?.stringValue ?? ($0 as? ContentLinkButton)?.title }
        let roomName = window.header.content?.name
        await open.close()

        // Assert
        #expect(headerFrame.minY == 0 && headerFrame.height == 51)
        #expect(bodyTop == 51)
        #expect(texts.first == L10n.threadCardTitle())
        #expect(texts.count == 2)
        #expect(roomName.map { texts.last?.hasSuffix($0) == true } == true, "\(texts)")
    }

    /// With a thread open, the window turning dark lays the card's rows out again, as the conversation's: the card takes
    /// the conversation's new style and every reply keeps its text (the reply that showed an empty body in the light
    /// render after a dark one).
    @Test func repliesKeepTheirTextWhenTheWindowTurnsDark() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        let window = open.window
        let card = window.threadCard
        let host = try #require(window.window)
        let size = window.textLayout.style.textSize
        let light = StyleSheet(textSize: size, appearance: .light).revision
        let dark = StyleSheet(textSize: size, appearance: .dark).revision
        host.appearance = NSAppearance(named: .aqua)
        await open.scene.settle { window.timeline.shownStyle == light && card.timeline.shownStyle == light }

        // Act
        host.appearance = NSAppearance(named: .darkAqua)
        await open.scene.settle { window.textLayout.style.revision == dark && window.timeline.shownStyle == dark }
        let conversationDark = window.timeline.shownStyle == dark
        await open.scene.settle { card.timeline.shownStyle == dark }
        card.timeline.view.layoutSubtreeIfNeeded()
        let rows = (0..<card.timeline.table.numberOfRows).compactMap { card.timeline.table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView }
        let texts = rows.filter { !$0.textView.isHidden }
        let blank = texts.filter { $0.textView.text == nil }.count
        await open.close()

        // Assert
        #expect(conversationDark)
        #expect(texts.count >= 3)
        #expect(blank == 0)
    }

    /// The card's rows read the window's current day, as the conversation's do, so its replies bar and day dividers say
    /// "today" from it.
    @Test func cardRowsReadTheWindowsDay() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let window = open.window

        // Act
        let card = window.threadCard.timeline.shownToday
        let conversation = window.timeline.shownToday
        await open.close()

        // Assert
        #expect(card != .unknown)
        #expect(card == conversation)
    }
}
