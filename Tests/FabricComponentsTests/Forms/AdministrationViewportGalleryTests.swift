import AppKit
import FabricComponents
import Testing

/// The same sessions viewport can fit a short body or keep a long device list inside a small parent window.
@MainActor
struct AdministrationViewportGalleryTests {
    /// Eighteen connections keep the last line reachable without moving the heading or the footer.
    @Test(arguments: ComponentGalleryAppearance.allCases, [2, 18])
    func sessionsFitTheHeightOfTheParent(appearance: ComponentGalleryAppearance, count: Int) throws {
        // Arrange
        _ = NSApplication.shared
        let height: CGFloat = 480
        let width: CGFloat = 432
        let chrome: CGFloat = 132
        let body = AppKitFormViewport(spacing: 0)
        body.sheetChromeHeight = chrome
        let entries = (1...count).map(Self.connection)
        let heading = NSTextField(labelWithString: "Server Administration")
        heading.font = .boldSystemFont(ofSize: 22)
        let notice = NSTextField(labelWithString: "Only administrators of example.org can see this.")
        let done = ContentButtonView(.title("Done", .systemFont(ofSize: 13, weight: .semibold)),
                                     metrics: .init(height: 30, radius: 6, padding: 12, outlineWidth: 0, fixedWidth: 94)) { _, _, _ in
            ContentButtonColours(fill: .systemGreen, ink: .white)
        }
        done.keyEquivalent = "\r"
        let card = NSView()
        FormGalleryBackdrop.show(behind: card, appearance: appearance)
        for item in [heading, body, notice, done] as [NSView] { card.addSubview(item) }

        body.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 24),
            body.widthAnchor.constraint(equalToConstant: width),
            body.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -72),
        ])

        // Act
        body.show(entries, parentHeight: height)
        let openedHeight = body.visibleHeight
        let size = CGSize(width: 480, height: chrome + openedHeight)
        heading.frame = CGRect(x: 24, y: size.height - 49, width: width, height: 26)
        notice.frame = CGRect(x: 24, y: 50, width: width, height: 17)
        done.frame = CGRect(x: 362, y: 14, width: 94, height: 30)
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(picture, named: "administration-sessions-\(appearance)-\(count)")
        let document = try #require(body.documentView)
        body.contentView.scroll(to: CGPoint(x: 0, y: max(0, document.frame.height - openedHeight)))
        body.reflectScrolledClipView(body.contentView)
        let last = try #require(entries.last)
        let visible = document.visibleRect
        let footerFrame = done.frame

        // Assert
        #expect(size.height <= floor(height * 0.8))
        #expect(body.rows.count == count)
        #expect(visible.intersects(last.convert(last.bounds, to: document)))
        #expect(done.frame == footerFrame && done.frame.maxY < body.frame.minY)
        #expect(heading.frame.minY > body.frame.maxY)
        let lines = entries.compactMap { $0 as? AppKitFormMetadataView }.flatMap { [$0.heading, $0.activity].compactMap { $0 } }
        #expect(lines.count == 2 * count)
        #expect(lines.allSatisfy { GalleryInk.trailingExtent(of: $0) >= $0.attributedStringValue.size().width - 2 })
    }

    /// Full and sparse rows keep clipped values available through their tooltips and VoiceOver.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func sessionsExposeTheCompleteAddressAndAgent(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let address = "2001:0db8:85a3:0000:0000:8a2e:0370:7334"
        let seen = "Last seen 2 hours ago"
        let agent = "FabricClient/6.0 desktop session on macOS 26.1 (English, independent connection 456)"
        let full = Self.metadata(address, date: seen, detail: agent)
        let agentOnly = Self.metadata(address, date: nil, detail: agent)
        let addressOnly = Self.metadata(address, date: nil, detail: nil)
        let rows = [full, agentOnly, addressOnly]
        let column = AppKitFormLayout.column(rows, spacing: 8)
        let card = NSView()
        card.addSubview(column)
        FormGalleryBackdrop.show(behind: card, appearance: appearance)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            column.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
        ])

        // Act
        NSLayoutConstraint.activate(rows.map { $0.widthAnchor.constraint(equalTo: column.widthAnchor) })
        let picture = try #require(ComponentGallery.bitmap(size: CGSize(width: 246, height: 148), appearance: appearance) { _ in card })
        try FrameGalleryPicture.write(picture, named: "administration-session-metadata-\(appearance)")

        // Assert
        #expect(full.heading.lineBreakMode == .byTruncatingMiddle && full.detail?.lineBreakMode == .byTruncatingMiddle)
        #expect(abs(full.heading.alignmentRect(forFrame: full.heading.frame).width - 222) <= 1)
        let detailWidth = full.detail.map { $0.alignmentRect(forFrame: $0.frame).width } ?? 0
        #expect(abs(detailWidth - 222) <= 1)
        #expect(full.heading.toolTip == address && full.detail?.toolTip == agent)
        #expect(full.accessibilityLabel() == [address, seen, agent].joined(separator: ", "))
        #expect(agentOnly.activity == nil && agentOnly.detail?.stringValue == agent)
        #expect(agentOnly.detail?.font == full.detail?.font)
        #expect(addressOnly.activity == nil && addressOnly.detail == nil)
        #expect(full.fittingSize.height > agentOnly.fittingSize.height && agentOnly.fittingSize.height > addressOnly.fittingSize.height)
    }

    /// The same connection row shown in the live sheet.
    private static func connection(_ number: Int) -> NSView {
        metadata("Connection \(number)", date: "Seen today at 10:20", detail: "Desktop client")
    }

    /// Builds a row with the standard title and metadata roles.
    private static func metadata(_ title: String, date: String?, detail: String?) -> AppKitFormMetadataView {
        AppKitFormMetadataView(title: title, date: date, detail: detail, titleFont: .boldSystemFont(ofSize: 15), detailFont: .systemFont(ofSize: 13),
                               ink: .labelColor, detailInk: .secondaryLabelColor)
    }
}
