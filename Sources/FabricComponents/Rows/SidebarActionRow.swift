package import AppKit

/// A compact held item, with a passive or actionable title and separately available trailing commands.
package final class SidebarActionRow: NSView {
    /// A command's visible and spoken labels and its native activation.
    package struct Command {
        /// The visible words.
        let title: String
        /// The complete control label for VoiceOver.
        let spoken: String
        /// What a native click does.
        let perform: () -> Void

        /// The app supplies the actions for the current held item.
        package init(title: String, spoken: String, perform: @escaping () -> Void) {
            self.title = title
            self.spoken = spoken
            self.perform = perform
        }
    }

    /// The row's measured pitch in the sidebar.
    nonisolated package static let height: CGFloat = 28
    /// Space beside the status and the last command.
    private static let inset: CGFloat = 16
    /// Between adjoining commands and the caption.
    private static let gap: CGFloat = 8
    /// The status label or the native open button.
    package let title: NSView
    /// The title's action when there is one.
    package let open: NSButton?
    /// The required command at the trailing edge.
    package let trailingButton: NSButton
    /// The additional command between the required command and the title.
    package let secondButton: NSButton?
    /// The full visible failure sentence and its identity-only version for the narrow row.
    private let captions: (full: NSAttributedString, compact: NSAttributedString?)
    /// Holds the selectors' Swift bodies while the row is mounted.
    private var targets: [Target] = []

    /// A passive status or its local draft action, with separately available trailing actions.
    package init(
        caption: String, compactCaption: String? = nil, captionFont: NSFont, captionInk: NSColor,
        open command: Command?, glyph: NSImage?, glyphInk: NSColor,
        trailing: Command, second: Command?, actionFont: NSFont, actionInk: NSColor
    ) {
        let attributes: [NSAttributedString.Key: Any] = [.font: actionFont, .foregroundColor: actionInk]
        let end = Self.button(trailing, label: NSAttributedString(string: trailing.title, attributes: attributes))
        let preceding = second.map { Self.button($0, label: NSAttributedString(string: $0.title, attributes: attributes)) }
        trailingButton = end.button
        secondButton = preceding?.button
        let captionStyle: [NSAttributedString.Key: Any] = [.font: captionFont, .foregroundColor: captionInk]
        let status = NSAttributedString(string: caption, attributes: captionStyle)
        captions = (status, compactCaption.map { NSAttributedString(string: $0, attributes: captionStyle) })
        let open = command.map { Self.button($0, label: status) }
        self.open = open?.button
        if let open {
            let control = open.button
            control.alignment = .left
            control.imagePosition = .imageLeading
            control.image = glyph
            control.contentTintColor = glyphInk
            control.lineBreakMode = .byTruncatingMiddle
            control.toolTip = caption
            title = control
        } else {
            let label = NSTextField(labelWithAttributedString: status)
            label.maximumNumberOfLines = 1
            label.cell?.wraps = false
            label.cell?.truncatesLastVisibleLine = true
            label.lineBreakMode = .byTruncatingMiddle
            label.toolTip = caption
            label.setAccessibilityLabel(caption)
            label.cell?.setAccessibilityLabel(caption)
            title = label
        }
        super.init(frame: .zero)
        if let open { targets.append(open.target) }
        addSubview(title)
        if let preceding {
            targets.append(preceding.target)
            addSubview(preceding.button)
        }
        targets.append(end.target)
        addSubview(end.button)
        setAccessibilityElement(false)
    }

    /// The host supplies live commands for this row.
    package required init?(coder: NSCoder) { nil }

    /// Gives the commands their full hit frames before fitting the label.
    package override func layout() {
        super.layout()
        var slots = TrailingListRowLayout(in: bounds, inset: Self.inset)
        for action in [trailingButton, secondButton].compactMap({ $0 }) {
            action.frame = slots.reserve(width: ceil(action.intrinsicContentSize.width), gap: Self.gap, y: bounds.minY, height: bounds.height)
        }
        let glyphWidth = open?.image.map { $0.size.width + Self.gap } ?? 0
        let fullWidth = ceil(captions.full.size().width) + glyphWidth + Self.gap
        let words = slots.available < fullWidth ? captions.compact ?? captions.full : captions.full
        if let label = title as? NSTextField, label.attributedStringValue != words {
            label.attributedStringValue = words
        } else if let open, open.attributedTitle != words {
            open.attributedTitle = words
        }
        let height = title is NSTextField ? ceil(title.intrinsicContentSize.height) : bounds.height
        title.frame = CGRect(x: slots.leading, y: bounds.midY - height / 2, width: slots.available, height: height)
    }

    /// A native borderless command keeps one accessibility label and one action target.
    private static func button(_ command: Command, label: NSAttributedString) -> (button: NSButton, target: Target) {
        let target = Target(command.perform)
        let button = NSButton(title: command.title, target: target, action: #selector(Target.run(_:)))
        button.isBordered = false
        button.attributedTitle = label
        button.setAccessibilityLabel(command.spoken)
        button.cell?.setAccessibilityLabel(command.spoken)
        return (button, target)
    }

    /// The native target of a row's button.
    private final class Target: NSObject {
        /// The action supplied by the host.
        private let perform: () -> Void

        /// Retains the action for the lifetime of its control.
        init(_ perform: @escaping () -> Void) { self.perform = perform }

        /// Calls the same action from a click or press.
        @objc func run(_ sender: Any?) { perform() }
    }
}

/// A scrollable stack of recovery rows, with enough room left for the live list below it.
package final class SidebarHeldRows: NSView {
    /// The native viewport for the outstanding items.
    private let scroll = NSScrollView()
    /// The complete stack, including items outside the clip.
    private let document = Document()
    /// Recovery rows in visible order.
    private var entries: [SidebarActionRow] = []

    /// Starts with an empty, transparent scroll area.
    package override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        addSubview(scroll)
        setAccessibilityElement(false)
    }

    /// The caller composes current held items.
    package required init?(coder: NSCoder) { nil }

    /// Height of the stack before the pane limits its viewport.
    package var idealHeight: CGFloat { CGFloat(entries.count) * SidebarActionRow.height }

    /// Leaves the live list visible and starts and ends an overflowing strip on whole rows.
    nonisolated package static func visibleHeight(requested: CGFloat, available: CGFloat, liveList: CGFloat) -> CGFloat {
        let capacity = max(available - liveList, 0)
        guard requested > capacity else { return requested }
        let pitch = SidebarActionRow.height
        let wholeRows = (capacity / pitch).rounded(.down) * pitch
        return wholeRows > 0 ? wholeRows : capacity
    }

    /// Replaces recovered items with the latest snapshot from the caller.
    package func show(_ rows: [SidebarActionRow]) {
        entries.forEach { $0.removeFromSuperview() }
        entries = rows
        entries.forEach(document.addSubview)
        needsLayout = true
    }

    /// Places the first held item at the top of the small scroller.
    package override func layout() {
        super.layout()
        scroll.frame = bounds
        scroll.hasVerticalScroller = idealHeight > bounds.height
        document.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: idealHeight)
        for (index, row) in entries.enumerated() {
            let y = CGFloat(index) * SidebarActionRow.height
            row.frame = CGRect(x: 0, y: y, width: document.bounds.width, height: SidebarActionRow.height)
        }
    }

    /// Uses the top edge as the scroll origin so the first item appears first even when the stack is clipped.
    private final class Document: NSView {
        /// Places each row from the top down.
        override var isFlipped: Bool { true }
    }
}
