import AppKit
import FabricComponents
import Foundation
import Testing

/// Checks the C41 native link's measured title, pointer cancellation and link role.
@MainActor
struct LinkButtonTests {
    /// An enabled hover underlines the same title. Disabling the action drops the underline without resizing it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func underlineChangesPixelsWithoutChangingTheTitleBox(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let link = GalleryLinkButton(title: "Open preferences", font: font)
        let size = link.intrinsicContentSize
        let measuredTitle = NSAttributedString(string: "Open preferences", attributes: [.font: font]).size()
        let expectedDisabled = NSAttributedString(string: "Open preferences", attributes: [.font: font, .foregroundColor: NSColor.blue])

        // Act
        let rest = try Self.pixels(of: link, size: size, appearance: appearance)
        link.presentation.setHovered(true, on: link)
        let hover = try Self.pixels(of: link, size: size, appearance: appearance)
        link.isEnabled = false
        let disabled = link.attributedTitle
        link.isEnabled = true
        let resumed = try Self.pixels(of: link, size: size, appearance: appearance)
        link.presentation.setUnderlinedAtRest(true, on: link)
        let persistent = try Self.pixels(of: link, size: size, appearance: appearance)

        // Assert
        #expect(rest != hover && resumed == rest && persistent == hover)
        #expect(disabled.isEqual(to: expectedDisabled) && !link.presentation.isHovered)
        #expect(size == CGSize(width: measuredTitle.width.rounded(.up), height: measuredTitle.height.rounded(.up)))
        #expect(link.intrinsicContentSize == size)
        #expect(link.accessibilityRole() == .link && link.cell?.accessibilityRole() == .link)
    }

    /// A status remedy reserves its 16 pt target and stays underlined until it is disabled.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func statusLinkKeepsItsTargetAndRestUnderline(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 11, weight: .bold)
        let link = GalleryLinkButton(title: "Verify this Mac", font: font, role: .status)
        link.presentation.setUnderlinedAtRest(true, on: link)
        let size = link.intrinsicContentSize
        let local = link.acceptsFirstMouse(for: nil)

        // Act
        let rest = try Self.pixels(of: link, size: size, appearance: appearance)
        link.isEnabled = false
        let disabled = try Self.pixels(of: link, size: size, appearance: appearance)
        link.isEnabled = true
        let restored = try Self.pixels(of: link, size: size, appearance: appearance)

        // Assert
        #expect(size.height == 16 && size == link.intrinsicContentSize)
        #expect(local && link.cell?.accessibilityRole() == .link)
        #expect(rest != disabled && rest == restored)
    }

    /// Releasing outside the link or disabling while it is pressed cancels the native target action.
    @Test(arguments: [true, false])
    func pointerReleaseFiresOnlyInsideAnAvailableLink(takesFirstClick: Bool) throws {
        // Arrange
        let counter = LinkTarget()
        let link = GalleryLinkButton(title: "Open preferences", font: .systemFont(ofSize: 13), reach: takesFirstClick ? .local : .shared)
        link.target = counter
        link.action = #selector(LinkTarget.open(_:))
        let press = try Self.event(.leftMouseDown, at: CGPoint(x: 3, y: 3))
        let outside = try Self.event(.leftMouseUp, at: CGPoint(x: 3, y: -3))
        let inside = try Self.event(.leftMouseUp, at: CGPoint(x: 3, y: 3))
        _ = NSApplication.shared

        // Act
        let local = link.acceptsFirstMouse(for: nil)
        link.mouseDown(with: press)
        let underlineWhilePressed = link.presentation.isPressed && link.presentation.isUnderlined
        link.mouseUp(with: outside)
        let cancelled = counter.opens
        link.mouseDown(with: press)
        link.isEnabled = false
        link.mouseUp(with: inside)
        let disabled = counter.opens
        link.isEnabled = true
        link.mouseDown(with: press)
        link.mouseUp(with: inside)

        // Assert
        #expect(local == takesFirstClick && underlineWhilePressed)
        #expect(cancelled == 0 && disabled == 0 && counter.opens == 1)
        #expect(!link.presentation.isPressed && !link.presentation.isUnderlined)
    }

    /// The trailing image fits after the title and is aligned to the cap centre.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func trailingImageFitsAfterTheTitle(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let image = NSImage(size: CGSize(width: 8, height: 6), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let plain = GalleryLinkButton(title: "Options", font: font)
        let indicated = GalleryLinkButton(title: "Options", font: font, symbol: image)

        // Act
        let size = indicated.intrinsicContentSize
        let bitmap = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in indicated }
        let title = try AttributedString(indicated.attributedTitle, including: \.appKit)
        let attachment = try #require(title.runs.last?.appKit.attachment)

        // Assert
        #expect(size.width >= plain.intrinsicContentSize.width + 8 && size.height == plain.intrinsicContentSize.height)
        #expect(bitmap != nil && attachment.bounds.size == image.size)
        #expect(abs(attachment.bounds.midY - font.capHeight / 2) <= 0.5)
    }

    /// Captures the actual native link face without the desktop or the window server pointer.
    private static func pixels(of link: NSButton, size: CGSize, appearance: ComponentGalleryAppearance) throws -> Data {
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in link })
        return try #require(bitmap.cgImage?.dataProvider?.data as Data?)
    }

    /// Sends pointer positions directly to the offscreen control's handlers.
    private static func event(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
    }
}

/// Mounts the same complete link presentation on a native action button.
private final class GalleryLinkButton: ActionButtonView {
    /// Holds the renderer and link state used by the production adapter.
    let presentation: LinkButtonPresentation

    /// Supplies a deterministic link palette and glyph to native AppKit.
    init(title: String, font: NSFont, symbol: NSImage? = nil, reach: ActionButtonReach = .local, role: LinkButtonPresentation.Role = .content) {
        presentation = LinkButtonPresentation(font: font, showsUnderlineAtRest: false, role: role, ink: { .blue }, trailingImage: { _ in symbol })
        super.init(frame: .zero)
        presentation.install(on: self, title: title, reach: reach)
    }

    /// Gallery links are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Applies enabled changes to the production presentation.
    override var isEnabled: Bool {
        didSet { presentation.updateAvailability(on: self) }
    }

    /// Sends a native pointer press to the production presentation.
    override func mouseDown(with event: NSEvent) {
        presentation.beginPress(on: self)
    }

    /// Sends a native release and its position to the production presentation.
    override func mouseUp(with event: NSEvent) {
        presentation.releasePress(on: self, at: event.locationInWindow)
    }

    /// Measures through the production presentation.
    override var intrinsicContentSize: CGSize {
        presentation.intrinsicSize(for: self)
    }
}

/// Records native target-action delivery from an offscreen link.
@MainActor
private final class LinkTarget: NSObject {
    /// The number of times the window-local action ran.
    private(set) var opens = 0

    /// The installed native action.
    @objc func open(_ sender: Any?) {
        opens += 1
    }
}
