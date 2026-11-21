import AppKit
import FabricComponents
import Testing

/// The old words fade at their original size while the new layout follows the moving divider.
@MainActor
struct RightCardTransitionGalleryTests {
    /// A remembered 650-point card slides open and closed, or crossfades under Reduce Motion.
    @Test(arguments: [false, true], [false, true])
    func theDividerSlidesAndTheTranscriptBlends(opening: Bool, reduced: Bool) throws {
        // Arrange
        let full: CGFloat = 1104
        let cardWidth: CGFloat = 650
        let oldWidth = opening ? full : full - cardWidth
        let newWidth = opening ? full - cardWidth : full
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 1440, height: 900))
        let split = NSView(frame: host.bounds)
        let conversation = NSView(frame: CGRect(x: 332, y: 0, width: oldWidth, height: 800))
        let fill = NSView(frame: conversation.bounds)
        let card = NSView(frame: CGRect(x: 332 + oldWidth, y: 0, width: opening ? 0 : cardWidth, height: 800))
        for view in [host, split, conversation, fill, card] { view.wantsLayer = true }
        let words = NSTextField(labelWithString: "The message under the reader stays at its reading position.")
        words.sizeToFit()
        words.frame.origin = CGPoint(x: 32, y: 400)
        fill.addSubview(words)
        host.addSubview(split)
        split.addSubview(conversation)
        conversation.addSubview(fill)
        split.addSubview(card)
        let window = NSWindow(contentRect: host.bounds, styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = host
        defer { withExtendedLifetime(window) {} }
        let transition = RightCardTransition()

        // Act
        transition.perform(
            opening: opening, reduced: reduced, duration: reduced ? 0.15 : 0.25, rightToLeft: false, gutter: 4, split: split, host: host,
            conversation: conversation, conversationFill: fill, side: card
        ) {
            conversation.frame.size.width = newWidth
            fill.frame = conversation.bounds
            card.frame = CGRect(x: 332 + newWidth, y: 0, width: opening ? cardWidth : 0, height: 800)
        }

        // Assert
        #expect(conversation.frame.width == newWidth)
        #expect(card.frame.width == (opening ? cardWidth : 0))
        let sideLayer = try #require(card.layer)
        defer {
            transition.cancel()
            #expect(host.subviews == [split])
            #expect(conversation.layer?.animation(forKey: "rightCard.bounds") == nil)
        }
        if reduced {
            let copy = try #require(host.subviews.last as? NSImageView)
            let fade = try #require(copy.layer?.animation(forKey: "rightCard.opacity") as? CABasicAnimation)
            #expect(fade.duration == 0.15)
            #expect(sideLayer.animation(forKey: "rightCard.position") == nil)
            #expect(conversation.layer?.animation(forKey: "rightCard.bounds") == nil)
        } else {
            let outgoing = try #require(host.subviews.first(where: { $0 !== split }))
            let image = try #require(outgoing.subviews.first as? NSImageView)
            let clip = try #require(outgoing.layer?.animation(forKey: "rightCard.bounds") as? CABasicAnimation)
            let fade = try #require(outgoing.layer?.animation(forKey: "rightCard.opacity") as? CABasicAnimation)
            let slideLayer = try (opening ? sideLayer : #require((host.subviews.last as? NSImageView)?.layer))
            let slide = try #require(slideLayer.animation(forKey: "rightCard.position") as? CABasicAnimation)
            let from = try #require(slide.fromValue as? CGPoint).x
            let distance = try (opening ? from - sideLayer.position.x : #require(slide.toValue as? CGPoint).x - from)
            #expect(outgoing.clipsToBounds)
            #expect(image.frame.width == oldWidth)
            #expect(image.image?.size.width == oldWidth)
            #expect(image.frame.minY == 0)
            #expect(outgoing.frame.width == newWidth)
            #expect((clip.fromValue as? CGRect)?.width == oldWidth)
            #expect((fade.fromValue as? NSNumber)?.doubleValue == 1)
            #expect((fade.toValue as? NSNumber)?.doubleValue == 0)
            #expect(slide.duration == 0.25 && fade.duration == slide.duration && clip.duration == slide.duration)
            #expect(distance == cardWidth + 4)
        }
    }
}
