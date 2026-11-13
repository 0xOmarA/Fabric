package import AppKit

/// A named group VoiceOver reads around controls that share a view with other controls (DESIGN.md 3.32.2: the rail's
/// Views, the header's Conversation Views, the search results' tabs): a tab group or a radio group of its members,
/// without a view of its own, so the members keep their frames and their layout.
///
/// The host view hands its children through `gather`, which puts the group where its first member was and the members
/// inside it; each member's element (a control's cell, which VoiceOver reads) names the group as its parent. VoiceOver
/// always reads the host's children before the group's, so `gather` also takes the members that show and their frame.
///
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass: what its overrides answer is what
/// `gather` read on the main actor.
///
/// ```swift
/// let views = VoiceOverGroup(role: .tabGroup, label: L10n.a11yRailViews(), host: self, members: tabTiles)
/// override func accessibilityChildren() -> [Any]? { views.gather(super.accessibilityChildren()) }
/// ```
package nonisolated final class VoiceOverGroup: NSAccessibilityElement {
    /// The members, in reading order, read each time the host's children are.
    private let members: @MainActor () -> [NSView]
    /// The elements of the members that showed when `gather` last ran.
    private var shown: [AnyObject] = []
    /// Their frames together, in screen coordinates, when `gather` last ran.
    private var frame = NSRect.zero
    /// The view whose children the group is gathered into.
    @MainActor private weak var host: NSView?

    /// A group of `members` in `host`, read as `role` named `label`.
    @MainActor
    package convenience init(role: NSAccessibility.Role, label: String, host: NSView, members: [NSView]) {
        self.init(role: role, label: label, host: host) { members }
    }

    /// A group in `host` of the views `members` gives when VoiceOver reads the host (a header whose tabs are made
    /// again with its content), read as `role` named `label`.
    @MainActor
    package init(role: NSAccessibility.Role, label: String, host: NSView, members: @escaping @MainActor () -> [NSView]) {
        self.members = members
        super.init()
        self.host = host
        setAccessibilityRole(role)
        setAccessibilityLabel(label)
        setAccessibilityParent(host)
    }

    /// The element VoiceOver reads for `member`: a control's cell, or the view.
    @MainActor
    static func element(of member: NSView) -> any NSAccessibilityProtocol {
        (member as? NSControl)?.cell ?? member
    }

    /// `children` with the members' elements taken out and the group in the place of the first of them; unchanged
    /// while no member is among them.
    @MainActor
    package func gather(_ children: [Any]?) -> [Any]? {
        // Out of process the group is listed by the element that lists the host's children: the host itself when it is
        // an element, else the element AppKit names as the host's parent, which the group then names as its own.
        if let host {
            setAccessibilityParent(host.isAccessibilityElement() ? host : host.accessibilityParent())
        }
        let members = members()
        for member in members {
            Self.element(of: member).setAccessibilityParent(self)
        }
        let visible = members.filter { !$0.isHiddenOrHasHiddenAncestor }
        shown = visible.map { Self.element(of: $0) as AnyObject }
        let frames = visible.map { $0.accessibilityFrame() }
        frame = frames.dropFirst().reduce(frames.first ?? .zero) { $0.union($1) }
        guard let children else {
            return nil
        }
        let ids = Set(members.map { ObjectIdentifier(Self.element(of: $0) as AnyObject) })
        guard let first = children.firstIndex(where: { ids.contains(ObjectIdentifier($0 as AnyObject)) }) else {
            return children
        }
        var gathered = children.filter { !ids.contains(ObjectIdentifier($0 as AnyObject)) }
        gathered.insert(self, at: min(first, gathered.count))
        return gathered
    }

    /// The group is an element.
    override package func isAccessibilityElement() -> Bool {
        true
    }

    /// Enabled: an element of the app's own (no view) answers false by default, which VoiceOver reads as "dimmed"
    /// around controls that work.
    override package func isAccessibilityEnabled() -> Bool {
        true
    }

    /// The members that show.
    override package func accessibilityChildren() -> [Any]? {
        shown
    }

    /// The members' frames together, in screen coordinates.
    override package func accessibilityFrame() -> NSRect {
        frame
    }
}
