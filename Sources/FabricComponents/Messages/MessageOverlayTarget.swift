package import AppKit

/// Routes presses on a clear message target through the transcript's pointer and release rules.
@MainActor
package protocol MessageTargetTracking: AnyObject {
    /// Whether the installed target currently has an action.
    var acts: () -> Bool { get set }
    /// Connects a target before it enters the window.
    func attach(to view: NSView)
    /// Refreshes the target's pointer tracking area.
    func install(on view: NSView)
    func press(_ event: NSEvent, in view: NSView)
    /// Runs the action when the press was released inside the target.
    func release(_ event: NSEvent, in view: NSView, perform: () -> Void)
}

/// A clear pointer target over a file card or a timestamp drawn by the transcript.
@MainActor
package final class MessageOverlayTarget: ProgrammaticView {
    /// A media target delegates accessibility to the row. A timestamp can expose its own link.
    package enum Role {
        /// Takes a file or picture click while the row supplies its spoken Open action.
        case media
        /// Takes a timestamp click when linked, deferring activation until VoiceOver has its answer.
        case timestamp(afterAnswering: @MainActor (@escaping @MainActor () -> Void) -> Void)
    }

    /// The media or timestamp action, when the host can offer it.
    package var onActivate: (() -> Void)?
    /// Resolve the full timestamp when assistive help is requested, including after row reuse.
    package var timestampHelp: (() -> String?)?

    override package func accessibilityHelp() -> String? {
        if case .timestamp = role, !isHidden, let timestampHelp { return timestampHelp() }
        return super.accessibilityHelp()
    }
    /// The pointer tracking supplied by the transcript.
    private let tracking: any MessageTargetTracking
    /// The target's hit and accessibility policy.
    private let role: Role

    /// Starts transparent, connected to the transcript's current pointer tracking.
    package init(role: Role, tracking: any MessageTargetTracking) {
        self.role = role
        self.tracking = tracking
        super.init(frame: .zero)
        if case .timestamp = role {
            setAccessibilityRole(.link)
        } else {
            setAccessibilityElement(false)
        }
        tracking.acts = { [weak self] in self?.onActivate != nil }
        tracking.attach(to: self)
    }

    /// A timestamp without an action leaves clicks to the row underneath.
    override package func hitTest(_ point: CGPoint) -> NSView? {
        if case .timestamp = role, onActivate == nil {
            return nil
        }
        return super.hitTest(point)
    }

    /// A visible timestamp link has its own VoiceOver element.
    override package func isAccessibilityElement() -> Bool {
        guard case .timestamp = role else { return false }
        return !isHidden && onActivate != nil
    }

    /// Only a visible timestamp link offers Press.
    override package func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformPress) {
            return isAccessibilityElement()
        }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    /// Provides Press to clients that ask for legacy accessibility action names.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's action names")
    nonisolated override package func accessibilityActionNames() -> [NSAccessibility.Action] {
        let names = super.accessibilityActionNames()
        let offersPress = MainActor.assumeIsolated { isAccessibilityElement() }
        return offersPress && !names.contains(.press) ? names + [.press] : names
    }

    /// Handles a client's legacy Press request.
    @available(macOS, deprecated: 10.10, message: "AppKit's entry point for a client's request")
    nonisolated override package func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        if action == .press && MainActor.assumeIsolated({ accessibilityPerformPress() }) {
            return
        }
        super.accessibilityPerformAction(action)
    }

    /// Opens the timestamp link after answering the accessibility client.
    override package func accessibilityPerformPress() -> Bool {
        guard case .timestamp(let afterAnswering) = role, !isHidden, let onActivate else { return false }
        afterAnswering { onActivate() }
        return true
    }

    /// Uses the transcript's pointer shape policy.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        tracking.install(on: self)
    }

    /// A document or audio card provides local feedback. Only the card
    /// changes tint, without moving any of the labels beneath it.
    package var cardRadius: CGFloat?
    package private(set) var cardFace = ButtonFaceState.rest

    package func showCardFace(_ face: ButtonFaceState) {
        guard cardRadius != nil, cardFace != face else { return }
        cardFace = face
        needsDisplay = true
    }

    override package func draw(_ dirtyRect: NSRect) {
        guard let radius = cardRadius, cardFace != .rest else { return }
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(cardFace == .pressed ? 0.11 : 0.04).setFill()
        plate.fill()
        NSColor.labelColor.withAlphaComponent(cardFace == .pressed ? 0.45 : 0.22).setStroke()
        plate.stroke()
    }

    /// A release on the adjacent download control cannot finish a preview press.
    private func reachesCard(_ event: NSEvent) -> Bool {
        AppKitFormWindow.containing(self)?.contentView?.hitTest(event.locationInWindow) === self
    }

    /// Starts tracking a press over the target.
    override package func mouseDown(with event: NSEvent) {
        tracking.press(event, in: self)
        showCardFace(.pressed)
    }

    override package func mouseDragged(with event: NSEvent) {
        guard cardRadius != nil else { return super.mouseDragged(with: event) }
        showCardFace(reachesCard(event) ? .pressed : .rest)
    }

    /// Routes release through the target's existing activation rule.
    override package func mouseUp(with event: NSEvent) {
        let inside = cardRadius == nil || reachesCard(event)
        showCardFace(inside ? .hovered : .rest)
        tracking.release(event, in: self) { if inside { onActivate?() } }
    }
}
