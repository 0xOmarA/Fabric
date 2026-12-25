package import AppKit

/// Preferred and minimum sizes for the surfaces around the reusable Activity feed.
package enum ActivityInboxMetrics {
    /// Stable preset identities in factory order.
    package static let builtInViews = ["all", "direct", "mentions", "threads"]
    /// The Activity filter popover.
    package static let filtersSize = NSSize(width: 300, height: 368)
    /// The view name, filter summary, feedback and actions.
    package static let nameSize = NSSize(width: 330, height: 198)
    /// The initial detached window content size.
    package static let windowSize = NSSize(width: 860, height: 620)
    /// The detached window's minimum content size.
    package static let minimumWindowSize = NSSize(width: 340, height: 400)
    /// Retina resolution for a detailed row's portrait.
    package static let portraitPixels = 64
    /// Leading, trailing and top padding inside a named-view form.
    package static let formInset: CGFloat = 16
    /// Vertical spacing between controls in the form.
    package static let formSpacing: CGFloat = 8
}
