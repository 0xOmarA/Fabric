package import AppKit

/// The small bar of actions a timeline row shows while the pointer is over it (ES 1.8.5): reply, react, reply in
/// thread. Every one of them is also a context-menu entry, a keyboard command and an accessibility action, so the bar
/// is a shortcut, never the only way (C102).
package final class TimelineHoverBar: NSStackView {
    /// The actions the bar offers when the row has them.
    package static let offered: Set<TimelineRowAction> = [.reply, .react, .replyInThread]

    /// Where a pressed button's action goes.
    package var onAction: (TimelineRowAction) -> Void = { _ in }
    /// The buttons with their actions, in order.
    private var entries: [HoverEntry] = []

    /// An empty bar.
    package init() {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 2
        edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 2, right: 4)
        wantsLayer = true
        layer?.cornerRadius = 6
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Whether the bar has no action to offer.
    package var isEmpty: Bool {
        entries.isEmpty
    }

    /// The bar's buttons, for the row's accessibility children while the bar shows.
    package var buttons: [NSButton] {
        entries.map(\.button)
    }

    /// Shows a button per action, in `TimelineRowAction` order.
    package func show(_ actions: [TimelineRowAction]) {
        guard actions != entries.map(\.action) else {
            return
        }
        for entry in entries {
            removeArrangedSubview(entry.button)
            entry.button.removeFromSuperview()
        }
        entries = actions.map { action in
            let button = NSButton(title: action.title, target: nil, action: nil)
            button.bezelStyle = .accessoryBarAction
            button.controlSize = .small
            button.setAccessibilityLabel(action.title)
            return HoverEntry(action: action, button: button)
        }
        for entry in entries {
            entry.button.target = self
            entry.button.action = #selector(pressed(_:))
            addArrangedSubview(entry.button)
        }
    }

    /// The background follows the appearance.
    package override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    /// A button was pressed.
    @objc private func pressed(_ sender: NSButton) {
        guard let entry = entries.first(where: { $0.button === sender }) else {
            return
        }
        onAction(entry.action)
    }
}

/// One button of the bar with its action.
nonisolated private struct HoverEntry {
    /// The action.
    let action: TimelineRowAction
    /// The button.
    let button: NSButton
}
