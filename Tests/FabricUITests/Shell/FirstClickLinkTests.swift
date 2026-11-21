import AppKit
import FabricComponents
import FabricCore
import FabricTestScratchTesting
import Testing
@testable import FabricUI

/// The first click from another app on the link kinds no app scene of the real window shows without a server's
/// preview (batch B24): the link preview card, the shared text link (`LinkButton`) and a footer line's link
/// (a C36 status link). In a window whose content view is flipped, as the main window's is, the view the window's own
/// hit test finds at each is that view, and it answers `acceptsFirstMouse(for:)` with true; the card's Hide Preview is
/// its own target. No mouse-down is sent: a real one starts AppKit's tracking loop. The card fails without its override
/// in `FirstClick.swift`; the two link buttons take the first click as AppKit's buttons do, and this keeps them so.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FirstClickLinkTests {
    /// A flipped content view, as the main window's `FieldView` is.
    final class FlippedHost: NSView {
        override var isFlipped: Bool {
            true
        }
    }

    /// What the window's hit test finds at the middle of `view`, and whether that view takes the first click there.
    static func answer(_ view: NSView) -> (hitIsTheView: Bool, takes: Bool) {
        let frame = view.convert(view.bounds, to: nil)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard case .view(let hit) = view.windowHit(at: point) else {
            return (false, false)
        }
        let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: FormKit.window(of: view)?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)
        return (hit === view, hit.acceptsFirstMouse(for: event))
    }

    @Test func thePreviewCardAndTheSharedLinksTakeTheFirstClick() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let host = FlippedHost(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        window.contentView = host
        let card = LinkPreviewCard(try LinkPreviewSupportTests.preview(), image: nil)
        let layout = LinkPreviewCardLayout(card, column: 420)
        let preview = LinkPreviewCardView()
        preview.show(card, layout: layout)
        preview.frame = CGRect(origin: CGPoint(x: 40, y: 40), size: layout.size)
        host.addSubview(preview)
        preview.layoutSubtreeIfNeeded()
        let link = LinkButton(title: "Edit")
        link.translatesAutoresizingMaskIntoConstraints = true
        link.frame = CGRect(x: 40, y: 320, width: 60, height: 20)
        host.addSubview(link)
        let footer = ContentLinkButton(title: "Open Settings…", ink: .theme(.listMeta), underline: .always, role: .status)
        footer.target = host
        footer.action = #selector(NSResponder.cancelOperation(_:))
        footer.frame = CGRect(x: 200, y: 320, width: 140, height: 20)
        host.addSubview(footer)

        // Act
        let cardAnswer = Self.answer(preview)
        let linkAnswer = Self.answer(link)
        let footerAnswer = Self.answer(footer)

        // Assert
        #expect(cardAnswer.hitIsTheView && cardAnswer.takes, "the preview card: \(cardAnswer)")
        #expect(linkAnswer.hitIsTheView && linkAnswer.takes, "the text link: \(linkAnswer)")
        #expect(footerAnswer.hitIsTheView && footerAnswer.takes, "the footer link: \(footerAnswer)")
    }
}
