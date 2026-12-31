package import AppKit

/// A selection takes over the filter controls without moving the rows being chosen.
package final class ActivityBulkSelectionBar: FlippedProgrammaticView {
    private let read = ActivityToolbarButton(frame: .zero)
    private let clear = ActivityToolbarButton(frame: .zero)
    private let count = NSTextField(labelWithString: "")
    private let expand = NSButton(title: "", target: nil, action: nil)
    private var onAction: ((ActivityFeedAction) -> Void)?
    private var readTitle = ""
    private var clearTitle = ""
    private var fullWidth: CGFloat = 0
    private var offersAll = false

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

    package func show(_ state: ActivityFeedState, style: ActivityFeedStyle, labels: ActivityFeedLabels = .init(), onAction: @escaping (ActivityFeedAction) -> Void) {
        self.onAction = onAction
        readTitle = labels.markRead
        clearTitle = state.cleared ? labels.restore : labels.clear
        read.words = readTitle
        clear.words = clearTitle
        read.name(labels.markSelectedRead)
        clear.name(state.cleared ? labels.restore : labels.clearSelected)
        for button in [read, clear] {
            button.brightInk = true
            button.show(style: style)
        }
        fullWidth = read.intrinsicContentSize.width + 8 + clear.intrinsicContentSize.width
        read.isEnabled = state.canMarkRead && !state.isLoading
        clear.isEnabled = !state.isLoading
        count.font = style.controlFont(13)
        count.textColor = style.toolbarText
        count.stringValue = labels.selected(state.checkedCount)
        offersAll = state.selectAllOffered && state.filteredRowCount != nil
        if let total = state.filteredRowCount, offersAll {
            expand.attributedTitle = NSAttributedString(string: labels.selectAll(total), attributes: [.font: style.controlFont(13), .foregroundColor: style.link])
        }
        needsLayout = true
        needsDisplay = true
    }

    package override func layout() {
        super.layout()
        let gap: CGFloat = 8
        let room = max(0, bounds.width - 16)
        let countWidth = max(80, ceil(count.intrinsicContentSize.width) + 4)
        let offerWidth = offersAll ? ceil(expand.intrinsicContentSize.width) + gap : 0
        let words = room >= countWidth + gap + fullWidth + offerWidth
        if words != (read.words != nil) {
            read.words = words ? readTitle : nil
            clear.words = words ? clearTitle : nil
        }
        let actions = read.intrinsicContentSize.width + clear.intrinsicContentSize.width + gap
        // The select menu always offers the full set, even if its shortcut won't fit.
        expand.isHidden = !offersAll || room < countWidth + gap + actions + offerWidth
        let width = min(countWidth, max(0, room - gap - actions))
        let height = ceil(count.intrinsicContentSize.height)
        place(count, CGRect(x: 0, y: (32 - height) / 2, width: width, height: height))
        var x = width + gap
        for button in [read, clear] {
            let size = button.intrinsicContentSize
            place(button, CGRect(origin: CGPoint(x: x, y: 0), size: size))
            x += size.width + gap
        }
        if !expand.isHidden {
            place(expand, CGRect(x: x, y: 0, width: offerWidth - gap, height: 32))
        }
    }

    private func place(_ view: NSView, _ frame: CGRect) {
        view.frame = userInterfaceLayoutDirection == .rightToLeft
            ? CGRect(x: bounds.width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height) : frame
    }

    @objc private func markRead() { onAction?(.markCheckedRead) }
    @objc private func clearSelection() { onAction?(.clearChecked) }
    @objc private func selectEveryMatch() { onAction?(.selectAll) }
}
