package import AppKit
package import FabricCore

/// Where the ring mirror sits (DESIGN.md 3.25.3).
package enum RingMirrorAnchor {
    /// Over the main window's list pane: a child panel of `window` whose frame origin (its bottom left corner) is
    /// `origin` in the window's coordinates (its leading edge 8 pt after the rail, its bottom 8 pt above the list
    /// pane's footer lines or its bottom edge), so it moves with the window.
    case window(NSWindow, origin: CGPoint)
    /// The bottom trailing corner of the active screen's visible frame (the built-in display's when the run asks for it,
    /// `WindowScreenPlacement`), 16 pt in, while no main window is open, shown and on the active Space; never under the
    /// system's ring banner at the top trailing corner.
    case screen

    /// The mirror's frame origin over a main window whose rail spans `rail` and whose list pane's footer lines (or
    /// bottom edge) start at `footerTop`, both in the window's coordinates, laid out in `direction`: the mirror's
    /// leading edge 8 pt after the rail, toward the list pane. In a right-to-left language the rail runs along the
    /// window's right edge and the list pane lies to its left, so the mirror's right edge is 8 pt before the rail's left
    /// edge; measured from the rail's right edge, the window's own, it would fall off the window.
    package static func listPaneFoot(rail: CGRect, footerTop: CGFloat, direction: NSUserInterfaceLayoutDirection) -> CGPoint {
        let gap: CGFloat = 8
        let x = direction == .rightToLeft ? rail.minX - gap - RingMirrorView.size.width : rail.maxX + gap
        return CGPoint(x: x, y: footerTop + gap)
    }
}

/// The in-app mirror of a ringing call while Fabric is active (DESIGN.md 3.25.3, ES 1.6.7).
///
/// A borderless, non-activating panel whose content is the blue card, so it never takes the keyboard from the message
/// the user is typing and never makes Fabric active. It can become key only when needed, so Full Keyboard Access reaches
/// Decline and Accept. It is silent: the system ring is the only ringing sound (PN 1.9). Declining or answering from it
/// is the same request as from the notification's actions. The card is Slack's blue in both appearances.
package final class RingMirrorPanel {
    /// The room that rings.
    package let room: RoomId
    /// The mirror inside the panel.
    package let row: RingMirrorView
    /// The panel.
    package let panel: NSPanel
    /// The display the run asks windows to open on (`WindowScreenPlacement`), whose corner `.screen` takes.
    private let runScreen: WindowScreenPlacement

    /// A panel for the ring `content` naming `name` with `face`, at `.screen` in the corner of the display `runScreen`
    /// asks for; presses go to `onPress`.
    package init(
        content: RingMirrorContent, name: UserText, face: AvatarContent, runScreen: WindowScreenPlacement = .process,
        onPress: @escaping (CallControl) -> Void
    ) {
        room = content.facts.room
        self.runScreen = runScreen
        row = RingMirrorView(content: content, name: name, face: face, onPress: onPress)
        let mirror = MirrorPanel(
            contentRect: CGRect(origin: .zero, size: RingMirrorView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel = mirror
        let buttons: [(ShortcutCommand, CallControl)] = [
            (SearchCallFileShortcuts.toggleCall, .answer), (WindowShortcuts.answerCall, .answer), (WindowShortcuts.declineCall, .decline),
        ]
        for (command, control) in buttons {
            mirror.shortcuts.register(command, isEnabled: { [weak row] in
                row?.content.controls.contains { $0.control == control && $0.isEnabled } == true
            }, repetition: .singlePress, perform: { onPress(control) })
        }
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
            if display.isOnScreen, panel.parent !== parent {
                panel.parent?.removeChildWindow(panel)
                parent.addChildWindow(panel, ordered: .above)
            }
        case .screen:
            panel.appearance = nil
            host = nil
            panel.parent?.removeChildWindow(panel)
            guard let visible = runScreen.targetVisibleFrame ?? (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
                return
            }
            panel.setFrameOrigin(CGPoint(x: visible.maxX - 16 - RingMirrorView.size.width, y: visible.minY + 16))
        }
    }

    /// Shows the panel in front: of every application in the shipping app, of the app's own windows in a test copy
    /// (`SurfaceDisplay.order(_:)`); a panel that is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        display.order(panel)
    }

    /// Closes the panel.
    package func dismiss() {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

/// The mirror's panel: borderless, yet able to become key so Full Keyboard Access reaches its buttons.
private final class MirrorPanel: NSPanel, ShortcutWindowDispatching {
    /// The controls on the ring currently taking keyboard focus.
    let shortcuts = ShortcutDispatcher()

    /// The panel takes the keyboard when Full Keyboard Access moves to it.
    override var canBecomeKey: Bool {
        true
    }

    /// Delivers a key equivalent only to the mirror the user is interacting with.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        (isKeyWindow && takesRegisteredShortcut(event)) || super.performKeyEquivalent(with: event)
    }

    /// Handles rebindings whose key-down reaches the panel directly.
    override func sendEvent(_ event: NSEvent) {
        if !isKeyWindow || !takesRegisteredShortcut(event) {
            super.sendEvent(event)
        }
    }
}
