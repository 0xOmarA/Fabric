import AppKit
import FabricComponents
import Testing

/// The old words fade at their original size while the new layout follows the moving divider.
@MainActor
struct RightCardTransitionGalleryTests {
    /// A collapsed conversation remains under the panel as it slides into the same space in either reading direction.
    @Test(arguments: [false, true])
    func theStackedCardRevealsAcrossTheOldConversation(rightToLeft: Bool) throws {
        // Arrange
        let frame = CGRect(x: 0, y: 0, width: 400, height: 180)
        let host = NSView(frame: frame)
        let split = NSView(frame: frame)
        let conversation = NSView(frame: frame)
        let thread = NSView(frame: frame)
        for view in [host, split, conversation, thread] { view.wantsLayer = true }
        conversation.layer?.backgroundColor = NSColor.white.cgColor
        thread.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.25, blue: 0.34, alpha: 1).cgColor
        let words = NSTextField(labelWithString: "Previous conversation")
        words.textColor = .black
        words.sizeToFit()
        words.frame.origin = CGPoint(x: 16, y: 146)
        conversation.addSubview(words)
        host.addSubview(split)
        split.addSubview(conversation)
        split.addSubview(thread)
        thread.isHidden = true
        let transition = RightCardTransition()
        defer { transition.cancel() }

        // Act
        transition.perform(
            opening: true, reduced: false, duration: 0.25, rightToLeft: rightToLeft, gutter: 0, split: split, host: host,
            conversation: conversation, conversationFill: conversation, side: thread, stackedWhenOpen: { true }
        ) {
            conversation.isHidden = true
            thread.isHidden = false
        }
        let cover = try #require(host.subviews.last?.layer)
        let width = try #require(cover.animation(forKey: "rightCard.bounds") as? CABasicAnimation)
        let position = try #require(cover.animation(forKey: "rightCard.position") as? CABasicAnimation)
        let threadSlide = try #require(thread.layer?.animation(forKey: "rightCard.position") as? CABasicAnimation)
        try FrameGalleryPicture.write(host, named: "right-card-stacked-\(rightToLeft)")

        // Assert
        #expect(conversation.isHidden && !thread.isHidden)
        #expect((width.fromValue as? CGRect)?.width == frame.width)
        #expect((width.toValue as? CGRect)?.width == 0)
        #expect((position.toValue as? CGPoint)?.x == (rightToLeft ? frame.maxX : frame.minX))
        #expect(width.duration == threadSlide.duration && position.duration == threadSlide.duration)
        #expect(cover.animation(forKey: "rightCard.opacity") == nil)
    }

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
        host.layer?.backgroundColor = NSColor(srgbRed: 0.22, green: 0.12, blue: 0.28, alpha: 1).cgColor
        fill.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        card.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.25, blue: 0.34, alpha: 1).cgColor
        let words = NSTextField(labelWithString: "The message under the reader stays at its reading position.")
        let thread = NSTextField(labelWithString: "Thread")
        thread.textColor = .white
        thread.sizeToFit()
        thread.frame.origin = CGPoint(x: 20, y: 760)
        card.addSubview(thread)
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
        if opening {
            try FrameGalleryPicture.write(host, named: "right-card-opening-\(reduced)")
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
            let copy = try #require(host.subviews.last)
            let fade = try #require(copy.layer?.animation(forKey: "rightCard.opacity") as? CABasicAnimation)
            #expect(fade.duration == 0.15)
            #expect(!copy.acceptsFirstResponder)
            #expect(sideLayer.animation(forKey: "rightCard.position") == nil)
            #expect(conversation.layer?.animation(forKey: "rightCard.bounds") == nil)
        } else {
            let outgoing = try #require(host.subviews.first(where: { $0 !== split }))
            let image = try #require(outgoing.subviews.first)
            let clip = try #require(outgoing.layer?.animation(forKey: "rightCard.bounds") as? CABasicAnimation)
            let fade = try #require(outgoing.layer?.animation(forKey: "rightCard.opacity") as? CABasicAnimation)
            let slideLayer = try (opening ? sideLayer : #require(host.subviews.last?.layer))
            let slide = try #require(slideLayer.animation(forKey: "rightCard.position") as? CABasicAnimation)
            let from = try #require(slide.fromValue as? CGPoint).x
            let distance = try (opening ? from - sideLayer.position.x : #require(slide.toValue as? CGPoint).x - from)
            #expect(outgoing.clipsToBounds)
            #expect(image.frame.width == oldWidth)
            #expect(image.bounds.width == oldWidth)
            #expect(!image.acceptsFirstResponder)
            #expect(image.frame.minY == 0)
            #expect(outgoing.frame.width == newWidth)
            #expect((clip.fromValue as? CGRect)?.width == oldWidth)
            #expect((fade.fromValue as? NSNumber)?.doubleValue == 1)
            #expect((fade.toValue as? NSNumber)?.doubleValue == 0)
            #expect(slide.duration == 0.25 && fade.duration == slide.duration && clip.duration == slide.duration)
            #expect(distance == cardWidth + 4)
        }
        if opening && !reduced {
            transition.cancel()
            try FrameGalleryPicture.write(host, named: "right-card-open-settled")
        }
    }
}
