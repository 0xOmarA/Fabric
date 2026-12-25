package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPlatform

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
        let gap = RingInvitationMetrics.anchorGap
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
    package let room: RoomId
    /// The mirror inside the panel.
    package let row: RingMirrorView
    package let panel: NSPanel
    /// The display the run asks windows to open on (`WindowScreenPlacement`), whose corner `.screen` takes.
    private let runScreen: WindowScreenPlacement
    /// The first placement animates. Later placements only move the existing card.
    private var hasPresented = false
    /// Where the card stands and where its entry slide must end (C-294).
    private var placement = RingCardPlacement()
    /// The display setting governing the movement of a new invitation.
    private var reducesMotion: Bool { DisplayOptions.reading(.shared).motion == .reduced }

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
                row?.button(for: control)?.isEnabled == true
            }, repetition: .singlePress, perform: { onPress(control) })
        }
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.alphaValue = 0
        panel.isReleasedWhenClosed = false
        panel.title = row.text
        panel.contentView = row
    }

    /// Shows new `content` naming the caller `name` with `face`: a power change adds or removes Accept in place, with no
    /// new ring.
    package func apply(_ content: RingMirrorContent, name: UserText, face: AvatarContent) {
        guard content != row.content || name != row.name else {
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
    package func place(_ anchor: RingMirrorAnchor, slot: Int = 0, display: SurfaceDisplay = .onScreen) {
        switch anchor {
        case .window(let parent, let origin):
            panel.appearance = NSAppearance(named: .darkAqua)
            let screenOrigin = parent.convertPoint(toScreen: origin)
            let placementBounds = display == .onScreen ? (parent.screen?.visibleFrame ?? parent.frame) : parent.frame
            let goesLeft = parent.contentView?.userInterfaceLayoutDirection == .rightToLeft
            place(at: screenOrigin, slot: slot, in: placementBounds, goesLeft: goesLeft)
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
            let inset = RingInvitationMetrics.screenInset
            let base = CGPoint(x: visible.maxX - inset - RingMirrorView.size.width, y: visible.minY + inset)
            place(at: base, slot: slot, in: visible.insetBy(dx: inset, dy: inset), goesLeft: true)
        }
    }

    /// Fits the card to the available area even when the list-pane anchor is near an edge.
    private func place(at base: CGPoint, slot: Int, in bounds: CGRect, goesLeft: Bool) {
        let size = RingMirrorView.size
        let bottom = max(bounds.minY, min(base.y, bounds.maxY - size.height))
        let offset = RingInvitationMetrics.stackOffset(slot: slot, height: max(0, bounds.maxY - bottom), towardLeading: goesLeft)
        let x = max(bounds.minX, min(base.x + offset.x, bounds.maxX - size.width))
        let origin = CGPoint(x: x, y: bottom + offset.y)
        if placement.place(at: origin) {
            // A new frame animation of the window replaces the slide's, so the slide does not carry the card back.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                panel.animator().setFrameOrigin(origin)
            }
        }
        panel.setFrameOrigin(origin)
    }

    /// Shows the panel in front: of every application in the shipping app, of the app's own windows in a test copy
    /// (`SurfaceDisplay.order(_:)`); a panel that is only built (`SurfaceDisplay.held`) stays off screen.
    package func present(_ display: SurfaceDisplay) {
        guard display.isOnScreen || display == .rehearsed else {
            panel.alphaValue = 1
            return
        }
        guard !hasPresented else { return }
        hasPresented = true
        // An occluded window can suspend its animations for the entire lifetime of a call.
        // Its card should already be in place when the conversation comes back into view.
        if display.isOnScreen, let host, !host.occlusionState.contains(.visible) {
            panel.alphaValue = 1
            display.order(panel)
            return
        }
        let reduced = reducesMotion
        let offset = RingInvitationMetrics.entryOffset(reducingMotion: reduced)
        let anchor = panel.frame
        panel.setFrameOrigin(CGPoint(x: anchor.minX, y: anchor.minY + offset))
        display.order(panel)
        placement.startSlide(moving: offset != 0)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduced ? MotionToken.quick.seconds : MotionToken.standard.seconds
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let animation = panel.animator()
            if offset != 0 {
                animation.setFrame(anchor, display: true)
            }
            animation.alphaValue = 1
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.endSlide()
            }
        }
    }

    /// The entry slide ended: the card stands where its latest placement put it.
    private func endSlide() {
        if let target = placement.endSlide(at: panel.frame.origin) {
            panel.setFrameOrigin(target)
        }
    }

    /// Stop accepting input immediately. A card belongs to one invitation only.
    package func dismiss() {
        panel.parent?.removeChildWindow(panel)
        panel.ignoresMouseEvents = true
        row.button(for: .answer)?.isEnabled = false
        row.button(for: .camera)?.isEnabled = false
        row.button(for: .decline)?.isEnabled = false
        guard panel.isVisible && panel.occlusionState.contains(.visible) else {
            panel.close()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MotionToken.quick.seconds
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 0
        } completionHandler: { [panel] in
            MainActor.assumeIsolated { panel.close() }
        }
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
        if event.type == .keyDown, event.charactersIgnoringModifiers == " ",
           event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
           let response = firstResponder as? CallControlButton, response.isEnabled, !response.isHiddenOrHasHiddenAncestor {
            if !event.isARepeat { response.performClick(nil) }
            return
        }
        if !isKeyWindow || !takesRegisteredShortcut(event) {
            super.sendEvent(event)
        }
    }
}

/// Where a ring card stands and where its entry slide must end: two rings that arrive together place the first card
/// again while it still slides in, and the slide, aimed at the slot the card had when it first showed, must not carry it
/// back over the card that took that slot (C-294).
nonisolated package struct RingCardPlacement: Equatable {
    /// Where the latest placement put the card.
    package private(set) var target: CGPoint?
    /// Whether the entry slide runs.
    package private(set) var sliding = false

    /// No placement yet.
    package init() {}

    /// A placement at `origin`; true when a running entry slide must be aimed at it.
    package mutating func place(at origin: CGPoint) -> Bool {
        target = origin
        return sliding
    }

    /// The entry slide starts, `moving` the card (false when it only fades in).
    package mutating func startSlide(moving: Bool) {
        sliding = moving
    }

    /// The entry slide ended with the card at `origin`: where the card must stand when that is elsewhere, else nil.
    package mutating func endSlide(at origin: CGPoint) -> CGPoint? {
        sliding = false
        guard let target, target != origin else {
            return nil
        }
        return target
    }
}
