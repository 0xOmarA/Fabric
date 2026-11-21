import AppKit
import FabricComponents
import Testing

/// The Pins tab keeps its card measurements through loading, narrow columns and appearance changes.
@MainActor
struct PinnedMessagesGalleryTests {
    /// The card list while ready, resolving a pin or showing a failed refresh.
    enum Sample: CaseIterable, Sendable {
        /// Two readable messages.
        case readable
        /// A message and one resolving placeholder.
        case resolving
        /// The readable cards stay beside Retry.
        case failedRefresh
    }

    /// A resolving pin reserves its own row and a readable card gives its content 12 pt on every side.
    @Test(arguments: Sample.allCases, ComponentGalleryAppearance.allCases)
    func pinnedMessagesKeepTheirColumnAndPlaceholder(sample: Sample, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let resolving = sample == .resolving
        let size = CGSize(width: 352, height: sample == .failedRefresh ? 226 : 190)
        let dark = appearance == .dark || appearance == .increasedDark
        let field = dark ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1) : NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1)
        let fill = dark ? NSColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1) : .white
        let edge = appearance.increasedContrast ? NSColor.labelColor : .separatorColor
        let pane = PinnedMessagesPane(listLabel: "Pinned messages") { _ in field }
        let first = NSTextField(labelWithString: "Release checklist")
        let second = NSTextField(labelWithString: "Design review notes")
        let firstCard = PinnedMessageCard(message: first) { _ in (fill, edge) }
        let secondCard = PinnedMessageCard(message: second) { _ in (fill, edge) }
        pane.document.addSubview(firstCard)
        pane.document.addSubview(secondCard)
        var proposed = PinnedMessagesLayout(width: size.width, rightToLeft: false)
        first.frame = proposed.messageFrame(height: 22)
        second.frame = first.frame
        second.isHidden = resolving
        firstCard.frame = proposed.append(messageHeight: 22, visible: true)
        secondCard.frame = proposed.append(messageHeight: resolving ? nil : 22, visible: true)
        let shapes = PinnedMessagesLayout.skeleton()
        let picture = SkeletonPlaceholderShape(frame: CGRect(origin: shapes.picture, size: CGSize(width: 40, height: 40)), radius: 8)
        let bars = shapes.bars.map { SkeletonPlaceholderShape(frame: CGRect(x: $0.origin.x, y: $0.origin.y, width: $0.width, height: 8), radius: 4) }
        let placeholder = SkeletonPlaceholderView(shapes: [picture] + bars, fade: .none, label: "Loading", frame: .zero) { _ in field }
        secondCard.placeholder = resolving ? placeholder : nil
        if sample == .failedRefresh {
            let sentence = NSTextField(wrappingLabelWithString: "Couldn't read this conversation's pinned messages.")
            let retry = NSButton(title: "Try Again", target: nil, action: nil)
            retry.sizeToFit()
            pane.showRefreshNotice(InlineNoticeView(sentence: sentence, tint: .secondaryLabelColor, placement: .retry, actions: [retry]))
        }

        // Act
        pane.onLayout = { [weak pane] _ in
            guard let pane else { return }
            pane.document.frame = proposed.documentFrame(viewport: pane.scroll.contentSize)
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pane })
        try MessageGalleryPictures.save(bitmap, as: "pins-\(sample)-\(appearance)")

        // Assert
        #expect(bitmap.pixelsWide == 704)
        #expect(pane.document.accessibilityLabel() == "Pinned messages")
        #expect(firstCard.frame == CGRect(x: 20, y: 16, width: 312, height: 46))
        #expect(first.frame == CGRect(x: 12, y: 12, width: 288, height: 22))
        #expect(secondCard.frame == CGRect(x: 20, y: 70, width: 312, height: resolving ? 64 : 46))
        #expect(secondCard.accessibilityChildren()?.isEmpty == true)
        #expect(secondCard.subviews.contains { $0 === placeholder } == resolving)
        #expect(!resolving || placeholder.frame == secondCard.bounds)
        if sample == .failedRefresh {
            #expect(pane.refreshNotice?.frame.minY == pane.scroll.frame.maxY + 8)
            #expect(secondCard.frame.maxY <= pane.scroll.frame.maxY)
        }
    }
}
