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

    /// A conversation row and a reply use the current body ink in light, in dark, back in light and after a theme switch.
    @Test(arguments: [false, true])
    func repliesKeepTheirTextWhenTheWindowTurnsDark(_ inlineCode: Bool) async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 2, inlineCode: inlineCode)
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 3)
        let window = open.window
        let card = window.threadCard
        let host = try #require(window.window)
        let size = window.textLayout.style.textSize
        let theme = Self.contrastingTheme()

        // Act
        var discrepancies: [String] = []
        for appearance in [FabricTextLayout.Appearance.light, .dark, .light] {
            let style = StyleSheet.transcript(textSize: size, appearance: appearance).revision
            host.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
            await open.scene.settle {
                window.textLayout.style.revision == style && window.timeline.shownStyle == style && card.timeline.shownStyle == style
            }
            host.layoutIfNeeded()
            discrepancies += try Self.inkDiscrepancies(in: window, appearance: appearance == .dark ? .dark : .light, inlineCode: inlineCode)
        }
        let textsBeforeTheme = try Self.messageViews(in: window).compactMap(\.text)
        discrepancies += try FabricTheme.$bound.withValue(theme) {
            ThemeRedraw.redraw(host)
            return try Self.inkDiscrepancies(in: window, appearance: .light, inlineCode: inlineCode)
        }
        let textsAfterTheme = try Self.messageViews(in: window).compactMap(\.text)
        let unchangedPreparation = zip(textsBeforeTheme, textsAfterTheme).allSatisfy { $0 === $1 }
        card.timeline.view.layoutSubtreeIfNeeded()
        let rows = (0..<card.timeline.table.numberOfRows).compactMap { card.timeline.table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView }
        let texts = rows.filter { !$0.textView.isHidden }
        let blank = texts.filter { $0.textView.text == nil }.count
        await open.close()

        // Assert
        #expect(discrepancies.isEmpty, "\(discrepancies)")
        #expect(textsBeforeTheme.count == 2 && textsAfterTheme.count == 2 && unchangedPreparation)
        #expect(texts.count >= 3)
        #expect(blank == 0)
    }

    /// Looks up the drawn message in the conversation and the reply in the open thread.
    private static func messageViews(in window: MainWindowController) throws -> [MessageTextView] {
        try [
            ThreadCardCompositionTests.rowView(of: ThreadCardCompositionTests.root.rawValue, in: window.timeline).textView,
            ThreadCardCompositionTests.rowView(of: ThreadCardCompositionTests.reply.rawValue, in: window.threadCard.timeline).textView,
        ]
    }

    /// Body and inline code inks changed together, using existing role values that differ from Aubergine's.
    private static func contrastingTheme() -> FabricTheme {
        /// The test's alternate content palette.
        var theme = FabricTheme.aubergine
        theme.content = [
            ColourRole.bodyText.rawValue: AppearanceValues(ThemeColour(value: FabricColor.resolved(.link, in: .light)), nil, nil, nil),
            ColourRole.inlineCodeText.rawValue: AppearanceValues(ThemeColour(value: FabricColor.resolved(.bodyText, in: .light)), nil, nil, nil),
        ]
        return theme
    }

    /// Compares solid glyph pixels from both message views against the current roles.
    private static func inkDiscrepancies(in window: MainWindowController, appearance: DesignAppearance, inlineCode: Bool) throws -> [String] {
        try zip(messageViews(in: window), ["where", "reply"]).flatMap { view, plainWord -> [String] in
            /// The body word to sample, after the chip when one is present.
            let body = inlineCode ? "after" : plainWord
            /// The window's native bitmap, before conversion to the design roles' colour space.
            let cached = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: cached)
            /// The draw converted to sRGB, as in the design render harness.
            let bitmap = try #require(cached.converting(to: .sRGB, renderingIntent: .default))
            /// The words and their roles, with the code fill for separating its glyphs from the background.
            let samples: [(String, ColourRole, SRGBValue?)] = inlineCode
                ? [(body, .bodyText, nil), ("code", .inlineCodeText, FabricColor.resolved(.inlineCodeFill, in: appearance))]
                : [(body, .bodyText, nil)]
            return try samples.compactMap { word, role, fill in
                /// The ink expected from the active appearance and theme.
                let expected = FabricColor.resolved(role, in: appearance)
                /// The glyph pixel sampled in the word's selection geometry.
                let drawn = try Self.ink(of: word, in: view, bitmap: bitmap, fill: fill)
                return drawn.deltaE(to: expected) < 1 ? nil : "\(appearance) \(word): drew \(drawn), expected \(expected)"
            }
        }
    }

    /// Reads a solid glyph pixel, taking the most distant pixel from the chip fill for code.
    private static func ink(of word: String, in view: MessageTextView, bitmap: NSBitmapImageRep, fill: SRGBValue?) throws -> SRGBValue {
        /// The layout currently shown by this view.
        let text = try #require(view.text)
        /// The source range of the word to read.
        let source = (text.attributedString.string as NSString).range(of: word)
        try #require(source.location != NSNotFound)
        /// The word's box in the flipped message view.
        let rect = try #require(text.selectionRects(for: text.snapped(source.location..<NSMaxRange(source))).first)
        /// The horizontal pixels per point in the window's bitmap.
        let scaleX = Double(bitmap.pixelsWide) / view.bounds.width
        /// The vertical pixels per point in the window's bitmap.
        let scaleY = Double(bitmap.pixelsHigh) / view.bounds.height
        /// The columns inside the word's rectangle.
        let columns = max(0, Int(ceil(rect.x * scaleX)))..<min(bitmap.pixelsWide, Int(floor(rect.maxX * scaleX)))
        /// The rows inside the word's rectangle.
        let rows = max(0, Int(ceil(rect.y * scaleY)))..<min(bitmap.pixelsHigh, Int(floor(rect.maxY * scaleY)))
        /// The solid-colour samples at glyph or fill pixels.
        let colours = rows.flatMap { row in
            columns.compactMap { column -> SRGBValue? in
                guard let colour = bitmap.colorAt(x: column, y: row), colour.alphaComponent > 0.99 else { return nil }
                return SRGBValue(red: colour.redComponent, green: colour.greenComponent, blue: colour.blueComponent)
            }
        }
        if let fill {
            return try #require(colours.max { $0.deltaE(to: fill) < $1.deltaE(to: fill) })
        }
        return try #require(colours.first)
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
