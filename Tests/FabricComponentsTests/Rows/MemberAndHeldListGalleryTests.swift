import AppKit
import FabricComponents
import Testing

/// The summary columns retain their captions and the recovery rows leave a scrollable conversation list.
@MainActor
struct MemberAndHeldListGalleryTests {
    /// A short pane can show a health footer and live conversations while every held action remains reachable.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func heldActionsLeaveRoomForConversations(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 260, height: 480)
        let field = Self.field(appearance)
        let ink = Self.ink(appearance)
        let held = SidebarHeldRows(frame: .zero)
        let headerHeight: CGFloat = 70
        let titleBand: CGFloat = 34
        let footerHeight: CGFloat = 45
        let liveHeight: CGFloat = 56
        let bottom = footerHeight + SidebarFooterEdge.reserve
        let available = size.height - titleBand - headerHeight - bottom
        var selected: [String] = []
        let rows = (1...13).map { number in
            Self.heldRow(number, appearance: appearance) { selected.append($0) }
        }
        held.show(rows)

        // Act
        let height = SidebarHeldRows.visibleHeight(requested: held.idealHeight, available: available, liveList: liveHeight)
        held.frame = CGRect(x: 0, y: bottom + available - height, width: size.width, height: height)
        field.addSubview(held)
        let edge = SidebarFooterEdge(ink: { _ in ink.withAlphaComponent(0.18) })
        edge.frame = CGRect(x: 0, y: bottom - SidebarFooterEdge.ruleHeight, width: size.width, height: SidebarFooterEdge.ruleHeight)
        field.addSubview(edge)
        Self.addLabel("example.org", at: CGRect(x: 16, y: size.height - titleBand - 44, width: 190, height: 26), to: field, ink: ink, size: 18, weight: .bold)
        Self.addLabel("Rooms", at: CGRect(x: 16, y: bottom + 28, width: 180, height: 22), to: field, ink: ink, weight: .semibold)
        Self.addLabel("General", at: CGRect(x: 16, y: bottom, width: 180, height: 22), to: field, ink: ink)
        Self.addLabel("Offline. Reconnecting…", at: CGRect(x: 16, y: 12, width: 228, height: 22), to: field, ink: Self.failure(appearance))
        let firstImage = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let scroller = try #require(held.subviews.first as? NSScrollView)
        let firstClip = scroller.documentVisibleRect
        scroller.contentView.scroll(to: CGPoint(x: 0, y: held.idealHeight - height))
        scroller.reflectScrolledClipView(scroller.contentView)
        let lastImage = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let lastClip = scroller.documentVisibleRect
        let first = try #require(rows.first)
        let last = try #require(rows.last)
        last.secondButton?.performClick(nil)
        last.trailingButton.performClick(nil)
        first.open?.performClick(nil)
        try RowsGalleryArtifact.write(firstImage, named: "held-conversations-top", appearance: appearance)
        try RowsGalleryArtifact.write(lastImage, named: "held-conversations-end", appearance: appearance)

        // Assert
        #expect(held.idealHeight == 13 * SidebarActionRow.height)
        #expect(height < held.idealHeight && scroller.hasVerticalScroller)
        #expect(held.frame.minY - bottom >= liveHeight)
        #expect(height.truncatingRemainder(dividingBy: SidebarActionRow.height) == 0)
        #expect(firstClip.contains(first.frame) && !firstClip.contains(last.frame))
        #expect(lastClip.contains(last.frame))
        let create = try #require(last.secondButton)
        #expect(last.title.frame.maxX < create.frame.minX && create.frame.maxX < last.trailingButton.frame.minX)
        #expect(last.title.toolTip == "Not created: Reading room 13")
        #expect((last.title as? NSTextField)?.stringValue == "Room 13")
        #expect(selected == ["create 13", "delete 13", "open 1"])
    }

    /// Both membership states use the same columns, and roster emphasis has its own measured plate.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func memberCoverageAndMembershipKeepIndependentMeasure(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 260, height: 122)
        let field = Self.field(appearance)
        let ink = Self.ink(appearance)
        let coverage = NSView()
        let table = NSTableView()
        let pane = MemberListPane(table: table, status: coverage) { frame in
            if coverage.subviews.isEmpty {
                Self.addLabel("Loading all members", at: frame, to: coverage, ink: ink.withAlphaComponent(0.72), size: 12)
            }
        }
        let roster = RosterStamp(ink: ink)
        pane.frame = CGRect(origin: .zero, size: size)
        pane.showsCoverage = true
        field.addSubview(pane)

        // Act
        for (index, words) in [("@calendar-and-reading:example.org", ""), ("@riverside:example.org", "Invited")].enumerated() {
            let frame = CGRect(x: 0, y: 34 + CGFloat(1 - index) * MemberRowLayout.summaryHeight, width: size.width, height: MemberRowLayout.summaryHeight)
            let columns = MemberRowLayout.summary(in: frame, inset: 12, gap: 4)
            Self.addLabel(words.0, at: columns.name, to: pane, ink: ink)
            let caption = Self.addLabel(words.1, at: columns.caption, to: pane, ink: ink.withAlphaComponent(0.72))
            caption.alignment = .right
        }
        roster.frame = CGRect(x: 0, y: 0, width: size.width, height: 34)
        Self.addLabel("@lakeshore:example.org", at: CGRect(x: 18, y: 8, width: 220, height: 18), to: roster, ink: ink)
        pane.addSubview(roster)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        try RowsGalleryArtifact.write(bitmap, named: "member-summary-and-focused-roster", appearance: appearance)

        // Assert
        let columns = MemberRowLayout.summary(in: CGRect(x: 0, y: 0, width: size.width, height: MemberRowLayout.summaryHeight), inset: 12, gap: 4)
        #expect(columns.name.maxX + 4 == columns.caption.minX)
        #expect(columns.caption.width == 72)
        #expect(coverage.frame.maxY == size.height && coverage.frame.height == 22)
        #expect(coverage.subviews.count == 1)
    }

    /// A complete root in the requested appearance, including the background behind native controls.
    private static func field(_ appearance: ComponentGalleryAppearance) -> ActivityCardField {
        ActivityCardField(fill: dark(appearance) ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.97, alpha: 1))
    }

    /// Resolved ink for the gallery fixture.
    private static func ink(_ appearance: ComponentGalleryAppearance) -> NSColor {
        dark(appearance) ? .white : .black
    }

    /// Resolved failure ink for the gallery fixture.
    private static func failure(_ appearance: ComponentGalleryAppearance) -> NSColor {
        dark(appearance) ? NSColor(red: 1, green: 0.48, blue: 0.52, alpha: 1) : NSColor(red: 0.67, green: 0.13, blue: 0.19, alpha: 1)
    }

    /// Both dark appearances use the same layout and distinct platform rendering contexts.
    private static func dark(_ appearance: ComponentGalleryAppearance) -> Bool {
        appearance == .dark || appearance == .increasedDark
    }

    /// A held draft at the top and held rooms with their separate recovery controls after it.
    private static func heldRow(_ number: Int, appearance: ComponentGalleryAppearance, onAction: @escaping (String) -> Void) -> SidebarActionRow {
        let room = number != 1
        let caption = room ? "Not created: Reading room \(number)" : "Not sent: a message to @notes:example.org"
        let open: SidebarActionRow.Command? = room ? nil : .init(title: caption, spoken: caption) { onAction("open \(number)") }
        let create: SidebarActionRow.Command? = room ? .init(title: "Create Now", spoken: "Create Reading room \(number)") { onAction("create \(number)") } : nil
        let delete = SidebarActionRow.Command(title: "Delete", spoken: "Delete held item \(number)") { onAction("delete \(number)") }
        let link = dark(appearance) ? NSColor(red: 0.61, green: 0.72, blue: 1, alpha: 1) : NSColor(red: 0.19, green: 0.30, blue: 0.72, alpha: 1)
        return SidebarActionRow(
            caption: caption, compactCaption: room ? "Room \(number)" : "@notes:example.org",
            captionFont: .systemFont(ofSize: 13), captionInk: failure(appearance), open: open,
            glyph: room ? nil : NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: nil), glyphInk: failure(appearance),
            trailing: delete, second: create, actionFont: .systemFont(ofSize: 13), actionInk: link)
    }

    /// The specimen's native labels occupy the rectangles supplied by the components.
    @discardableResult private static func addLabel(
        _ words: String, at frame: CGRect, to host: NSView, ink: NSColor, size: CGFloat = 13, weight: NSFont.Weight = .regular
    ) -> NSTextField {
        let label = NSTextField(labelWithString: words)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = ink
        label.lineBreakMode = .byTruncatingTail
        label.frame = frame
        host.addSubview(label)
        return label
    }

    /// A focused roster row uses the same plate as the application binding.
    private final class RosterStamp: NSView {
        /// The current appearance's ink supplies the gallery's focus fill.
        private let ink: NSColor

        /// Builds one focused row.
        init(ink: NSColor) {
            self.ink = ink
            super.init(frame: .zero)
        }

        /// The gallery constructs the row from code.
        required init?(coder: NSCoder) { nil }

        /// Draws the actual roster plate below the specimen's text.
        override func draw(_ dirtyRect: CGRect) {
            MemberRowLayout.drawRosterPlate(in: bounds, inset: 12, verticalInset: 2, radius: 8, colour: ink.withAlphaComponent(0.14))
        }
    }
}
