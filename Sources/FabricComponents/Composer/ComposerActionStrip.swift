package import AppKit

/// Shared group geometry for the tools, formatting actions, rules and overflow menus (DESIGN 3.11.8).
nonisolated package enum ComposerActionStrip {
    /// Positions consecutive actions and puts a separator before the first action of each declared group.
    package static func positions(
        count: Int, groupStarts: Set<Int>, leading: CGFloat, ruleGap: CGFloat, width: CGFloat, gap: CGFloat
    ) -> (cells: [CGFloat], rules: [CGFloat]) {
        var x = leading
        var cells: [CGFloat] = []
        var rules: [CGFloat] = []
        for index in 0..<count {
            if index > 0 {
                if groupStarts.contains(index) {
                    let rule = x + ruleGap
                    rules.append(rule)
                    x = rule + ComposerToolbarMetrics.rule.width + ruleGap
                } else {
                    x += gap
                }
            }
            cells.append(x)
            x += width
        }
        return (cells, rules)
    }

    /// Fits the measured format buttons, sending the rest into the native overflow menu.
    @MainActor package static func placeFormatting(
        in bounds: CGRect, buttons: [NSButton], separators: [NSView], more: NSButton, moreRule: NSView, groups: Set<Int>,
        leading: CGFloat, cell: CGSize, gap: CGFloat, ruleGap: CGFloat, band: Bool, direction: NSUserInterfaceLayoutDirection
    ) -> Int {
        let places = positions(count: buttons.count, groupStarts: groups, leading: leading, ruleGap: ruleGap, width: cell.width, gap: gap)
        let rule = ComposerToolbarMetrics.rule
        let overflowGap = groups.isEmpty ? gap : 2 * ruleGap + rule.width
        let limit = bounds.width - leading
        var visible = buttons.count
        if let last = places.cells.last, last + cell.width > limit {
            visible = places.cells.lastIndex { $0 + 2 * cell.width + overflowGap <= limit }.map { $0 + 1 } ?? 0
        }
        let centre = bounds.height / 2 + (band ? ComposerFieldMetrics.edge / 2 : 0)
        let mirror = direction == .rightToLeft
        for (index, button) in buttons.enumerated() {
            button.isHidden = index >= visible
            button.frame = frame(x: places.cells[index], midY: centre, size: cell, width: bounds.width, rtl: mirror)
        }
        for ((index, separator), x) in zip(zip(groups.sorted(), separators), places.rules) {
            separator.isHidden = index >= visible
            separator.frame = frame(x: x, midY: centre, size: rule, width: bounds.width, rtl: mirror)
        }
        let cut = visible < buttons.count
        let lastEnd = places.cells.prefix(visible).last.map { $0 + cell.width } ?? leading - overflowGap
        more.isHidden = !cut
        moreRule.isHidden = !cut || groups.isEmpty || visible == 0
        moreRule.frame = frame(x: lastEnd + ruleGap, midY: centre, size: rule, width: bounds.width, rtl: mirror)
        more.frame = frame(x: cut ? lastEnd + overflowGap : 0, midY: centre, size: cell, width: bounds.width, rtl: mirror)
        return visible
    }

    /// Places the four main tools plus Commands or More, with the independent Send control at the opposite edge.
    @MainActor package static func placeTools(
        in bounds: CGRect, leadingTools: [NSView], addDisc: NSView, commands: NSView, more: NSView, separator: NSView, send: NSView,
        direction: NSUserInterfaceLayoutDirection, commandsInMenu: Bool = false, sendWidth: CGFloat = ComposerToolbarMetrics.sendSize.width
    ) {
        let overflow = commandsInMenu || bounds.width < ComposerToolbarMetrics.overflowWidth
        let shown = leadingTools + [overflow ? more : commands]
        let places = positions(
            count: shown.count, groupStarts: overflow ? [] : [leadingTools.count], leading: ComposerToolbarMetrics.leading,
            ruleGap: ComposerToolbarMetrics.ruleGap, width: ComposerToolbarMetrics.cell, gap: ComposerToolbarMetrics.gap)
        let centre = bounds.height - ComposerToolbarMetrics.height / 2
        let side = ComposerToolbarMetrics.cell
        let cell = CGSize(width: side, height: side)
        let rtl = direction == .rightToLeft
        for (control, x) in zip(shown, places.cells) {
            control.frame = frame(x: x, midY: centre, size: cell, width: bounds.width, rtl: rtl)
        }
        if let add = leadingTools.first {
            addDisc.frame = add.frame
        }
        separator.isHidden = overflow
        commands.isHidden = overflow
        more.isHidden = !overflow
        if let x = places.rules.first {
            separator.frame = frame(x: x, midY: centre, size: ComposerToolbarMetrics.rule, width: bounds.width, rtl: rtl)
        }
        let sendSize = CGSize(width: sendWidth, height: ComposerToolbarMetrics.sendSize.height)
        let sendX = bounds.width - ComposerToolbarMetrics.sendTrailing - sendSize.width
        send.frame = frame(x: sendX, midY: centre, size: sendSize, width: bounds.width, rtl: rtl)
    }

    /// Centers and optionally mirrors a cell without changing its native hit dimensions.
    private static func frame(x: CGFloat, midY: CGFloat, size: CGSize, width: CGFloat, rtl: Bool) -> CGRect {
        CGRect(x: rtl ? width - x - size.width : x, y: midY - size.height / 2, width: size.width, height: size.height)
    }
}
