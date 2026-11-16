package import AppKit

/// A named group VoiceOver reads around controls that share a view with other controls (DESIGN.md 3.32.2: the rail's
/// Views, the header's Conversation Views, the search results' tabs): a tab group or a radio group of its members,
/// without a view of its own, so the members keep their frames and their layout.
///
/// The host view hands its children through `gather`, which puts the group where its first member was and the members
/// inside it; each member's element (a control's cell, which VoiceOver reads) names the group as its parent. The members
/// that show and their frame together are read when an assistive application asks for them, so the group's outline and
/// hit-testing follow the window as it moves or resizes and a member hidden since is never listed. (They were once
/// stored when the host's children were read, and kept the old place until VoiceOver read the host again.)
///
/// `NSAccessibilityElement` is not main-actor isolated, so neither is this subclass; assistive applications call it on
/// the main thread, where its overrides read the members.
///
/// ```swift
/// let views = VoiceOverGroup(role: .tabGroup, label: L10n.a11yRailViews(), host: self, members: tabTiles)
/// override func accessibilityChildren() -> [Any]? { views.gather(super.accessibilityChildren()) }
/// ```
package nonisolated final class VoiceOverGroup: NSAccessibilityElement {
    /// The members, in reading order, read each time the host's children are.
    private let members: @MainActor () -> [NSView]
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

    /// The members that show now.
    override package func accessibilityChildren() -> [Any]? {
        let members = members
        let shown: [any NSAccessibilityProtocol & Sendable] = MainActor.assumeIsolated {
            members().filter { !$0.isHiddenOrHasHiddenAncestor }.map { member -> any NSAccessibilityProtocol & Sendable in
                (member as? NSControl)?.cell ?? member
            }
        }
        return shown
    }

    /// The frames of the members that show, together, where they are on the screen now.
    override package func accessibilityFrame() -> NSRect {
        let members = members
        return MainActor.assumeIsolated {
            let frames = members().filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.accessibilityFrame() }
            return frames.dropFirst().reduce(frames.first ?? .zero) { $0.union($1) }
        }
    }
}
