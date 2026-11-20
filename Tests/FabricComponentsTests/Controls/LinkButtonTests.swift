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
        let link = LinkButtonView(title: "Open preferences", font: font, showsUnderlineAtRest: false, ink: { .blue })
        let size = link.intrinsicContentSize
        let measuredTitle = NSAttributedString(string: "Open preferences", attributes: [.font: font]).size()
        let expectedDisabled = NSAttributedString(string: "Open preferences", attributes: [.font: font, .foregroundColor: NSColor.blue])

        // Act
        let rest = try Self.pixels(of: link, size: size, appearance: appearance)
        link.setLinkHovered(true)
        let hover = try Self.pixels(of: link, size: size, appearance: appearance)
        link.isEnabled = false
        let disabled = link.attributedTitle
        link.isEnabled = true
        let resumed = try Self.pixels(of: link, size: size, appearance: appearance)
        link.showsUnderlineAtRest = true
        let persistent = try Self.pixels(of: link, size: size, appearance: appearance)

        // Assert
        #expect(rest != hover && resumed == rest && persistent == hover)
        #expect(disabled.isEqual(to: expectedDisabled) && !link.isHovered)
        #expect(size == CGSize(width: measuredTitle.width.rounded(.up), height: measuredTitle.height.rounded(.up)))
        #expect(link.intrinsicContentSize == size)
        #expect(link.accessibilityRole() == .link && link.cell?.accessibilityRole() == .link)
    }

    /// Releasing outside the link or disabling while it is pressed cancels the native target action.
    @Test func pointerReleaseFiresOnlyInsideAnAvailableLink() throws {
        // Arrange
        let counter = LinkTarget()
        let link = LinkButtonView(title: "Open preferences", font: .systemFont(ofSize: 13), showsUnderlineAtRest: false, ink: { .blue })
        link.target = counter
        link.action = #selector(LinkTarget.open(_:))
        let press = try Self.event(.leftMouseDown, at: CGPoint(x: 3, y: 3))
        let outside = try Self.event(.leftMouseUp, at: CGPoint(x: 3, y: -3))
        let inside = try Self.event(.leftMouseUp, at: CGPoint(x: 3, y: 3))
        _ = NSApplication.shared

        // Act
        let local = link.acceptsFirstMouse(for: nil)
        link.mouseDown(with: press)
        let underlineWhilePressed = link.isPressed && link.isUnderlined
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
        #expect(local && underlineWhilePressed)
        #expect(cancelled == 0 && disabled == 0 && counter.opens == 1)
        #expect(!link.isPressed && !link.isUnderlined)
    }

    /// The trailing image fits after the title and remains visible at the measured control height.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func trailingImageFitsAfterTheTitle(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let image = NSImage(size: CGSize(width: 8, height: 6), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let plain = LinkButtonView(title: "Options", font: font, showsUnderlineAtRest: false, ink: { .blue })
        let indicated = LinkButtonView(title: "Options", font: font, showsUnderlineAtRest: false, ink: { .blue }, trailingImage: { _ in image })

        // Act
        let size = indicated.intrinsicContentSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in indicated })
        let trailingStart = min(bitmap.pixelsWide, Int(plain.intrinsicContentSize.width * 2))
        let visibleRows = (0..<bitmap.pixelsHigh).filter { y in
            (trailingStart..<bitmap.pixelsWide).contains { x in
                guard let ink = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                    return false
                }
                return ink.redComponent > ink.blueComponent + 0.4 && ink.alphaComponent > 0.7
            }
        }

        // Assert
        #expect(size.width >= plain.intrinsicContentSize.width + 8 && size.height == plain.intrinsicContentSize.height)
        #expect((8...13).contains(visibleRows.count), "trailing glyph occupied \(visibleRows.count) pixel rows")
    }

    /// Captures the actual native link face without the desktop or the window server pointer.
    private static func pixels(of link: LinkButtonView, size: CGSize, appearance: ComponentGalleryAppearance) throws -> Data {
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
