internal import AppKit
package import FabricPlatform

/// What the in-app driver reads of the transcript's hover (`SuiteRows`, kind "hover"): the row the hover belongs to,
/// where the transcript thinks the pointer is, whether a linger is waiting to take the bar away, the row an open menu
/// keeps, and whether the bar shows. A real-window check reads it when a message under a resting real pointer shows no
/// bar, or the bar stays after the pointer left (V2N-23, K27), to say which of these stuck. It draws nothing and takes
/// no click.
final class TranscriptHoverProbe: NSView, SuiteDrawnRow {
    /// The transcript whose hover the probe reads.
    weak var timeline: TimelineViewController?

    /// The probe has no body.
    package var suiteBodyView: NSView? {
        nil
    }

    /// The hover's state now, as named parts.
    package var suiteRowState: SuiteRowState? {
        guard let timeline else {
            return nil
        }
        let bar = timeline.hoverBar
        /// The app's windows: class, title, whether key, whether its content view holds the transcript.
        let windows = NSApp.windows.map { window in
            let holds = window.contentView.map { self.isDescendant(of: $0) } ?? false
            return "\(type(of: window))[\(window.title)]\(window.isKeyWindow ? " key" : "")\(holds ? " holds" : "")"
        }
        let parts = [
            "hovered \(timeline.hoveredItem.map { "\($0)" } ?? "none")",
            "pointer \(timeline.pointerOver.map { "\($0)" } ?? "unknown")",
            "linger \(timeline.hoverExit == nil ? "none" : "waiting")",
            "bar watch \(timeline.barWatch == nil ? "none" : "running")",
            "cursor \(FormKit.window(of: self).map { "\($0.mouseLocationOutsideOfEventStream)" } ?? "unknown"), bar \(bar.convert(bar.bounds, to: nil))",
            "menu \(timeline.menuItem.map { "\($0)" } ?? "none")",
            "bar \(bar.isHidden ? "hidden" : "shown")",
            "window \(FormKit.window(of: self)?.isKeyWindow == true ? "key" : "not key")",
            "app \(NSApp.isActive ? "active" : "not active")",
            "key \(NSApp.keyWindow.map { "\(type(of: $0)) \($0.title)" } ?? "none")",
            "windows \(windows)",
            "screen-cursor \(Int(NSEvent.mouseLocation.x.rounded())) \(Int(NSEvent.mouseLocation.y.rounded()))",
            "screen-height \(Int((NSScreen.screens.first?.frame.height ?? 0).rounded()))",
        ]
        return SuiteRowState(
            view: "\(ObjectIdentifier(self))", configurations: 0, label: "", kind: "hover", textDrawn: false,
            parts: parts.map { SuiteDrawnPart(name: $0, frame: bar.isHidden ? .zero : bar.convert(bar.bounds, to: nil)) })
    }

    /// The probe takes no click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// A probe of nothing yet.
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    /// Built in code only.
    required init?(coder: NSCoder) {
        nil
    }
}
