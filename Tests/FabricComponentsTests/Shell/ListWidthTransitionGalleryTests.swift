import AppKit
import FabricComponents
import Testing

/// The list and conversation edges start and finish together while the destination list is on screen.
@MainActor
struct ListWidthTransitionGalleryTests {
    /// Tests the normal Home to DMs width change and the reverse with two independently dragged widths.
    @Test(arguments: [false, true], [false, true])
    func theListAndConversationShareTheMovingDivider(widening: Bool, reduced: Bool) throws {
        // Arrange
        let oldWidth: CGFloat = widening ? 260 : 420
        let newWidth: CGFloat = widening ? 380 : 200
        let fullWidth: CGFloat = 1368
        let host = NSView(frame: CGRect(x: 0, y: 0, width: fullWidth, height: 800))
        let list = NSView(frame: CGRect(x: 0, y: 0, width: oldWidth, height: 800))
        let conversation = NSView(frame: CGRect(x: oldWidth, y: 0, width: fullWidth - oldWidth, height: 800))
        let fill = NSView(frame: conversation.bounds)
        for view in [host, list, conversation, fill] { view.wantsLayer = true }
        list.layer?.backgroundColor = NSColor.systemPurple.cgColor
        fill.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        host.addSubview(list)
        host.addSubview(conversation)
        conversation.addSubview(fill)
        let transition = ListWidthTransition()
        var applied = 0

        // Act
        transition.perform(reduced: reduced, duration: 0.25, host: host, list: list, conversation: conversation, conversationFill: fill) {
            applied += 1
            list.frame.size.width = newWidth
            conversation.frame = CGRect(x: newWidth, y: 0, width: fullWidth - newWidth, height: 800)
            fill.frame = conversation.bounds
        }
        if !reduced {
            try FrameGalleryPicture.write(host, named: "list-width-\(widening)")
        }

        // Assert
        #expect(applied == 1)
        #expect(list.frame.width == newWidth)
        #expect(list.frame.maxX == conversation.frame.minX)
        #expect(conversation.frame.maxX == fullWidth)
        if reduced {
            #expect(list.layer?.animation(forKey: "listWidth.bounds") == nil)
            #expect(conversation.layer?.animation(forKey: "listWidth.position") == nil)
        } else {
            let listLayer = try #require(list.layer)
            let conversationLayer = try #require(conversation.layer)
            #expect(try Self.initialHorizontalRange(listLayer) == 0...oldWidth)
            #expect(try Self.initialHorizontalRange(conversationLayer) == oldWidth...fullWidth)
        }
    }

    /// Reads the two authored animations as the view's first horizontal frame.
    private static func initialHorizontalRange(_ layer: CALayer) throws -> ClosedRange<CGFloat> {
        let bounds = try #require(layer.animation(forKey: "listWidth.bounds") as? CABasicAnimation)
        let position = try #require(layer.animation(forKey: "listWidth.position") as? CABasicAnimation)
        #expect(bounds.duration == 0.25)
        #expect(position.duration == bounds.duration)
        let width = try #require(bounds.fromValue as? CGRect).width
        let middle = try #require(position.fromValue as? CGPoint).x
        let left = middle - width * layer.anchorPoint.x
        return left...(left + width)
    }
}
