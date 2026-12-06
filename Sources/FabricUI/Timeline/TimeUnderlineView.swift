internal import AppKit
internal import FabricComponents

/// The underline under a message's time while the pointer is on it, as Slack underlines its times; clicks pass through
/// to the time's target and the row.
final class TimeUnderlineView: SenderHitTargetView {
    /// Never the target of a click.
    override func hitTest(_ point: CGPoint) -> NSView? {
        nil
    }
}
