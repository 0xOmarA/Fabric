import AppKit
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import Testing

/// The neutral activity viewport shows the full empty state and fits the history status at minimum width.
@MainActor
struct MentionsListPaneGalleryTests {
    /// The end line keeps the supplied compact action and its target fully below the reason.
    @Test func theOlderMentionsRetryFitsItsOwnRow() {
        // Arrange
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        let footer = MentionsEndCell(line: "Older mentions couldn't be loaded from the server.", font: .systemFont(ofSize: 12), ink: .secondaryLabelColor,
                                    retryButton: retry)

        // Act
        let height = MentionsEndCell.height(forWidth: 200, text: footer.line.stringValue, font: .systemFont(ofSize: 12), showsRetry: true)
        footer.frame = CGRect(x: 0, y: 0, width: 200, height: height)
        footer.layoutSubtreeIfNeeded()

        // Assert
        #expect(footer.retry === retry && retry.isEnabled && !retry.isHidden)
        #expect(retry.frame.height == 22 && retry.frame.maxY <= footer.line.frame.minY)
    }

    /// The empty state keeps the header, at sign and C38 spacing in the same viewport as the list.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func emptyMentionsShowsTheAtSignAndTheTwoTextRoles(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: 235)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let table = MentionsTable()
        let pane = MentionsListPane(heading: "Mentions", font: .systemFont(ofSize: 18, weight: .black), ink: ink, fill: fill, table: table)
        let symbol = try #require(NSImage(systemSymbolName: "at", accessibilityDescription: nil))
        let mark = NSImageView(image: symbol.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 28, weight: .regular)) ?? symbol)
        mark.contentTintColor = ink
        let title = NSAttributedString(string: "No Mentions", attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: ink])
        let body = NSAttributedString(string: "Mentions from your conversations appear here.", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: ink])
        let heading = ContentStateView.makeLabel(title, lines: 1, alignment: .center)
        let details = ContentStateView.makeLabel(body, lines: 0, alignment: .center)
        let state = ContentStateView(placement: .sidebar, spokenText: title.string + ", " + body.string, illustration: mark, heading: heading, details: [details])

        // Act
        let initial = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try RowsGalleryArtifact.write(initial, named: "mentions-local-loading", appearance: appearance)
        pane.show(state)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try RowsGalleryArtifact.write(bitmap, named: "mentions-empty", appearance: appearance)
        let tableHidden = pane.scrollView.isHidden
        pane.show(nil)

        // Assert
        #expect(tableHidden && !pane.scrollView.isHidden)
        #expect(pane.scrollView.documentView === table)
        #expect(table.numberOfRows == 0)
        #expect(mark.frame.minY == 24)
        #expect(heading.frame.minY == mark.frame.maxY + 10)
        #expect(details.frame.minY == heading.frame.maxY + 6)
        #expect(state.accessibilityLabel() == title.string + ", " + body.string)
    }

    /// A denied local read keeps Mentions visible with one retry and no older-history control.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func localReadFailureOffersOneRetryBelowTheHeading(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: 235)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let table = MentionsTable()
        let pane = MentionsListPane(heading: "Mentions", font: .systemFont(ofSize: 18, weight: .black), ink: ink, fill: fill, table: table)
        let sentence = NSTextField(wrappingLabelWithString: "Mentions couldn't be read on this Mac.")
        sentence.font = .systemFont(ofSize: 13)
        sentence.textColor = ink
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        retry.bezelStyle = .rounded
        retry.sizeToFit()
        var retries = 0
        let notice = InlineNoticeView(sentence: sentence, tint: ink, placement: .retry, actions: [retry]) { retries += 1 }

        // Act
        pane.showInitialFailure(notice)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try RowsGalleryArtifact.write(bitmap, named: "mentions-local-read-failed", appearance: appearance)
        retry.performClick(nil)

        // Assert
        #expect(pane.heading.stringValue == "Mentions")
        #expect(notice.frame.minX == pane.heading.frame.minX)
        #expect(notice.convert(notice.bounds, to: pane).maxY < pane.heading.frame.minY)
        #expect(retries == 1 && notice.actionControls.count == 1)
        #expect(pane.scrollView.isHidden && table.numberOfRows == 0)
    }

    /// A failed refresh puts the same retry above its retained table and scroll document.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func localRefreshFailureRetainsTheSelectedCard(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: 235)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let table = MentionsTable()
        table.tableColumns.first?.width = size.width
        let picture = PersonPictureView(size: .avatar(28))
        let palette = ActivityCard.Palette(fill: fill, border: .separatorColor, hover: .clear,
            selection: .systemIndigo.withAlphaComponent(0.22), focus: .systemIndigo, unread: .clear)
        let style = ActivityMentionCard.Style(
            contextFont: .systemFont(ofSize: 12), senderFont: .systemFont(ofSize: 15, weight: .bold), excerptFont: .systemFont(ofSize: 13),
            contextInk: ink, senderInk: ink, excerptInk: ink, palette: palette)
        let card = ActivityMentionCard(style: style, portrait: picture) { picture.show($0) }
        card.show(.init(event: try EventId("$retained:example.org"), address: nil, context: "Reading circle · 09:00", sender: "Tern",
                        excerpt: "I saved a note for you.", picture: .generated(try UserId("@tern:example.org")))) { true }
        let fixture = RetainedMentionFixture(card: card)
        defer { withExtendedLifetime(fixture) {} }
        table.dataSource = fixture
        table.delegate = fixture
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let pane = MentionsListPane(heading: "Mentions", font: .systemFont(ofSize: 18, weight: .black), ink: ink, fill: fill, table: table)
        pane.scrollView.scrollerStyle = .overlay
        card.showSelection(true, emphasized: false)
        let sentence = NSTextField(wrappingLabelWithString: "Mentions couldn't be read on this Mac.")
        sentence.font = .systemFont(ofSize: 13)
        sentence.textColor = ink
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        retry.bezelStyle = .rounded
        retry.sizeToFit()
        var retries = 0
        let notice = InlineNoticeView(sentence: sentence, tint: ink, placement: .retry, actions: [retry]) { retries += 1 }

        // Act
        pane.frame = CGRect(origin: .zero, size: size)
        pane.layoutSubtreeIfNeeded()
        let firstMention = try checkedRow(0, of: table.numberOfRows, "mentions before refreshing")
        _ = table.view(atColumn: 0, row: firstMention, makeIfNecessary: true)
        pane.showNotice(notice)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try RowsGalleryArtifact.write(bitmap, named: "mentions-local-refresh-failed", appearance: appearance)
        retry.performClick(nil)
        let visible = !pane.scrollView.isHidden
        let viewport = pane.scrollView.convert(pane.scrollView.bounds, to: pane)
        let noticeFrame = notice.convert(notice.bounds, to: pane)
        let retainedMention = try checkedRow(0, of: table.numberOfRows, "mentions after requesting a retry")
        let retainedCard = table.view(atColumn: 0, row: retainedMention, makeIfNecessary: false)
        pane.showNotice(nil)

        // Assert
        #expect(retries == 1 && notice.actionControls.count == 1)
        #expect(visible && pane.scrollView.documentView === table && table.selectedRow == 0)
        #expect(retainedCard === card)
        #expect(viewport.maxY < noticeFrame.minY && noticeFrame.maxY < pane.heading.frame.minY)
        #expect(!pane.subviews.contains { $0 === notice })
    }

    /// The failed older page and the unreadable older history end the shipping pane's list below its 46 pt header and a
    /// loaded card, each with its reason and, for the failed page only, its Retry (C-7).
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func olderHistoryFootersEndTheListInsideThePane(appearance: ComponentGalleryAppearance, refused: Bool) throws {
        // Arrange
        let size = CGSize(width: 200, height: 300)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let table = MentionsTable()
        table.tableColumns.first?.width = size.width
        let picture = PersonPictureView(size: .avatar(28))
        let palette = ActivityCard.Palette(fill: fill, border: .separatorColor, hover: .clear,
            selection: .systemIndigo.withAlphaComponent(0.22), focus: .systemIndigo, unread: .clear)
        let style = ActivityMentionCard.Style(
            contextFont: .systemFont(ofSize: 12), senderFont: .systemFont(ofSize: 15, weight: .bold), excerptFont: .systemFont(ofSize: 13),
            contextInk: ink, senderInk: ink, excerptInk: ink, palette: palette)
        let card = ActivityMentionCard(style: style, portrait: picture) { picture.show($0) }
        card.show(.init(event: try EventId("$loaded:example.org"), address: nil, context: "Reading circle · 09:00", sender: "Tern",
                        excerpt: "The notes from Tuesday are in the shared folder.", picture: .generated(try UserId("@tern:example.org")))) { true }
        let font = NSFont.systemFont(ofSize: 12)
        let sentence = refused ? "Older mentions couldn't be loaded from the server." :
            "Older encrypted messages are checked for mentions once this Mac can read them."
        let footer = MentionsEndCell(line: sentence, font: font, ink: ink, retryButton: refused ? NSButton(title: "Try Again", target: nil, action: nil) : nil)
        let footerHeight = MentionsEndCell.height(forWidth: size.width, text: sentence, font: font, showsRetry: refused)
        let fixture = MentionsSceneFixture(rows: [(card, 96), (footer, footerHeight)])
        defer { withExtendedLifetime(fixture) {} }
        table.dataSource = fixture
        table.delegate = fixture
        table.reloadData()
        let pane = MentionsListPane(heading: "Mentions", font: .systemFont(ofSize: 18, weight: .black), ink: ink, fill: fill, table: table)
        pane.scrollView.scrollerStyle = .overlay

        // Act
        pane.frame = CGRect(origin: .zero, size: size)
        pane.layoutSubtreeIfNeeded()
        let last = try checkedRow(1, of: table.numberOfRows, "the footer after the loaded card")
        _ = table.view(atColumn: 0, row: last, makeIfNecessary: true)
        pane.layoutSubtreeIfNeeded()
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try RowsGalleryArtifact.write(bitmap, named: refused ? "mentions-pane-older-failed" : "mentions-pane-encrypted-history", appearance: appearance)
        let viewport = pane.scrollView.convert(pane.scrollView.bounds, to: pane)
        let footerFrame = footer.convert(footer.bounds, to: pane)
        let cardFrame = card.convert(card.bounds, to: pane)

        // Assert
        #expect(!pane.scrollView.isHidden && pane.heading.stringValue == "Mentions")
        #expect(viewport.contains(footerFrame) && viewport.contains(cardFrame))
        #expect(footerFrame.maxY <= cardFrame.minY && cardFrame.maxY <= pane.heading.frame.minY)
        #expect(footer.line.stringValue == sentence && footer.retry.isHidden == !refused)
    }

    /// Supplies a loaded card and an end-of-list footer to the pane's native table, each at its own height.
    private final class MentionsSceneFixture: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// The row views top to bottom, with their heights.
        private let rows: [(view: NSView, height: CGFloat)]

        /// Keeps the rows for the table's lifetime.
        init(rows: [(view: NSView, height: CGFloat)]) { self.rows = rows }

        /// One row per view.
        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        /// The view of `row`.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            rows.indices.contains(row) ? rows[row].view : nil
        }

        /// The height of `row`.
        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            rows.indices.contains(row) ? rows[row].height : 1
        }
    }

    /// A short room name keeps the time beside it, "Reading room · 9:35 PM", never with the separator stranded at the
    /// card's far edge.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aShortRoomKeepsItsTimeBesideIt(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 380, height: 120)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let palette = ActivityCard.Palette(fill: fill, border: .separatorColor, hover: .clear,
            selection: .systemIndigo.withAlphaComponent(0.22), focus: .systemIndigo, unread: .clear)
        let style = ActivityMentionCard.Style(
            contextFont: .systemFont(ofSize: 12), senderFont: .systemFont(ofSize: 15, weight: .bold), excerptFont: .systemFont(ofSize: 13),
            contextInk: ink, senderInk: ink, excerptInk: ink, palette: palette)
        let picture = PersonPictureView(size: .avatar(28))
        let card = ActivityMentionCard(style: style, portrait: picture) { picture.show($0) }
        let (room, time) = ("Reading room", "· 9:35 PM")
        let content = ActivityMentionCard.Content(
            event: try EventId("$short:example.org"), address: nil, context: room + " " + time, sender: "Gull", excerpt: "Can you look at the second draft?",
            picture: .generated(try UserId("@gull:example.org")), contextParts: .init(room: room, time: time, glyph: nil))

        // Act
        card.show(content) { true }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try RowsGalleryArtifact.write(bitmap, named: "mention-short-room", appearance: appearance)
        let labels = card.subviews.compactMap { $0 as? NSTextField }
        let name = try #require(labels.first { $0.stringValue == room })
        let timestamp = try #require(labels.first { $0.stringValue == time })

        // Assert
        #expect(timestamp.frame.minX == name.frame.maxX)
        #expect(name.frame.width <= ceil(name.attributedStringValue.size().width) + 4)
        #expect(timestamp.frame.maxX < card.bounds.maxX - 100)
    }

    /// Supplies the retained activity card to the pane's native table.
    private final class RetainedMentionFixture: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// The previously loaded row faces the retry notice.
        private let card: ActivityMentionCard

        /// Keeps the same card in the table before and after the refresh fails.
        init(card: ActivityMentionCard) { self.card = card }

        /// One previously loaded mention.
        func numberOfRows(in tableView: NSTableView) -> Int { 1 }

        /// Retains the production card as the cell of the selected row.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            card
        }
    }

    /// Refusal and encrypted-history text wrap at the same measured width the native footer uses.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func narrowFooterKeepsTheReasonAndItsOptionalRetry(appearance: ComponentGalleryAppearance, refused: Bool) throws {
        // Arrange
        let width: CGFloat = 200
        let font = NSFont.systemFont(ofSize: 12)
        let sentence = refused ? "Older mentions couldn't be loaded from the server." :
            "Older encrypted messages are checked for mentions once this Mac can read them."
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let footer = MentionsEndCell(line: sentence, font: font, ink: ink, retryButton: refused ? NSButton(title: "Try Again", target: nil, action: nil) : nil)

        // Act
        let height = MentionsEndCell.height(forWidth: width, text: sentence, font: font, showsRetry: refused)
        let size = CGSize(width: width, height: height)
        let field = ActivityCardField(fill: fill)
        field.addSubview(footer)
        footer.frame = CGRect(origin: .zero, size: size)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        try RowsGalleryArtifact.write(bitmap, named: refused ? "mentions-older-failed" : "mentions-encrypted-history", appearance: appearance)

        // Assert
        #expect(footer.line.stringValue == sentence)
        #expect(footer.line.frame.height > 16)
        #expect(footer.line.frame.width == width - 32)
        #expect(footer.line.frame.midX == width / 2)
        #expect(footer.retry.isHidden == !refused)
        if refused {
            #expect(height > MentionsEndCell.minimumHeight)
            #expect(footer.retry.frame.maxY < footer.line.frame.minY)
            #expect(footer.retry.frame.midX == width / 2)
        }
    }

    /// A narrow card preserves its conversation glyph and time above a wrapping excerpt with one named pill.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func narrowCardKeepsTheTimeAndShowsTheMarkedName(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: ActivityCardGeometry.mentionHeight)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let palette = ActivityCard.Palette(fill: fill, border: .separatorColor, hover: .clear, selection: .clear, focus: .clear, unread: .clear)
        let style = ActivityMentionCard.Style(
            contextFont: .systemFont(ofSize: 12), senderFont: .systemFont(ofSize: 15, weight: .bold), excerptFont: .systemFont(ofSize: 13),
            contextInk: ink, senderInk: ink, excerptInk: ink, palette: palette, mentionInk: .black, mentionFill: .systemYellow)
        let picture = PersonPictureView(size: .avatar(28))
        let card = ActivityMentionCard(style: style, portrait: picture) { picture.show($0) }
        let context = "Planning for the long walk beside the estuary"
        let time = "· 09:00"
        let symbol = try #require(NSImage(systemSymbolName: "lock", accessibilityDescription: nil))
        let prefix = "Tern to "
        let snippet = prefix + "Tern about the steps before we reach the river."
        let start = prefix.utf16.count
        let content = ActivityMentionCard.Content(
            event: try EventId("$mention:example.org"), address: nil, context: context + " " + time, sender: "Gull", excerpt: snippet,
            picture: .generated(try UserId("@gull:example.org")), contextParts: .init(room: context, time: time, glyph: symbol),
            ownMentions: [start..<(start + 4)])

        // Act
        card.show(content) { true }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try RowsGalleryArtifact.write(bitmap, named: "mention-with-time-and-pill", appearance: appearance)
        let labels = card.subviews.compactMap { $0 as? NSTextField }
        let timestamp = try #require(labels.first { $0.stringValue == time })
        let name = try #require(labels.first { $0.stringValue == context })
        let excerpt = try #require(labels.first { $0.stringValue.hasPrefix(prefix) })
        let glyph = try #require(card.subviews.compactMap { $0 as? NSImageView }.first)

        // Assert
        #expect(glyph.frame.width == 12 && glyph.frame.maxX < name.frame.minX)
        #expect(timestamp.frame.minX == name.frame.maxX)
        #expect(timestamp.frame.width >= ceil(timestamp.attributedStringValue.size().width))
        #expect(excerpt.maximumNumberOfLines == 2 && excerpt.lineBreakMode == .byWordWrapping)
        #expect(excerpt.stringValue.filter { $0 == "\u{FFFC}" }.count == 1)
        #expect(card.spokenLabel?.contains(snippet) == true)
    }
}
