import AppKit
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import FabricTestViews
import Testing

/// The neutral viewport used by All Unreads retains its table across failures, and its cards fit at minimum width.
@MainActor
struct MentionsListPaneGalleryTests {
    /// The empty state keeps the header, at sign and C38 spacing in the same viewport as the list.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func emptyMentionsShowsTheAtSignAndTheTwoTextRoles(appearance: ComponentGalleryAppearance) throws {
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

        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        pane.show(state)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        let tableHidden = pane.scrollView.isHidden
        pane.show(nil)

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

        pane.showInitialFailure(notice)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        retry.performClick(nil)

        #expect(pane.heading.stringValue == "Mentions")
        #expect(notice.frame.minX == pane.heading.frame.minX)
        #expect(notice.convert(notice.bounds, to: pane).maxY < pane.heading.frame.minY)
        #expect(retries == 1 && notice.actionControls.count == 1)
        #expect(pane.scrollView.isHidden && table.numberOfRows == 0)
    }

    /// A failed refresh puts the same retry above its retained table and scroll document.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func localRefreshFailureRetainsTheSelectedCard(appearance: ComponentGalleryAppearance) throws {
        let size = CGSize(width: 200, height: 235)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill: NSColor = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1)
        let table = MentionsTable()
        table.tableColumns.first?.width = size.width
        let palette = ActivityCard.Palette(fill: fill, border: .separatorColor, hover: .clear,
            selection: .systemIndigo.withAlphaComponent(0.22), focus: .systemIndigo, unread: .clear)
        let style = ActivityMentionCard.Style(
            contextFont: .systemFont(ofSize: 12), senderFont: .systemFont(ofSize: 15, weight: .bold), excerptFont: .systemFont(ofSize: 13),
            contextInk: ink, senderInk: ink, excerptInk: ink, palette: palette)
        let card = ActivityMentionCard { _, _ in style }
        card.show(time: "09:00", sender: "Tern", excerpt: "I saved a note for you.", picture: .generated(try UserId("@tern:example.org"))) { true }
        let fixture = RetainedMentionFixture(card: card)
        defer { withExtendedLifetime(fixture) {} }
        table.dataSource = fixture
        table.delegate = fixture
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        let pane = MentionsListPane(heading: "Mentions", font: .systemFont(ofSize: 18, weight: .black), ink: ink, fill: fill, table: table)
        pane.scrollView.scrollerStyle = .overlay
        card.isSelected = true
        card.isEmphasized = false
        let sentence = NSTextField(wrappingLabelWithString: "Mentions couldn't be read on this Mac.")
        sentence.font = .systemFont(ofSize: 13)
        sentence.textColor = ink
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        retry.bezelStyle = .rounded
        retry.sizeToFit()
        var retries = 0
        let notice = InlineNoticeView(sentence: sentence, tint: ink, placement: .retry, actions: [retry]) { retries += 1 }

        pane.frame = CGRect(origin: .zero, size: size)
        pane.layoutSubtreeIfNeeded()
        let firstMention = try checkedRow(0, of: table.numberOfRows, "mentions before refreshing")
        _ = table.view(atColumn: 0, row: firstMention, makeIfNecessary: true)
        pane.showNotice(notice)
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        retry.performClick(nil)
        let visible = !pane.scrollView.isHidden
        let viewport = pane.scrollView.convert(pane.scrollView.bounds, to: pane)
        let noticeFrame = notice.convert(notice.bounds, to: pane)
        let retainedMention = try checkedRow(0, of: table.numberOfRows, "mentions after requesting a retry")
        let retainedCard = table.view(atColumn: 0, row: retainedMention, makeIfNecessary: false)
        pane.showNotice(nil)

        #expect(retries == 1 && notice.actionControls.count == 1)
        #expect(visible && pane.scrollView.documentView === table && table.selectedRow == 0)
        #expect(retainedCard === card)
        #expect(viewport.maxY < noticeFrame.minY && noticeFrame.maxY < pane.heading.frame.minY)
        #expect(!pane.subviews.contains { $0 === notice })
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
}
