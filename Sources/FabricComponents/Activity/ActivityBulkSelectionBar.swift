package import AppKit

/// The toolbar shown for a selection frozen by the Activity host, as Slack's: Mark selected as read and Clear selected
/// after the page checkbox, over a tinted band that counts the selection and offers to select every match.
package final class ActivityBulkSelectionBar: NSView {
    private let read = ActivityToolbarButton(frame: .zero)
    private let clear = ActivityToolbarButton(frame: .zero)
    private let count = NSTextField(labelWithString: "")
    private let expand = NSButton(title: "", target: nil, action: nil)
    private var style = ActivityFeedStyle.system
    private var onAction: ((ActivityFeedAction) -> Void)?
    /// The leading room the feed's page checkbox takes.
    static let leading: CGFloat = 78
    /// The band's top under the buttons' top, and its height.
    static let bandTop: CGFloat = 40
    static let bandHeight: CGFloat = 38

    package override init(frame: CGRect) {
        super.init(frame: frame)
        read.glyph = ActivityFeedGlyphs.markRead(side: 16)
        clear.glyph = ActivityFeedGlyphs.clear(side: 16)
        read.wordsMargin = false
        clear.wordsMargin = false
        count.setAccessibilityRole(.staticText)
        count.lineBreakMode = .byTruncatingTail
        expand.isBordered = false
        for (button, action) in [(read, #selector(markRead)), (clear, #selector(clearSelection)), (expand, #selector(selectEveryMatch))] as [(NSButton, Selector)] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        addSubview(count)
    }

    package required init?(coder: NSCoder) { nil }

    package override var isFlipped: Bool { true }

    func setPageLabel(_ title: String) {}

    package func show(_ state: ActivityFeedState, style: ActivityFeedStyle, labels: ActivityFeedLabels = .init(), onAction: @escaping (ActivityFeedAction) -> Void) {
        self.onAction = onAction
        self.style = style
        read.words = labels.markSelectedRead
        read.name(labels.markSelectedRead)
        clear.words = state.cleared ? labels.restore : labels.clearSelected
        clear.name(clear.words ?? "")
        for button in [read, clear] {
            button.brightInk = true
            button.show(style: style)
        }
        read.isEnabled = state.canMarkRead && !state.isLoading
        clear.isEnabled = !state.isLoading
        count.font = style.controlFont(13)
        count.textColor = style.toolbarText
        count.stringValue = labels.selectedOnPage(state.checkedCount)
        let offers = state.selectAllOffered && state.filteredRowCount != nil
        expand.isHidden = !offers
        if let total = state.filteredRowCount, offers {
            expand.attributedTitle = NSAttributedString(string: labels.selectAll(state.checkedCount, total), attributes: [.font: style.controlFont(13), .foregroundColor: style.link])
        }
        needsLayout = true
        needsDisplay = true
    }

    package override func layout() {
        super.layout()
        var x = Self.leading
        for button in [read, clear] {
            let width = button.intrinsicContentSize.width
            place(button, CGRect(x: x, y: 0, width: width, height: 32))
            x += width + 8
        }
        let height = ceil(count.intrinsicContentSize.height)
        let y = Self.bandTop + (Self.bandHeight - height) / 2
        let countWidth = ceil(count.intrinsicContentSize.width)
        place(count, CGRect(x: 24 - 2, y: y, width: min(countWidth + 4, max(0, bounds.width - 56)), height: height))
        let expandWidth = ceil(expand.intrinsicContentSize.width)
        place(expand, CGRect(x: 24 + countWidth + 8, y: y, width: min(expandWidth, max(0, bounds.width - 64 - countWidth)), height: height))
    }

    package override func draw(_ dirtyRect: NSRect) {
        style.toggleTrack.setFill()
        NSBezierPath(roundedRect: CGRect(x: 16, y: Self.bandTop, width: max(0, bounds.width - 32), height: Self.bandHeight), xRadius: 8, yRadius: 8).fill()
    }

    private func place(_ view: NSView, _ frame: CGRect) {
        view.frame = userInterfaceLayoutDirection == .rightToLeft
            ? CGRect(x: bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height) : frame
    }

    @objc private func markRead() { onAction?(.markCheckedRead) }
    @objc private func clearSelection() { onAction?(.clearChecked) }
    @objc private func selectEveryMatch() { onAction?(.selectAll) }
}
