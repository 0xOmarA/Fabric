import AppKit
import FabricComponents
import Testing

/// The outbound picture takes the place of an incoming target until its conversation is ready.
@MainActor
struct ConversationTransitionCoverGalleryTests {
    /// A transparent area of the snapshot still hides every pixel of the new title below it.
    @Test(arguments: [ComponentGalleryAppearance.light, .dark])
    func theFrozenHeaderRemainsOpaqueBeforeTheSwitch(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 220, height: 70)
        let backing: NSColor = appearance == .dark ? .black : .white
        let ink: NSColor = appearance == .dark ? .white : .black
        let oldFrame = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let old = NSView()
            let title = NSTextField(labelWithString: "Previous room")
            title.font = .systemFont(ofSize: 16, weight: .semibold)
            title.textColor = ink
            title.frame = CGRect(x: 20, y: 32, width: 160, height: 24)
            old.addSubview(title)
            return old
        })
        let picture = NSImage(size: size)
        picture.addRepresentation(oldFrame)
        let cover = ConversationTransitionCover(frame: CGRect(origin: .zero, size: size), backing: backing)
        cover.image = picture

        // Act
        let rendered = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let pane = ActivityCardField(fill: .systemRed)
            pane.frame = CGRect(origin: .zero, size: size)
            let incoming = NSTextField(labelWithString: "Incoming room")
            incoming.font = .systemFont(ofSize: 16, weight: .semibold)
            incoming.textColor = .systemYellow
            incoming.frame = CGRect(x: 20, y: 32, width: 160, height: 24)
            pane.addSubview(incoming)
            pane.addSubview(cover)
            return pane
        })
        try FrameGalleryPicture.write(oldFrame, named: "conversation-source-header-\(appearance)")
        try FrameGalleryPicture.write(rendered, named: "conversation-opaque-header-\(appearance)")
        let source = try GalleryPixels(oldFrame)
        let pixels = try GalleryPixels(rendered)
        let background = pixels.colour(x: 401, y: 70)
        let backgroundChannel: CGFloat = appearance == .dark ? 0 : 1
        let inkChannel = 1 - backgroundChannel
        let sourceHasTitle = (0..<source.height).contains { y in
            (40..<320).contains { x in source.colour(x: x, y: y).alphaComponent > 0.95 }
        }
        let oldTitleSurvives = (0..<pixels.height).contains { y in
            (40..<320).contains { x in
                let after = pixels.colour(x: x, y: y)
                return abs(after.redComponent - inkChannel) < 0.05 && abs(after.greenComponent - inkChannel) < 0.05
                    && abs(after.blueComponent - inkChannel) < 0.05
            }
        }

        // Assert
        #expect(cover.frame == CGRect(origin: .zero, size: size))
        #expect(sourceHasTitle)
        #expect(source.colour(x: 401, y: 70).alphaComponent == 0)
        #expect(background.alphaComponent == 1)
        #expect(abs(background.redComponent - backgroundChannel) <= 1 / 255)
        #expect(abs(background.greenComponent - backgroundChannel) <= 1 / 255)
        #expect(abs(background.blueComponent - backgroundChannel) <= 1 / 255)
        #expect(oldTitleSurvives)
    }

    /// A click and keyboard focus stop at the cover while the hidden controls are absent from accessibility.
    @Test func theCoverOwnsInteractionWhileItShows() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        let pane = NSView(frame: CGRect(x: 0, y: 0, width: 640, height: 400))
        let target = CoverFocusTarget(frame: CGRect(x: 20, y: 20, width: 110, height: 40))
        let cover = ConversationTransitionCover(frame: pane.bounds)
        cover.image = NSImage(size: pane.bounds.size, flipped: false) { bounds in
            NSColor.white.setFill()
            bounds.fill()
            ("Previous conversation" as NSString).draw(at: CGPoint(x: 28, y: 320), withAttributes: [
                .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.black,
            ])
            return true
        }
        let point = CGPoint(x: 40, y: 35)
        let incoming = CoverFocusTarget(frame: CGRect(x: 150, y: 20, width: 110, height: 40))
        pane.addSubview(target)
        pane.addSubview(incoming)
        window.contentView = pane
        window.makeFirstResponder(target)

        // Act
        cover.cover(pane, in: window)
        let hit = pane.hitTest(point)
        let focused = window.firstResponder
        let hidden = pane.isAccessibilityHidden()
        let focusDeferred = cover.deferFocus(incoming)
        try FrameGalleryPicture.write(pane, named: "conversation-switch-cover")
        cover.lift()

        // Assert
        #expect(hit === cover)
        #expect(focused === cover)
        #expect(hidden)
        #expect(pane.hitTest(point) === target)
        #expect(focusDeferred && window.firstResponder === incoming)
        #expect(!pane.isAccessibilityHidden())
    }
}

/// A key target whose focus is independent of the user's Full Keyboard Access preference.
private final class CoverFocusTarget: NSView {
    /// This stand-in always accepts keyboard focus.
    override var acceptsFirstResponder: Bool { true }
}
