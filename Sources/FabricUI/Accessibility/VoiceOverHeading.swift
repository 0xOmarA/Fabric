package import AppKit

/// Headings (DESIGN.md 3.32.4): the conversation's name in the channel header, the right card's title, the search
/// results' title, every sheet's title, and the groups inside them (the Keyboard Shortcuts page's groups) read as
/// headings, so VoiceOver's heading keys move from card to card.
///
/// The role is `NSAccessibilityHeadingRole` (macOS 26), which the SDK gives Swift no name for. AppKit has no setter for
/// the heading's level (`NSAccessibilityHeadingLevelAttribute` is read through the deprecated attribute API only), so
/// Fabric's headings carry the role alone: VoiceOver's heading keys move between them all the same.
///
/// ```swift
/// titleLabel.setVoiceOverHeading()
/// let heading = VoiceOverGroup(role: VoiceOverHeading.role, label: name, host: self, members: [titleButton])
/// ```
nonisolated package enum VoiceOverHeading {
    /// The heading role.
    package static let role = NSAccessibility.Role(rawValue: "AXHeading")
}

/// A title label read as a heading.
extension NSControl {
    /// Makes the control (a title label) read as a heading, on its cell, the element VoiceOver reads, and on the
    /// control.
    package func setVoiceOverHeading() {
        setVoiceOverRole(VoiceOverHeading.role)
    }
}
