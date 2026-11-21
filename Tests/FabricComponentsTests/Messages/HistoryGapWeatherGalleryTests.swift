import AppKit
import FabricComponents
import Testing

/// C47 keeps the history reason and retry separate in the native gap's measured bounds.
struct HistoryGapWeatherGalleryTests {
    /// A long reason can shorten while a complete retry and its 13 pt glyph fit inside the capsule.
    @Test func aWarningAndRetryRetainTheirOwnSpace() {
        // Arrange
        let lane = CGRect(x: 0, y: 0, width: 220, height: 46)

        // Act
        let layout = HistoryGapWeather(in: lane, reasonWidth: 400, actionWidth: 53)

        // Assert
        #expect(layout.pill == CGRect(x: 0, y: 11, width: 220, height: 24))
        #expect(layout.warning.size == CGSize(width: 13, height: 13))
        #expect(layout.reason.minX == layout.warning.maxX + 6)
        #expect(layout.retry.minX == layout.reason.maxX + 8 && layout.retry.size == CGSize(width: 57, height: 24))
        #expect(layout.retry.maxX == 208 && !layout.reason.intersects(layout.retry))
    }

    /// Shows the measured warning, muted reason and distinct native action together.
    @MainActor
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func failedGapKeepsItsReasonAndRetryApart(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 300, height: 46)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let reasonText = "Couldn't load messages."
        let actionText = "Try Again"
        let font = NSFont.systemFont(ofSize: 13)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let geometry = HistoryGapWeather(
            in: host.bounds,
            reasonWidth: ceil((reasonText as NSString).size(withAttributes: attributes).width),
            actionWidth: ceil((actionText as NSString).size(withAttributes: attributes).width))
        let card = NSView(frame: geometry.pill)
        let reason = NSTextField(labelWithString: reasonText)
        let icon = try #require(NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil))
        let warning = NSImageView(image: icon)
        let retry = NSButton(title: actionText, target: nil, action: nil)

        // Act
        card.wantsLayer = true
        let dark = appearance == .dark || appearance == .increasedDark
        card.layer?.backgroundColor = NSColor(white: dark ? 0.15 : 0.96, alpha: 1).cgColor
        card.layer?.cornerRadius = geometry.pill.height / 2
        reason.font = font
        reason.textColor = .secondaryLabelColor
        reason.frame = geometry.reason
        warning.frame = geometry.warning
        warning.contentTintColor = .secondaryLabelColor
        retry.isBordered = false
        retry.attributedTitle = NSAttributedString(
            string: actionText, attributes: [.font: font, .foregroundColor: NSColor.linkColor])
        retry.frame = geometry.retry
        for view in [card, warning, reason, retry] { host.addSubview(view) }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        if let output = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"] {
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            let filename = "history-gap-retry-\(appearance.appearance.rawValue).png"
            try data.write(to: URL(fileURLWithPath: output).appendingPathComponent(filename))
        }

        // Assert
        #expect(bitmap.pixelsWide == 600)
        #expect(card.frame.contains(warning.frame) && card.frame.contains(retry.frame))
        #expect(reason.frame.maxX < retry.frame.minX)
    }
}
