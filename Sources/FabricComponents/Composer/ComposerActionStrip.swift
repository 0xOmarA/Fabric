package import AppKit

/// Shared group geometry for the tools, formatting actions, rules and overflow menus (DESIGN 3.11.8).
nonisolated package enum ComposerActionStrip {
    /// Positions consecutive actions and puts a separator before the first action of each declared group; each action is
    /// `width` wide but where `widths` gives its own.
    package static func positions(
        count: Int, groupStarts: Set<Int>, leading: CGFloat, ruleGap: CGFloat, width: CGFloat, gap: CGFloat, widths: [Int: CGFloat] = [:]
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
            x += widths[index] ?? width
        }
        return (cells, rules)
    }

    /// Fits the measured format buttons, sending the rest into the native overflow menu; a button is `cell` wide but
    /// where `widths` gives its own (the Paragraph menu's cell).
    @MainActor package static func placeFormatting(
        in bounds: CGRect, buttons: [NSButton], separators: [NSView], more: NSButton, moreRule: NSView, groups: Set<Int>,
        leading: CGFloat, cell: CGSize, gap: CGFloat, ruleGap: CGFloat, band: Bool, direction: NSUserInterfaceLayoutDirection,
        widths: [ObjectIdentifier: CGFloat] = [:]
    ) -> Int {
        let own = Dictionary(uniqueKeysWithValues: buttons.enumerated().compactMap { index, button in widths[ObjectIdentifier(button)].map { (index, $0) } })
        let width = { (index: Int) in own[index] ?? cell.width }
        let places = positions(count: buttons.count, groupStarts: groups, leading: leading, ruleGap: ruleGap, width: cell.width, gap: gap, widths: own)
        let rule = ComposerToolbarMetrics.rule
        // Slack rules off More only where the cut falls between groups; inside a group More takes the next cell's place.
        let overflowGap = { (shown: Int) in groups.contains(shown) && shown > 0 ? 2 * ruleGap + rule.width : gap }
        let limit = bounds.width - leading
        var visible = buttons.count
        if let last = places.cells.last, last + width(buttons.count - 1) > limit {
            visible = places.cells.indices.last { places.cells[$0] + width($0) + overflowGap($0 + 1) + cell.width <= limit }.map { $0 + 1 } ?? 0
        }
        let centre = bounds.height / 2 + (band ? ComposerFieldMetrics.edge / 2 : 0)
        let mirror = direction == .rightToLeft
        for (index, button) in buttons.enumerated() {
            button.isHidden = index >= visible
            let size = CGSize(width: width(index), height: cell.height)
            // In the box's band the cells stand from its top as Slack's do, a point under the separators' middle.
            let midY = band ? ComposerToolbarMetrics.formattingCellTop + size.height / 2 : centre
            button.frame = frame(x: places.cells[index], midY: midY, size: size, width: bounds.width, rtl: mirror)
        }
        for ((index, separator), x) in zip(zip(groups.sorted(), separators), places.rules) {
            separator.isHidden = index >= visible
            separator.frame = frame(x: x, midY: centre, size: rule, width: bounds.width, rtl: mirror)
        }
        let cut = visible < buttons.count
        let lastEnd = visible > 0 ? places.cells[visible - 1] + width(visible - 1) : leading - gap
        more.isHidden = !cut
        moreRule.isHidden = !cut || !groups.contains(visible) || visible == 0
        moreRule.frame = frame(x: lastEnd + ruleGap, midY: centre, size: rule, width: bounds.width, rtl: mirror)
        let moreMid = band ? ComposerToolbarMetrics.formattingCellTop + cell.height / 2 : centre
        more.frame = frame(x: cut ? lastEnd + (visible > 0 ? overflowGap(visible) : gap) : 0, midY: moreMid, size: cell, width: bounds.width, rtl: mirror)
        return visible
    }

    /// Places the tools and More, Add first with Slack's 2 pt after it, with the independent Send control at the opposite
    /// edge.
    @MainActor package static func placeTools(
        in bounds: CGRect, leadingTools: [NSView], addDisc: NSView, more: NSView, send: NSView,
        direction: NSUserInterfaceLayoutDirection, sendWidth: CGFloat = ComposerToolbarMetrics.sendSize.width,
        toolWidths: [ObjectIdentifier: CGFloat] = [:]
    ) {
        let centre = bounds.height - ComposerToolbarMetrics.toolsBottom - ComposerToolbarMetrics.cell / 2
        let side = ComposerToolbarMetrics.cell
        let rtl = direction == .rightToLeft
        var x = ComposerToolbarMetrics.leading
        for (index, control) in (leadingTools + [more]).enumerated() {
            let cell = CGSize(width: toolWidths[ObjectIdentifier(control)] ?? side, height: side)
            control.frame = frame(x: x, midY: centre, size: cell, width: bounds.width, rtl: rtl)
            x += cell.width + (index == 0 && !leadingTools.isEmpty ? ComposerToolbarMetrics.addGap : ComposerToolbarMetrics.gap)
        }
        if let add = leadingTools.first {
            addDisc.frame = add.frame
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
