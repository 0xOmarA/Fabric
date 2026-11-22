import AppKit
import FabricComponents
import Testing

/// The list keeps its chrome while waiting, on a scoped result, and when the health footer occupies its lower edge.
@MainActor
struct SidebarViewportGalleryTests {
    /// At startup the same glyph and name columns as the conversation rows appear after the grace period.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func roomSkeletonPreservesSidebarChrome(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 260, height: 380)
        let (field, ink) = Self.field(appearance)
        let loading = SidebarLoadingRows(pitch: 28, glyphX: 22, blockSide: 20, nameX: 48, label: "Loading rooms…",
            title: NSAttributedString(string: "Home", attributes: [.font: NSFont.systemFont(ofSize: 18, weight: .black), .foregroundColor: ink]),
            status: NSAttributedString(string: "Loading rooms…", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])) { _ in
                ink.withAlphaComponent(0.12)
            }
        loading.frame = CGRect(origin: .zero, size: size)
        field.addSubview(loading)

        // Act
        let grace = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let before = loading.subviews.compactMap { $0 as? SkeletonPlaceholderView }.count
        loading.showsRows = true
        let placeholder = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let surface = try #require(loading.subviews.first { $0 is SkeletonPlaceholderView } as? SkeletonPlaceholderView)
        try RowsGalleryArtifact.write(grace, named: "sidebar-before-loading-grace", appearance: appearance)
        try RowsGalleryArtifact.write(placeholder, named: "sidebar-first-sync", appearance: appearance)

        // Assert
        #expect(before == 0)
        #expect(surface.placeholderLayers.count == 16)
        #expect(surface.placeholderLayers.first?.frame == CGRect(x: 22, y: 4, width: 20, height: 20))
        #expect(surface.placeholderLayers.dropFirst().first?.frame.height == 8)
        #expect(surface.frame.minY == 70 && surface.frame.maxY < size.height)
        #expect(loading.hitTest(CGPoint(x: 23, y: 18)) == nil)
    }

    /// Filtered content and live rows occupy the same viewport with a health footer and without any scroller track width.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func scopedStatusSharesTheNativeListViewport(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 200, height: 280)
        let (field, ink) = Self.field(appearance)
        let layout = SidebarViewportLayout(in: CGRect(origin: .zero, size: size), headerHeight: 66, ruleHeight: 20,
                                          heldHeight: 0, footerHeight: 37, liveListHeight: 56)
        let table = SidebarListTable(identifier: "conversations")
        let scroll = ListScrollView()
        let provider = SpecimenRows(ink: ink)
        let boundary = SidebarFooterEdge { _ in ink.withAlphaComponent(0.25) }

        // Act
        table.useConversationAppearance()
        table.rowHeight = 28
        table.delegate = provider
        table.dataSource = provider
        scroll.show(table)
        scroll.scrollerStyle = .legacy
        let viewport = layout.listFrame(endingIn: nil)
        scroll.frame = viewport
        field.addSubview(scroll)
        table.reloadData()
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        boundary.frame = layout.footerRule
        field.addSubview(boundary)
        let heading = NSTextField(labelWithString: "Reading circle")
        heading.font = .systemFont(ofSize: 18, weight: .black)
        heading.textColor = ink
        heading.frame = layout.header.insetBy(dx: 16, dy: 19)
        field.addSubview(heading)
        let live = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        var retries = 0
        let retry = NSButton(title: "Try Again", target: nil, action: nil)
        retry.bezelStyle = .rounded
        retry.sizeToFit()
        let sentence = NSTextField(wrappingLabelWithString: "Conversations in this space couldn’t be loaded.")
        sentence.font = .systemFont(ofSize: 13)
        sentence.textColor = ink
        let notice = InlineNoticeView(sentence: sentence, tint: ink, placement: .retry, actions: [retry]) { retries += 1 }
        let measure = size.width - 16
        let noticeHeight = notice.height(forWidth: measure)
        let failureLayout = SidebarViewportLayout(in: CGRect(origin: .zero, size: size), headerHeight: layout.header.height, ruleHeight: 20,
            heldHeight: 0, footerHeight: 37, liveListHeight: 56, noticeHeight: noticeHeight + 4)
        notice.frame = CGRect(x: 8, y: failureLayout.notice.maxY - noticeHeight, width: measure, height: noticeHeight)
        field.addSubview(notice)
        scroll.frame = failureLayout.listFrame(endingIn: nil)
        let failure = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        try RowsGalleryArtifact.write(failure, named: "sidebar-scope-failed-keeps-conversations", appearance: appearance)
        retry.performClick(nil)
        let selectedWhileRefused = table.selectedRow
        let noticeHasOwnSpace = scroll.frame.maxY < notice.frame.minY
        notice.removeFromSuperview()
        scroll.frame = viewport
        let message = NSAttributedString(string: "No Conversations Tagged Reading", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
        let status = SidebarEmptyFilterView(heading: message, command: nil, buttonAppearance: nil)
        status.frame = viewport
        scroll.isHidden = true
        field.addSubview(status)
        let empty = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        try RowsGalleryArtifact.write(live, named: "sidebar-scoped-conversations", appearance: appearance)
        try RowsGalleryArtifact.write(empty, named: "sidebar-scoped-no-matches", appearance: appearance)

        // Assert
        #expect(layout.showsFooterRule && boundary.frame.maxY == viewport.minY)
        #expect(retries == 1 && selectedWhileRefused == 1 && noticeHasOwnSpace)
        #expect(scroll.scrollerStyle == .overlay && scroll.contentSize.width == size.width)
        #expect(table.selectedRow == 1 && table.numberOfRows == 4)
        #expect(status.frame == scroll.frame && heading.frame.minY > viewport.maxY)
        #expect(layout.listFrame(endingIn: 120...176).height == 120)
    }

    /// A plain document can scroll its choices without moving the field above the clip.
    @Test(arguments: [ComponentGalleryAppearance.light, .dark])
    func aChoiceDocumentScrollsUnderItsFixedEditor(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 270, height: 182)
        let (field, ink) = Self.field(appearance)
        let entry = NSTextField(string: "Reading")
        entry.frame = CGRect(x: 20, y: 134, width: 230, height: 32)
        field.addSubview(entry)
        let document = FlippedContainerView(frame: CGRect(x: 0, y: 0, width: size.width, height: 240))
        let options = ["Reading Circle", "Reading Plans", "Reading List", "Reading Room", "Reading Notes", "Reading Archive"]
        let labels = options.enumerated().map { index, name in
            let label = NSTextField(labelWithString: name)
            label.textColor = ink
            label.frame = CGRect(x: 24, y: 10 + CGFloat(index) * 39, width: 210, height: 20)
            document.addSubview(label)
            return label
        }
        let scroll = ListScrollView(frame: CGRect(x: 0, y: 0, width: size.width, height: 122))
        scroll.show(document)
        field.addSubview(scroll)
        let last = try #require(labels.last)

        // Act
        let start = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let initiallyClipped = !scroll.documentVisibleRect.intersects(last.frame)
        let entryFrame = entry.frame
        document.scrollToVisible(last.frame)
        let end = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        try RowsGalleryArtifact.write(start, named: "choice-document-start", appearance: appearance)
        try RowsGalleryArtifact.write(end, named: "choice-document-end", appearance: appearance)

        // Assert
        #expect(initiallyClipped)
        #expect(scroll.documentVisibleRect.contains(last.frame))
        #expect(scroll.contentSize.width == size.width)
        #expect(entry.frame == entryFrame && entry.stringValue == "Reading")
    }

    /// The offscreen examples use a whole pane surface in the requested platform appearance.
    private static func field(_ appearance: ComponentGalleryAppearance) -> (ActivityCardField, NSColor) {
        let dark = appearance == .dark || appearance == .increasedDark
        let fill = dark ? NSColor(white: 0.15, alpha: 1) : NSColor(white: 0.95, alpha: 1)
        return (ActivityCardField(fill: fill), dark ? .white : .black)
    }

    /// Supplies a handful of specimen rows to the native table without a store or account.
    private final class SpecimenRows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        /// The lines visible while the scope has results.
        private let names = ["General", "Reading group", "Announcements", "Reference"]
        /// The pane's resolved foreground.
        private let ink: NSColor

        /// Retains the label ink until the gallery is complete.
        init(ink: NSColor) { self.ink = ink }

        /// Four local conversation examples.
        func numberOfRows(in tableView: NSTableView) -> Int { names.count }

        /// An ordinary label in the conversation viewport.
        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let label = NSTextField(labelWithString: names[row])
            label.font = .systemFont(ofSize: 13)
            label.textColor = ink
            return label
        }
    }

    /// The no-match state shows the current filter's explanation and a working clear control at either sidebar width.
    @Test(arguments: [200.0, 288.0], ComponentGalleryAppearance.allCases)
    func aCheckedFilterRemainsClearableFromItsEmptyScope(width points: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: CGFloat(points), height: 240)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let fill = dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 0.95, alpha: 1)
        let pane = ActivityCardField(fill: fill)
        let title = NSTextField(labelWithString: "Reading circle")
        title.font = .systemFont(ofSize: 18, weight: .black)
        title.textColor = ink
        title.frame = CGRect(x: 18, y: 205, width: size.width - 36, height: 22)
        pane.addSubview(title)
        let sentence = "No conversations in this space are tagged Research."
        let heading = ContentStateView.styledText(sentence, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink], alignment: .center)
        var cleared = false
        let empty = SidebarEmptyFilterView(
            heading: heading, command: .init(pushTitle: "Clear filters") { cleared = true },
            buttonAppearance: NSAppearance(named: appearance.appearance), wrapsHeading: true)

        // Act
        empty.frame = CGRect(x: 0, y: 0, width: size.width, height: 190)
        pane.addSubview(empty)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try RowsGalleryArtifact.write(bitmap, named: "sidebar-scoped-filter-empty-\(Int(points))", appearance: appearance)
        let button = try #require(empty.button)
        button.performClick(nil)

        // Assert
        #expect(empty.accessibilityLabel() == sentence)
        #expect(empty.bounds.contains(button.frame))
        #expect(!button.isHidden && cleared)
    }
}
