package import AppKit
package import FabricComponents
internal import FabricCore

/// A control's Slack tooltip: its name, an optional quieter line and its shortcut's keys, and where the card stands.
nonisolated package struct SlackTooltip: Sendable, Equatable {
    /// The name, in bold.
    package var title: String
    /// The quieter line under it.
    package var subtitle: String?
    /// The shortcut's keys, one cap each.
    package var keys: [String]
    /// Where the card stands; nil takes the nearest placement an enclosing view sets, else under the control.
    package var placement: TooltipPlacement?
    /// A presence dot after the name.
    package var dot: TooltipDot?
    /// How long the pointer rests before the card shows; nil is `MotionToken.tooltipDelay`.
    package var delay: TimeInterval?

    /// A tooltip of `title`, `subtitle` and `keys`.
    package init(
        _ title: String, subtitle: String? = nil, keys: [String] = [], placement: TooltipPlacement? = nil, dot: TooltipDot? = nil,
        delay: TimeInterval? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.keys = keys
        self.placement = placement
        self.dot = dot
        self.delay = delay
    }

    /// A tooltip read from AppKit's tooltip text: its first line the name, the rest the quieter line.
    package init(text: String) {
        let lines = text.split(separator: "\n", maxSplits: 1).map(String.init)
        self.init(lines.first ?? text, subtitle: lines.count > 1 ? lines[1] : nil)
    }

    /// What the card shows.
    var content: HoverCardContent {
        subtitle == nil && keys.isEmpty && dot == nil ? .tip(title) : .control(title: title, subtitle: subtitle, keys: keys, dot: dot)
    }
}

/// A view that shows its own hover card (a reaction pill): the tooltips leave it and everything inside it alone.
@MainActor
package protocol OwnsHoverCard: NSView {}

/// Adjacent tools the user can inspect as one row after pausing over the first button.
@MainActor
protocol TooltipStrip: NSView {}

/// A view with a tooltip over a part it draws that hit testing passes over (a message's time): it names the part and
/// its tooltip at a point in window coordinates.
@MainActor
package protocol DrawnTooltips: NSView {
    /// The part under `point` (window coordinates) and its tooltip, if one is there.
    func drawnTooltip(at point: CGPoint) -> (NSView, SlackTooltip)?
}

/// The tooltip a view carries and the placement it gives the views inside it.
extension NSView {
    /// Slack's tooltip for this control, over its `toolTip`, which takes the name so assistive help still reads it.
    package var slackTooltip: SlackTooltip? {
        get { TooltipMarks.tooltips.object(forKey: self)?.tooltip }
        set {
            if let newValue {
                TooltipMarks.tooltips.setObject(TooltipBox(newValue), forKey: self)
            } else {
                TooltipMarks.tooltips.removeObject(forKey: self)
            }
            toolTip = newValue?.title
        }
    }

    /// Where the tooltips of the controls inside this view stand, unless a control says otherwise.
    package var tooltipPlacement: TooltipPlacement? {
        get { TooltipMarks.placements.object(forKey: self)?.placement }
        set {
            if let newValue {
                TooltipMarks.placements.setObject(PlacementBox(newValue), forKey: self)
            } else {
                TooltipMarks.placements.removeObject(forKey: self)
            }
        }
    }
}

/// The tooltips and placements views carry, held only as long as their views.
@MainActor
private enum TooltipMarks {
    static let tooltips = NSMapTable<NSView, TooltipBox>.weakToStrongObjects()
    static let placements = NSMapTable<NSView, PlacementBox>.weakToStrongObjects()
}

/// Holds a tooltip in a map table.
private final class TooltipBox: NSObject {
    let tooltip: SlackTooltip
    init(_ tooltip: SlackTooltip) { self.tooltip = tooltip }
}

/// Holds a placement in a map table.
private final class PlacementBox: NSObject {
    let placement: TooltipPlacement
    init(_ placement: TooltipPlacement) { self.placement = placement }
}

/// One main-queue delay for transient pointer feedback. Each host owns
/// cancellation and can supply a controlled clock in interaction tests.
nonisolated enum HoverDelay {
    /// Delivers delayed hover work on the main actor.
    static func schedule(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { action() } }
    }
}

/// Slack's tooltips across the app: the card (`HoverCard`) for the control the pointer rests on, after the tooltip delay.
@MainActor
package final class Tooltips: NSResponder {
    /// The app's tooltips.
    package static let shared = Tooltips()

    /// Runs `action` after `delay` seconds; tests replace it.
    package var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = HoverDelay.schedule
    /// The control the card is for, waiting or shown.
    package private(set) weak var target: NSView?
    /// A stationary pointer can lose its control to layout or a live update without an exit event.
    private weak var sourceWindow: NSWindow?
    private var lastPoint = CGPoint.zero
    /// Pending move between controls while a hint is already visible.
    private var crossing: Crossing?
    private var windowUpdates: NotificationObservation?
    /// The windows that carry the tracking areas.
    private let windows = NSHashTable<NSWindow>.weakObjects()
    /// The views that carry one.
    private let tracked = NSHashTable<NSView>.weakObjects()
    /// The event monitor that hides the card on a click, a key or a scroll.
    private var monitor: Any?
    /// Whether `start` ran.
    private var started = false

    /// Tooltips that track nothing yet.
    override init() {
        super.init()
        windowUpdates = NotificationObservation(center: .default, duringPostOf: [NSWindow.didUpdateNotification]) { [weak self] object in
            guard let self, let window = object as? NSWindow, window === sourceWindow else { return }
            validateTarget(in: window)
        }
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Starts tracking every window as it comes on screen or becomes key or main, and hides the card on a click, a key or a scroll.
    package func start() {
        guard !started else { return }
        started = true
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification, NSWindow.didChangeOcclusionStateNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { window.map { Tooltips.shared.install(in: $0) } }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { event in
            MainActor.assumeIsolated { Tooltips.shared.handle(event) }
            return event
        }
        for window in NSApp.windows { install(in: window) }
    }

    /// Tracks each view straight under `window`'s frame view, which itself drops areas it did not make.
    package func install(in window: NSWindow) {
        guard !(window is HoverCardPanel), let content = window.contentView else { return }
        windows.add(window)
        for view in Self.parent(of: content)?.subviews ?? [content] where !tracked.contains(view) {
            tracked.add(view)
            view.addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        }
    }

    /// The pointer moved in a tracked window.
    override package func mouseMoved(with event: NSEvent) {
        guard let window = event.window ?? windows.allObjects.first(where: { $0.windowNumber == event.windowNumber }) else { return }
        pointer(at: event.locationInWindow, in: window)
    }

    /// The pointer came into a tracked window.
    override package func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    /// The pointer left a tracked window.
    override package func mouseExited(with event: NSEvent) {
        dismiss()
    }

    /// The pointer is at `point` (window coordinates) in `window`: the card follows the control under it.
    package func pointer(at point: CGPoint, in window: NSWindow) {
        let hit = Self.tooltip(at: point, in: window)
        let card = HoverCard.shared
        if let target, target !== hit?.0, window === sourceWindow, card.isShown, card.owner === target,
            let strip = Self.parent(of: target) as? any TooltipStrip,
            strip.bounds.intersection(strip.visibleRect).contains(strip.convert(point, from: nil)),
            hit == nil || Self.parent(of: hit?.0) === strip
        {
            followStrip(to: hit?.0, at: point, in: window)
            return
        }
        crossing = nil
        guard let (view, tooltip) = hit else {
            dismiss()
            return
        }
        lastPoint = point
        guard view !== target else { return }
        let wasShown = card.isShown && card.owner === target
        dismiss()
        target = view
        sourceWindow = window
        let placement = tooltip.placement ?? Self.placement(around: view)
        guard let number = card.request(tooltip.content, for: view, placement: placement) else { return }
        // Slack moves a shown tip straight to the next control.
        if wasShown && tooltip.delay == nil {
            card.showPending(number)
            return
        }
        schedule(tooltip.delay ?? MotionToken.tooltipDelay.seconds) { [weak self] in
            guard self?.target === view else { return }
            card.showPending(number)
        }
    }

    /// Carries the current hover target through a short delay without retaining its view.
    private final class Crossing {
        /// Destination to recheck if it still exists when the delay ends.
        weak var control: NSView?
        /// Pointer location used to resolve a hint within the destination.
        var point: CGPoint

        /// Captures the proposed destination and the initial point of the crossing.
        init(_ control: NSView?, _ point: CGPoint) {
            self.control = control
            self.point = point
        }
    }

    /// Keep the current card while crossing a separator. A brief pause skips the intermediate
    /// tools on a sweep. Recheck the hit after the pause in case layout or shortcuts changed.
    private func followStrip(to control: NSView?, at point: CGPoint, in window: NSWindow) {
        if let crossing, crossing.control === control {
            crossing.point = point
            return
        }
        let move = Crossing(control, point)
        crossing = move
        schedule(0.06) { [weak self, weak window] in
            guard let self, crossing === move else { return }
            crossing = nil
            let card = HoverCard.shared
            guard let window, let previous = target, card.isShown, card.owner === previous,
                let (next, tooltip) = Self.tooltip(at: move.point, in: window), next === move.control,
                Self.parent(of: next) === Self.parent(of: previous)
            else {
                dismiss()
                return
            }
            target = next
            lastPoint = move.point
            card.request(tooltip.content, for: next, placement: tooltip.placement ?? Self.placement(around: next), replacing: previous)
        }
    }

    /// A held control keeps its hint until release or the pointer leaves it.
    package func handle(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .leftMouseDragged, let target, let window = FormKit.window(of: target) ?? (unsafe target.window),
            event.windowNumber == window.windowNumber, target.bounds.contains(target.convert(event.locationInWindow, from: nil))
        {
            return
        }
        dismiss()
    }

    /// A button can finish its own mouse tracking and disappear before the monitor sees a mouse-up.
    /// Check only the current anchor, without a new window hit test during layout.
    private func validateTarget(in window: NSWindow) {
        guard let target, !target.isHiddenOrHasHiddenAncestor, (unsafe target.window) === window,
            target.bounds.intersection(target.visibleRect).contains(target.convert(lastPoint, from: nil))
        else {
            dismiss()
            return
        }
    }

    /// Hides the card of the tracked control, waiting or shown.
    package func dismiss() {
        crossing = nil
        let previous = target
        let wasTracking = sourceWindow != nil
        sourceWindow = nil
        target = nil
        if let previous {
            HoverCard.shared.withdraw(for: previous)
        } else if wasTracking, HoverCard.shared.owner == nil {
            HoverCard.shared.withdrawAll()
        }
    }

    /// AppKit's assign link is valid while walking the live view tree on the
    /// main thread. Resolve the immediate parent again after any hover delay.
    private static func parent(of view: NSView?) -> NSView? {
        unsafe view?.superview
    }

    /// The control with a tooltip under `point` in `window`, unless none or a view that shows its own card is there.
    package static func tooltip(at point: CGPoint, in window: NSWindow) -> (NSView, SlackTooltip)? {
        // The frame view holds the title bar's controls too; window coordinates are its own.
        guard let content = window.contentView, let hit = (parent(of: content) ?? content).hitTest(point) else { return nil }
        var view: NSView? = hit
        var found: (NSView, SlackTooltip)?
        while let current = view {
            if current is any OwnsHoverCard { return nil }
            if found == nil, let drawn = current as? any DrawnTooltips, let part = drawn.drawnTooltip(at: point) {
                found = part
            } else if found == nil, let tooltip = current.slackTooltip {
                found = (current, tooltip)
            } else if found == nil, let text = current.toolTip, !text.isEmpty {
                found = (current, SlackTooltip(text: text))
            }
            view = parent(of: current)
        }
        return found
    }

    /// The placement the nearest enclosing view gives `view`'s tooltip, else under it.
    static func placement(around view: NSView) -> TooltipPlacement {
        var current: NSView? = view
        while let next = current {
            if let placement = next.tooltipPlacement { return placement }
            current = parent(of: next)
        }
        return .below
    }
}
