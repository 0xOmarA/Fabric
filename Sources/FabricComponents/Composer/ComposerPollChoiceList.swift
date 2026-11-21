package import AppKit

/// A bounded list of native choice fields under the poll editor's fixed header (DESIGN C44 and C55).
package final class ComposerPollChoiceList: NSScrollView {
    /// The poll header stays above the list as it scrolls.
    nonisolated package static let headerHeight: CGFloat = 36
    /// A choice keeps its full height even when only a few fit.
    nonisolated package static let fieldHeight: CGFloat = 32
    /// The rounded corners of each poll choice.
    nonisolated package static let fieldRadius: CGFloat = 6
    /// The separation between choices.
    nonisolated package static let fieldGap: CGFloat = 6
    /// Space after the choice viewport, including the separator under the poll.
    nonisolated package static let footerHeight: CGFloat = fieldGap + separatorHeight
    /// The rule across the end of the band.
    private nonisolated static let separatorHeight: CGFloat = 1
    /// The poll controls have the same 24 pt hit target.
    fileprivate static let toolSide: CGFloat = 24
    /// The clear space between a choice and its Remove button.
    private static let removeGap: CGFloat = 4

    /// The flipped document keeps choices in their spoken order.
    package let choices = ChoiceDocument()

    /// A transparent vertical viewport for native editing controls.
    package init() {
        super.init(frame: .zero)
        borderType = .noBorder
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = choices
        identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-choices")
    }

    /// Choice lists are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// The measured height of all the choices and the gaps between them.
    nonisolated package static func contentHeight(fields: Int) -> CGFloat {
        CGFloat(fields) * fieldHeight + CGFloat(max(fields - 1, 0)) * fieldGap
    }

    /// Preserves one full choice when possible and keeps the whole composer inside the card.
    nonisolated package static func viewportHeight(fields: Int, target: CGFloat, available: CGFloat) -> CGFloat {
        // The glass snaps its origin to points. A fractional viewport otherwise puts the header a fraction above it.
        min(contentHeight(fields: fields), max(target, fieldHeight), max(available, 0)).rounded(.down)
    }

    /// Fixes the viewport beneath the header while keeping every choice in the scrollable document.
    package func place(width: CGFloat, bandHeight: CGFloat, fields: Int) {
        frame = CGRect(x: 0, y: Self.headerHeight, width: width, height: max(bandHeight - Self.headerHeight - Self.footerHeight, 0))
        choices.frame = CGRect(x: 0, y: 0, width: width, height: Self.contentHeight(fields: fields))
    }

    /// Mounts the real controls in their scroll document without changing any field editor.
    package func placeChoices(fields: [NSView], removeButtons: [NSView], inset: CGFloat, direction: NSUserInterfaceLayoutDirection) {
        let width = max(choices.bounds.width - 2 * inset, 0)
        let side = Self.toolSide
        var y: CGFloat = 0
        for (field, remove) in zip(fields, removeButtons) where !field.isHidden {
            let occupied = remove.isHidden ? 0 : side + Self.removeGap
            let line = CGRect(x: inset, y: y, width: max(width - occupied, 0), height: Self.fieldHeight)
            let removeFrame = CGRect(x: inset + width - side, y: y + (Self.fieldHeight - side) / 2, width: side, height: side)
            field.frame = Self.fromLeading(line, width: choices.bounds.width, direction: direction)
            remove.frame = Self.fromLeading(removeFrame, width: choices.bounds.width, direction: direction)
            y += Self.fieldHeight + Self.fieldGap
        }
    }

    /// Mirrors a choice or header action from the leading edge.
    fileprivate static func fromLeading(_ frame: CGRect, width: CGFloat, direction: NSUserInterfaceLayoutDirection) -> CGRect {
        if direction == .rightToLeft {
            return CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
        }
        return frame
    }

    /// The native field document reads from top to bottom.
    package final class ChoiceDocument: NSView {
        /// Positions the first choice next to the header.
        override package var isFlipped: Bool { true }
    }
}

/// The fixed poll header keeps the option menu and Cancel visible while the choices scroll.
package enum ComposerPollHeader {
    /// The title and option share the standard tool-row spacing.
    private static let menuGap: CGFloat = 8
    /// The measured poll title size.
    package static let titleSize: CGFloat = 13
    /// The small Cancel icon within its native target.
    package static let glyphSize: CGFloat = 12
    /// A native pull-down preserves AppKit's menu navigation and first choice.
    package static func options(font: NSFont, spoken: String) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: true)
        menu.isBordered = false
        menu.font = font
        menu.setAccessibilityLabel(spoken)
        menu.cell?.setAccessibilityLabel(spoken)
        return menu
    }

    /// Keeps the trailing Cancel target fixed for either writing direction.
    package static func place(width: CGFloat, title: NSTextField, options: NSPopUpButton, close: NSView, inset: CGFloat, direction: NSUserInterfaceLayoutDirection) {
        let middle = ComposerPollChoiceList.headerHeight / 2
        let tool = ComposerPollChoiceList.toolSide
        title.sizeToFit()
        options.sizeToFit()
        let name = CGRect(x: inset, y: middle - title.frame.height / 2, width: title.frame.width, height: title.frame.height)
        let menu = CGRect(x: name.maxX + menuGap, y: middle - options.frame.height / 2, width: options.frame.width, height: options.frame.height)
        let cancel = CGRect(x: width - inset - tool, y: middle - tool / 2, width: tool, height: tool)
        for (view, rect) in [(title as NSView, name), (options, menu), (close, cancel)] {
            view.frame = ComposerPollChoiceList.fromLeading(rect, width: width, direction: direction)
        }
    }
}
