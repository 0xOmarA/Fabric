package import AppKit
package import FabricCore

/// Where the ring mirror sits (DESIGN.md 3.25.3).
package enum RingMirrorAnchor {
    /// Over the main window's list pane: a child panel of `window` whose bottom leading corner is `origin` in the
    /// window's coordinates (8 pt after the rail, 8 pt above the list pane's footer lines or its bottom edge), so it
    /// moves with the window.
    case window(NSWindow, origin: CGPoint)
    /// The bottom trailing corner of the active screen's visible frame, 16 pt in, while no main window is open, shown
    /// and on the active Space; never under the system's ring banner at the top trailing corner.
    case screen

    /// The mirror's bottom leading corner over a main window whose rail ends at `railTrailing` and whose list pane's
    /// footer lines (or bottom edge) start at `footerTop`, both in the window's coordinates.
    package static func listPaneFoot(railTrailing: CGFloat, footerTop: CGFloat) -> CGPoint {
        CGPoint(x: railTrailing + 8, y: footerTop + 8)
    }
}

/// The in-app mirror of a ringing call while Fabric is active (DESIGN.md 3.25.3, ES 1.6.7).
///
/// A borderless, non-activating panel whose content is the glass card, so it never takes the keyboard from the message
/// the user is typing and never makes Fabric active. It can become key only when needed, so Full Keyboard Access reaches
/// Decline and Accept. It is silent: the system ring is the only ringing sound (PN 1.9). Declining or answering from it
/// is the same request as from the notification's actions. Over the list pane, which is dark in both appearances, its
/// glass takes the dark look of what lies under it [D43]; in the screen's corner it follows the system.
package final class RingMirrorPanel {
    /// The room that rings.
    package let room: RoomId
    /// The mirror inside the panel.
    package let row: RingMirrorView
    /// The panel.
    package let panel: NSPanel

    /// A panel for the ring `content` naming `name` with `face`; presses go to `onPress`.
    package init(content: RingMirrorContent, name: UserText, face: AvatarContent, onPress: @escaping (CallControl) -> Void) {
        room = content.facts.room
        row = RingMirrorView(content: content, name: name, face: face, onPress: onPress)
        panel = MirrorPanel(
            contentRect: CGRect(origin: .zero, size: RingMirrorView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.title = row.text
        panel.contentView = row
    }

    /// Shows new `content` naming the caller `name` with `face`: a power change adds or removes Accept in place, with no
    /// new ring.
    package func apply(_ content: RingMirrorContent, name: UserText, face: AvatarContent) {
        guard content != row.content || RingMirrorView.sentence(content, name: name) != row.sentence.attributedStringValue else {
            return
        }
        row.show(content, name: name, face: face)
        panel.title = row.text
    }

    /// The main window the panel sits over, while it is placed at the foot of its list pane.
    package private(set) weak var host: NSWindow?

    /// Places the panel at `anchor`. Over a main window it becomes that window's child panel (`addChildWindow`), so it
    /// moves with it; a panel that is only built (`SurfaceDisplay.held`) takes its frame and its host without joining a
    /// window on screen.
    package func place(_ anchor: RingMirrorAnchor, display: SurfaceDisplay = .onScreen) {
        switch anchor {
        case .window(let parent, let origin):
            panel.appearance = NSAppearance(named: .darkAqua)
            let screenOrigin = parent.convertPoint(toScreen: origin)
            panel.setFrameOrigin(screenOrigin)
            host = parent
            if case .onScreen = display, panel.parent !== parent {
                panel.parent?.removeChildWindow(panel)
                parent.addChildWindow(panel, ordered: .above)
            }
        case .screen:
            panel.appearance = nil
            host = nil
            panel.parent?.removeChildWindow(panel)
            guard let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
                return
            }
            panel.setFrameOrigin(CGPoint(x: visible.maxX - 16 - RingMirrorView.size.width, y: visible.minY + 16))
        }
    }

    /// Shows the panel in front; a panel that is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        switch display {
        case .onScreen: panel.orderFrontRegardless()
        case .held: return
        }
    }

    /// Closes the panel.
    package func dismiss() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

/// The mirror's panel: borderless, yet able to become key so Full Keyboard Access reaches its buttons.
private final class MirrorPanel: NSPanel {
    /// The panel takes the keyboard when Full Keyboard Access moves to it.
    override var canBecomeKey: Bool {
        true
    }
}
