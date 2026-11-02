/// The constructs of a maths list, each set by its rule in the TeXbook's Appendix G: fractions (rule 15), radicals
/// (rule 11), large operators and their limits (rule 13), delimiters (rule 19), accents (rule 12), over- and
/// underlines (rules 9 and 10) and arrays.
extension MathsTypesetter {
    // MARK: - Fractions

    /// A fraction: the numerator raised by `num1` (display) or `num2`, the denominator lowered by `denom1` or
    /// `denom2`, both moved apart until they clear the bar by three rule thicknesses in display style and one
    /// otherwise; the bar sits on the maths axis and is as wide as the wider part. A null delimiter's space pads both
    /// sides, or the binomial's parentheses do.
    func fraction(_ fraction: MathsFraction, in outer: MathsStyle) -> MathsBox {
        let style: MathsStyle =
            switch fraction.style {
            case .inherited: outer
            case .display: MathsStyle(level: .display, cramping: outer.cramping)
            case .text: MathsStyle(level: .text, cramping: outer.cramping)
            }
        let parameters = parameters(style)
        let numerator = box(of: fraction.numerator, in: style.numerator)
        let denominator = box(of: fraction.denominator, in: style.denominator)
        let display = style.level == .display
        let width = max(numerator.width, denominator.width)
        var up: Double
        var down = display ? parameters.denom1 : parameters.denom2
        var rules: [MathsItem] = []
        switch fraction.bar {
        case .none:
            up = display ? parameters.num1 : parameters.num3
            let least = (display ? 7 : 3) * parameters.ruleThickness
            let clearance = (up - numerator.depth) - (denominator.height - down)
            if clearance < least {
                up += (least - clearance) / 2
                down += (least - clearance) / 2
            }
        case .rule:
            up = display ? parameters.num1 : parameters.num2
            let thickness = parameters.ruleThickness
            let least = display ? 3 * thickness : thickness
            let axis = parameters.axisHeight
            let above = (up - numerator.depth) - (axis + thickness / 2)
            if above < least {
                up += least - above
            }
            let below = (axis - thickness / 2) - (denominator.height - down)
            if below < least {
                down += least - below
            }
            rules.append(.rule(MathsRule(x: 0, y: axis - thickness / 2, width: width, height: thickness)))
        }
        let stack = MathsBox(
            width: width, height: up + numerator.height, depth: down + denominator.depth,
            items: rules + numerator.items(shiftedBy: (width - numerator.width) / 2, up)
                + denominator.items(shiftedBy: (width - denominator.width) / 2, -down))
        switch fraction.delimiters {
        case .none:
            return MathsBox.row([.space(parameters.nullDelimiterSpace), stack, .space(parameters.nullDelimiterSpace)])
        case .parentheses:
            let height = display ? parameters.delim1 : parameters.delim2
            return MathsBox.row([
                delimiter(.leftParenthesis, height: height, in: style), stack, delimiter(.rightParenthesis, height: height, in: style),
            ])
        }
    }

    // MARK: - Radicals

    /// A radical: the radicand in the cramped style under a bar one rule thick, with the clearance of rule 11
    /// (a quarter of the x-height plus a rule thickness in display style); the sign is drawn as strokes as tall as
    /// the radicand and the clearance, and grows with it. An index is set in script-script style, raised to 60% of
    /// the sign's height and kerned into its notch, as plain TeX's `\root` does.
    func radical(_ radical: MathsRadical, in style: MathsStyle) -> MathsBox {
        let parameters = parameters(style)
        let thickness = parameters.ruleThickness
        let body = box(of: radical.radicand, in: style.cramped)
        let phi = style.level == .display ? parameters.xHeight : thickness
        let clearance = thickness + phi / 4
        let top = body.height + clearance
        let bottom = -(body.depth + parameters.size * 0.08)
        let height = top + thickness - bottom
        let signWidth = parameters.size * 0.62 + height * 0.1
        let tick = min(height * 0.5, parameters.size * 0.55)
        let start = MathsPoint(x: 0, y: bottom + tick * 0.82)
        let tickTop = MathsPoint(x: signWidth * 0.24, y: bottom + tick)
        let vertex = MathsPoint(x: signWidth * 0.52, y: bottom)
        let end = MathsPoint(x: signWidth, y: top + thickness)
        let sign = MathsBox(
            width: signWidth + body.width, height: top + 2 * thickness, depth: max(body.depth, -bottom),
            items: [
                .polygon(Self.stroke(from: start, to: tickTop, thickness: thickness * 1.1)),
                .polygon(Self.stroke(from: tickTop, to: vertex, thickness: thickness * 2.4)),
                .polygon(Self.stroke(from: vertex, to: end, thickness: thickness)),
                .rule(MathsRule(x: signWidth - thickness / 2, y: top, width: body.width + thickness / 2, height: thickness)),
            ] + body.items(shiftedBy: signWidth, 0))
        guard case .present(let indexList) = radical.index else {
            return sign
        }
        let index = box(of: indexList, in: MathsStyle(level: .scriptScript, cramping: .normal))
        let mu = parameters.mu
        let raise = 0.6 * (sign.height - sign.depth)
        let indexX = 5 * mu
        let signX = indexX + index.width - 10 * mu
        let shift = max(-signX, 0)
        let placedSign = MathsBox(
            width: signX + shift + sign.width, height: sign.height, depth: sign.depth,
            items: sign.items(shiftedBy: signX + shift, 0))
        return placedSign.overlaid(with: index, at: indexX + shift, raisedBy: raise)
    }

    /// The quadrilateral of a straight stroke from `start` to `end`, `thickness` wide across its direction.
    static func stroke(from start: MathsPoint, to end: MathsPoint, thickness: Double) -> [MathsPoint] {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max((dx * dx + dy * dy).squareRoot(), .ulpOfOne)
        let nx = -dy / length * thickness / 2
        let ny = dx / length * thickness / 2
        return [
            MathsPoint(x: start.x + nx, y: start.y + ny), MathsPoint(x: end.x + nx, y: end.y + ny),
            MathsPoint(x: end.x - nx, y: end.y - ny), MathsPoint(x: start.x - nx, y: start.y - ny),
        ]
    }

    // MARK: - Large operators

    /// A large operator: a symbol enlarged in display style (an integral more than a sum, as `cmex10`'s sizes are)
    /// and centred on the axis, or a named function set upright. Its scripts go above and below as limits when it
    /// takes them in display style or `\limits` asked for it (rule 13a), beside it otherwise.
    func largeOperator(_ glyph: MathsOperatorGlyph, scripts: MathsScripts, limits: MathsLimits, in style: MathsStyle) -> MathsBox {
        let parameters = parameters(style)
        let display = style.level == .display
        let nucleus: MathsBox
        switch glyph {
        case .symbol(let symbol):
            nucleus = largeSymbol(symbol, display: display, parameters: parameters)
        case .name(let name):
            nucleus = glyphBox(MathsGlyphText(name), size: parameters.size)
        }
        let above: Bool =
            switch limits {
            case .above: true
            case .beside: false
            case .automatic: display
            }
        guard above else {
            return attach(scripts, to: nucleus, in: style, nucleusIsCharacter: false)
        }
        return self.limits(scripts, on: nucleus, in: style, parameters: parameters)
    }

    /// An operator symbol at its display or text size, centred on the axis.
    private func largeSymbol(_ symbol: MathsGlyphText, display: Bool, parameters: MathsMetrics) -> MathsBox {
        let run = glyphs(symbol, size: parameters.size)
        let natural = run.inkTop + run.inkBottom
        guard natural > 0 else {
            return glyphBox(symbol, size: parameters.size)
        }
        let integral = Self.integrals.contains(symbol.text)
        let target = parameters.size * (integral ? (display ? 2.22 : 1.11) : (display ? 1.4 : 1.0))
        let scaleY = max(target / natural, 1)
        let scaleX = integral ? min(scaleY, display ? 1.3 : 1.1) : scaleY
        let centre = (run.inkTop - run.inkBottom) / 2 * scaleY
        let half = natural * scaleY / 2
        return MathsBox(
            width: run.width * scaleX, height: parameters.axisHeight + half, depth: half - parameters.axisHeight,
            items: [
                .glyphs(MathsGlyphs(
                    text: symbol.text, size: parameters.size, attributes: attributes(symbol, size: parameters.size), x: 0, y: parameters.axisHeight - centre,
                    scaleX: scaleX, scaleY: scaleY, inkTop: run.inkTop, inkBottom: run.inkBottom))
            ])
    }

    /// The integral signs, which TeX draws taller and slanted, without limits by default.
    private static let integrals: Set<String> = ["\u{222B}", "\u{222C}", "\u{222D}", "\u{222E}", "\u{222F}"]

    /// Limits above and below an operator, centred on it, kept `bigOpSpacing` apart from it and padded by
    /// `bigOpSpacing5` (rule 13a).
    private func limits(_ scripts: MathsScripts, on nucleus: MathsBox, in style: MathsStyle, parameters: MathsMetrics) -> MathsBox {
        let upper: MathsBox?
        let lower: MathsBox?
        switch scripts {
        case .none: return nucleus
        case .superscript(let list):
            upper = box(of: list, in: style.superscriptStyle)
            lower = nil
        case .`subscript`(let list):
            upper = nil
            lower = box(of: list, in: style.subscriptStyle)
        case .both(let superscript, let lowered):
            upper = box(of: superscript, in: style.superscriptStyle)
            lower = box(of: lowered, in: style.subscriptStyle)
        }
        let width = max(nucleus.width, upper?.width ?? 0, lower?.width ?? 0)
        var result = MathsBox(
            width: width, height: nucleus.height, depth: nucleus.depth, items: nucleus.items(shiftedBy: (width - nucleus.width) / 2, 0))
        if let upper {
            let gap = max(parameters.bigOpSpacing1, parameters.bigOpSpacing3 - upper.depth)
            let baseline = nucleus.height + gap + upper.depth
            result = result.overlaid(with: upper, at: (width - upper.width) / 2, raisedBy: baseline)
            result.height = baseline + upper.height + parameters.bigOpSpacing5
        }
        if let lower {
            let gap = max(parameters.bigOpSpacing2, parameters.bigOpSpacing4 - lower.height)
            let baseline = nucleus.depth + gap + lower.height
            result = result.overlaid(with: lower, at: (width - lower.width) / 2, raisedBy: -baseline)
            result.depth = baseline + lower.depth + parameters.bigOpSpacing5
        }
        return result
    }

    // MARK: - Delimiters

    /// A `\left…\right` group: each delimiter grows to cover the body around the axis, as rule 19 asks (at least
    /// 90.1% of twice the body's larger extent from the axis, and no more than `\delimitershortfall` short of it).
    func delimited(_ delimited: MathsDelimited, in style: MathsStyle) -> MathsBox {
        let parts = delimited.parts.map { box(of: $0, in: style) }
        let body = MathsBox.row(parts)
        let height = requiredDelimiterHeight(height: body.height, depth: body.depth, in: style)
        var boxes = [delimiter(delimited.left, height: height, in: style)]
        for (offset, part) in parts.enumerated() {
            boxes.append(part)
            if offset < delimited.middles.count {
                boxes.append(delimiter(delimited.middles[offset], height: height, in: style))
            }
        }
        boxes.append(delimiter(delimited.right, height: height, in: style))
        return MathsBox.row(boxes)
    }

    /// The total height a delimiter needs around content of `height` and `depth` (rule 19).
    func requiredDelimiterHeight(height: Double, depth: Double, in style: MathsStyle) -> Double {
        let parameters = parameters(style)
        let extent = max(height - parameters.axisHeight, depth + parameters.axisHeight)
        return max(2 * extent * parameters.delimiterFactor, 2 * extent - parameters.delimiterShortfall)
    }

    /// A delimiter at least `height` tall, centred on the axis: its glyph stretched vertically (and a little in width)
    /// when the glyph alone is shorter. The null delimiter is only its space.
    func delimiter(_ delimiter: MathsDelimiter, height: Double, in style: MathsStyle) -> MathsBox {
        let parameters = parameters(style)
        guard delimiter != .null else {
            return .space(parameters.nullDelimiterSpace)
        }
        let symbol = MathsGlyphText(delimiter.glyph)
        let run = glyphs(symbol, size: parameters.size)
        let natural = run.inkTop + run.inkBottom
        guard natural > 0 else {
            return glyphBox(symbol, size: parameters.size)
        }
        let scaleY = max(height / natural, 1)
        let scaleX = min(1 + (scaleY - 1) * 0.1, 1.4)
        let centre = (run.inkTop - run.inkBottom) / 2 * scaleY
        let half = natural * scaleY / 2
        return MathsBox(
            width: run.width * scaleX, height: parameters.axisHeight + half, depth: half - parameters.axisHeight,
            items: [
                .glyphs(MathsGlyphs(
                    text: symbol.text, size: parameters.size, attributes: attributes(symbol, size: parameters.size), x: 0, y: parameters.axisHeight - centre,
                    scaleX: scaleX, scaleY: scaleY, inkTop: run.inkTop, inkBottom: run.inkBottom))
            ])
    }

    /// A fixed-size delimiter (`\big` and its relatives): as tall as rule 19 makes a delimiter around plain TeX's
    /// strut of `ems` (8.5, 11.5, 14.5 or 17.5 points at 10 points).
    func sizedDelimiter(_ delimiter: MathsDelimiter, step: MathsDelimiterStep, in style: MathsStyle) -> MathsBox {
        let height = requiredDelimiterHeight(height: step.ems * baseSize, depth: 0, in: style)
        return self.delimiter(delimiter, height: height, in: style)
    }

    // MARK: - Accents and lines

    /// An accent centred over its base (set cramped), its ink a small gap above the base or the x-height, whichever
    /// is higher; a wide accent stretches to nine tenths of the base.
    func accent(_ accent: MathsAccent, over base: MathsList, in style: MathsStyle) -> MathsBox {
        let parameters = parameters(style)
        let body = box(of: base, in: style.cramped)
        let size = accent == .vector ? parameters.size * 0.75 : parameters.size
        let run = glyphs(MathsGlyphText(accent.glyph), size: size)
        let scaleX = accent.stretches && run.inkWidth > 0 ? max(body.width * 0.9 / run.inkWidth, 1) : 1
        let inkBottom = max(body.height, parameters.xHeight) + parameters.size * 0.06
        let y = inkBottom + run.inkBottom
        let x = body.width / 2 - (run.inkLeft + run.inkWidth / 2) * scaleX
        let mark = MathsGlyphs(
            text: accent.glyph, size: size, attributes: attributes(MathsGlyphText(accent.glyph), size: size), x: x, y: y, scaleX: scaleX,
            scaleY: 1, inkTop: run.inkTop, inkBottom: run.inkBottom)
        return MathsBox(
            width: body.width, height: max(body.height, y + run.inkTop), depth: body.depth, items: body.items + [.glyphs(mark)])
    }

    /// A rule three rule thicknesses above (rule 9, the list cramped) or below (rule 10) a list, one thick, with one
    /// more thickness of space beyond it.
    func line(_ placement: MathsLinePlacement, _ list: MathsList, in style: MathsStyle) -> MathsBox {
        let thickness = parameters(style).ruleThickness
        switch placement {
        case .over:
            let body = box(of: list, in: style.cramped)
            let rule = MathsRule(x: 0, y: body.height + 3 * thickness, width: body.width, height: thickness)
            return MathsBox(width: body.width, height: rule.top + thickness, depth: body.depth, items: body.items + [.rule(rule)])
        case .under:
            let body = box(of: list, in: style)
            let rule = MathsRule(x: 0, y: -(body.depth + 4 * thickness), width: body.width, height: thickness)
            return MathsBox(width: body.width, height: body.height, depth: body.depth + 5 * thickness, items: body.items + [.rule(rule)])
        }
    }

    // MARK: - Arrays

    /// A matrix, `cases`, `aligned` or `array`: cells in text or display style, rows at least a strut apart
    /// (`\baselineskip` 1.2 em, split 70/30 above and below the baseline, plus `\jot` between display rows), columns
    /// aligned and spaced as the environment says, the whole centred on the axis between delimiters that cover it.
    func array(_ array: MathsArray, in style: MathsStyle) -> MathsBox {
        let parameters = parameters(style)
        let cellStyle: MathsStyle =
            switch array.cellStyle {
            case .text: MathsStyle(level: .text, cramping: style.cramping)
            case .display: MathsStyle(level: .display, cramping: style.cramping)
            }
        let cells = array.rows.map { row in row.map { box(of: $0, in: cellStyle) } }
        let columnCount = cells.map(\.count).max() ?? 0
        let columnWidths = (0..<columnCount).map { column in
            cells.map { $0.indices.contains(column) ? $0[column].width : 0 }.max() ?? 0
        }
        let baselineSkip = 1.2 * baseSize
        let jot = array.cellStyle == .display ? 0.3 * baseSize : 0
        let heights = cells.map { row in max(row.map(\.height).max() ?? 0, 0.7 * baselineSkip) }
        let depths = cells.map { row in max(row.map(\.depth).max() ?? 0, 0.3 * baselineSkip) }
        let total = zip(heights, depths).map { $0 + $1 }.reduce(0, +) + jot * Double(max(cells.count - 1, 0))
        let top = parameters.axisHeight + total / 2
        var columnStarts: [Double] = []
        var x = 0.0
        for column in 0..<columnCount {
            columnStarts.append(x)
            x += columnWidths[column] + (column + 1 < columnCount ? gap(after: column, in: array.spacing) : 0)
        }
        var items: [MathsItem] = []
        var y = top
        for (rowIndex, row) in cells.enumerated() {
            let baseline = y - heights[rowIndex]
            for (column, cell) in row.enumerated() {
                let slack = columnWidths[column] - cell.width
                let offset: Double =
                    switch alignment(of: column, in: array) {
                    case .left: 0
                    case .center: slack / 2
                    case .right: slack
                    }
                items += cell.items(shiftedBy: columnStarts[column] + offset, baseline)
            }
            y = baseline - depths[rowIndex] - jot
        }
        let body = MathsBox(width: x, height: top, depth: total - top, items: items)
        guard array.left != .null || array.right != .null else {
            return body
        }
        let height = requiredDelimiterHeight(height: body.height, depth: body.depth, in: style)
        return MathsBox.row([delimiter(array.left, height: height, in: style), body, delimiter(array.right, height: height, in: style)])
    }

    /// The space after `column`.
    private func gap(after column: Int, in spacing: MathsColumnSpacing) -> Double {
        switch spacing {
        case .uniform(let ems): ems * baseSize
        case .pairs(let ems): column % 2 == 0 ? 0 : ems * baseSize
        }
    }

    /// How `column` aligns: `aligned` alternates right and left, the others repeat their last alignment.
    private func alignment(of column: Int, in array: MathsArray) -> MathsColumnAlignment {
        if case .pairs = array.spacing {
            return column % 2 == 0 ? .right : .left
        }
        return column < array.alignments.count ? array.alignments[column] : array.alignments.last ?? .center
    }
}

/// What a large operator shows.
enum MathsOperatorGlyph {
    /// A symbol, enlarged and centred on the axis.
    case symbol(MathsGlyphText)
    /// A named function, upright.
    case name(String)
}
