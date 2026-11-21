import AppKit
import FabricComponents
import Testing

/// Shows the two new uses of the browser layout in light and dark.
@MainActor
struct ConversationBrowserLayoutGalleryTests {
    /// The listing and preview actions stay visible when the body scrolls.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func theHeaderAndActionStayVisibleAboveAndBelowTheScrollableBody(
        appearance: ComponentGalleryAppearance, compact: Bool
    ) throws {
        // Arrange
        let surface = AppKitFormSurface(radius: 0) { _ in (.windowBackgroundColor, nil, nil) }
        let heading = NSTextField(labelWithString: compact ? "Browse Public Rooms" : "Release planning")
        heading.font = .boldSystemFont(ofSize: 17)
        let header = AppKitFormLayout.column([heading], spacing: 0)
        header.heightAnchor.constraint(equalToConstant: 78).isActive = true
        let lines = (1...24).map { index in
            let line = NSTextField(labelWithString: compact ? "Conversation \(index)  ·  12 members" : "Member: weekly release notes, part \(index)")
            line.translatesAutoresizingMaskIntoConstraints = false
            line.heightAnchor.constraint(equalToConstant: 28).isActive = true
            return line
        }
        let column = AppKitFormLayout.column(lines, spacing: 8)
        let action = NSButton(title: compact ? "Open" : "Join", target: nil, action: nil)
        let band = NSView()
        band.translatesAutoresizingMaskIntoConstraints = false
        action.translatesAutoresizingMaskIntoConstraints = false
        band.addSubview(action)
        NSLayoutConstraint.activate([
            action.centerYAnchor.constraint(equalTo: band.centerYAnchor),
            action.trailingAnchor.constraint(equalTo: band.trailingAnchor, constant: -20),
        ])
        let scroll = SpaceBrowserLayout.install(in: surface, header: header, column: column, band: band)
        let size = compact ? CGSize(width: 392, height: 352) : CGSize(width: 1020, height: 620)
        NSLayoutConstraint.activate([
            surface.widthAnchor.constraint(equalToConstant: size.width),
            surface.heightAnchor.constraint(equalToConstant: size.height),
        ])

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in surface })
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let path = FileManager.default.temporaryDirectory.appending(path: "fabric-conversation-browser-\(compact)-\(appearance).png")
        try png.write(to: path)
        let headerFrame = header.frame
        let bandFrame = band.frame
        let last = try #require(lines.last)
        _ = last.scrollToVisible(last.bounds)

        // Assert
        #expect(headerFrame.maxY == scroll.frame.minY)
        #expect(bandFrame.minY == scroll.frame.maxY)
        #expect(bandFrame.maxY == size.height)
        #expect(bandFrame.height == 56)
        #expect(column.bounds.width == min(scroll.contentView.bounds.width - 40, 760))
        #expect(scroll.contentView.bounds.minY > 0)
        #expect(scroll.contentView.bounds.contains(last.convert(last.bounds, to: scroll.contentView)))
        #expect(header.frame == headerFrame && band.frame == bandFrame)
    }
}
