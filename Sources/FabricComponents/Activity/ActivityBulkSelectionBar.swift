package import AppKit

/// The toolbar shown for a selection frozen by the Activity host.
package final class ActivityBulkSelectionBar: NSView {
    private let check = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let count = NSTextField(labelWithString: "")
    private let read = NSButton(title: "Mark as Read", target: nil, action: nil)
    private let clear = NSButton(title: "Clear", target: nil, action: nil)
    private let cancel = NSButton(title: "", target: nil, action: nil)
    private var onAction: ((ActivityFeedAction) -> Void)?

    package override init(frame: CGRect) {
        super.init(frame: frame)
        check.allowsMixedState = true
        check.setAccessibilityLabel("Select this page")
        cancel.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: nil)
        cancel.imagePosition = .imageOnly
        cancel.isBordered = false
        cancel.setAccessibilityLabel("Deselect all")
        cancel.toolTip = "Deselect all"
        count.setAccessibilityRole(.staticText)
        count.lineBreakMode = .byTruncatingTail
        put([check, count, read, clear, cancel])
        for (button, action) in [(check, #selector(checkPage)), (read, #selector(markRead)),
                                 (clear, #selector(clearSelection)), (cancel, #selector(cancelSelection))] {
            button.target = self
            button.action = action
        }
    }

    package required init?(coder: NSCoder) { nil }

    func setPageLabel(_ title: String) { check.setAccessibilityLabel(title) }

    package func show(_ state: ActivityFeedState, style: ActivityFeedStyle, labels: ActivityFeedLabels = .init(), onAction: @escaping (ActivityFeedAction) -> Void) {
        self.onAction = onAction
        count.font = style.font(13, emphasized: true)
        count.textColor = style.ink
        count.stringValue = labels.selected(state.checkedCount)
        read.title = labels.markRead
        cancel.setAccessibilityLabel(labels.deselect)
        cancel.toolTip = labels.deselect
        check.state = state.pageCheck
        read.isEnabled = state.canMarkRead && !state.isLoading
        clear.isEnabled = !state.isLoading
        clear.title = state.cleared ? labels.restore : labels.clear
    }

    private func put(_ views: [NSView]) {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        count.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @objc private func checkPage() { onAction?(.checkPage) }
    @objc private func markRead() { onAction?(.markCheckedRead) }
    @objc private func clearSelection() { onAction?(.clearChecked) }
    @objc private func cancelSelection() { onAction?(.cancelSelection) }
}
