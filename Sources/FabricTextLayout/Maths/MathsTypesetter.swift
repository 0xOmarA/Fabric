/// Turns a maths list into boxes by the rules of the TeXbook's Appendix G, measuring glyphs with Core Text.
///
/// The typesetter is a pure function of the list, the base size, the colour and the style sheet: it reads no shared
/// state but the per-thread font caches, so a formula measures the same on every thread (ES 1.7.8). It is total:
/// every list the parser makes yields a box. Lists, atoms and scripts are here; the constructs (fractions, roots,
/// delimiters, operators, accents, arrays) are in `MathsConstructs.swift`.
struct MathsTypesetter {
    /// The text-style size of the formula: the bubble's font size.
    let baseSize: Double
    /// The colour of the surrounding text, which every glyph, rule and stroke takes.
    let color: TextColor
    /// The sheet's sizes and colours.
    let metrics: StyleMetrics

    /// The box of `list` set in `style`.
    func box(of list: MathsList, in style: MathsStyle) -> MathsBox {
        var style = style
        var pieces: [MathsPiece] = []
        for node in list.nodes {
            switch node {
            case .style(let change):
                style = style.switched(to: change)
            case .space(let space):
                pieces.append(.kern(width(of: space.amount, in: style)))
            case .atom(let atom):
                pieces.append(.atom(MathsSetAtom(kind: atom.kind, box: box(of: atom, in: style), style: style)))
            }
        }
        return MathsBox.row(spaced(Self.resolvingBinaries(pieces)))
    }

    /// The parameters of `style`'s size.
    func parameters(_ style: MathsStyle) -> MathsMetrics {
        MathsMetrics.of(size: size(of: style), baseSize: baseSize, metrics: metrics)
    }

    /// The font size of `style`.
    func size(of style: MathsStyle) -> Double {
        baseSize * style.scale
    }

    /// The attributes of `text` in the body font at `size`, in the formula's colour.
    func attributes(_ text: MathsGlyphText, size: Double) -> TextAttributes {
        TextAttributes(
            font: FontKey(family: .text, weight: text.weight, slant: text.slant, size: size), color: color, underline: .none,
            baseline: .none, content: .glyphs)
    }

    /// Measures `text` in the body font at `size`, in the formula's colour, once per thread (`MathsThreadCache`).
    func glyphs(_ text: MathsGlyphText, size: Double) -> MathsGlyphRun {
        let attributes = attributes(text, size: size)
        let key = MathsGlyphKey(text: text, attributes: attributes, appearance: metrics.sheet.appearance)
        return MathsThreadCache.current.run(for: key) {
            MathsGlyphRun(text: text.text, attributes: LayoutResources.attributes(for: attributes, metrics: metrics))
        }
    }

    /// The box of a glyph run on the baseline, as tall and deep as its ink.
    func glyphBox(_ text: MathsGlyphText, size: Double) -> MathsBox {
        let run = glyphs(text, size: size)
        return MathsBox(
            width: run.width, height: run.inkTop, depth: run.inkBottom,
            items: [
                .glyphs(MathsGlyphs(
                    text: text.text, size: size, attributes: attributes(text, size: size), x: 0, y: 0, scaleX: 1, scaleY: 1,
                    inkTop: run.inkTop, inkBottom: run.inkBottom))
            ])
    }

    // MARK: - Atoms

    /// The box of one atom with its scripts.
    private func box(of atom: MathsAtom, in style: MathsStyle) -> MathsBox {
        switch atom.nucleus {
        case .largeSymbol(let symbol):
            return largeOperator(.symbol(symbol), scripts: atom.scripts, limits: atom.limits, in: style)
        case .operatorName(let name) where atom.kind == .largeOperator:
            return largeOperator(.name(name), scripts: atom.scripts, limits: atom.limits, in: style)
        case .symbol, .group, .fraction, .radical, .delimited, .sizedDelimiter, .accent, .line, .operatorName, .array:
            let nucleus = box(of: atom.nucleus, in: style)
            return attach(atom.scripts, to: nucleus, in: style, nucleusIsCharacter: Self.isCharacter(atom.nucleus))
        }
    }

    /// The box of a nucleus that is not a large operator.
    private func box(of nucleus: MathsNucleus, in style: MathsStyle) -> MathsBox {
        switch nucleus {
        case .symbol(let symbol): glyphBox(symbol, size: size(of: style))
        case .group(let list): box(of: list, in: style)
        case .fraction(let fraction): self.fraction(fraction, in: style)
        case .radical(let radical): self.radical(radical, in: style)
        case .delimited(let delimited): self.delimited(delimited, in: style)
        case .sizedDelimiter(let delimiter, let step): sizedDelimiter(delimiter, step: step, in: style)
        case .accent(let accent, let base): self.accent(accent, over: base, in: style)
        case .line(let placement, let list): line(placement, list, in: style)
        case .operatorName(let name): glyphBox(MathsGlyphText(name), size: size(of: style))
        case .largeSymbol(let symbol): glyphBox(symbol, size: size(of: style))
        case .array(let array): self.array(array, in: style)
        }
    }

    /// Whether TeX treats the nucleus as a single character, whose scripts are placed from fixed shifts alone
    /// (Appendix G rule 18a).
    private static func isCharacter(_ nucleus: MathsNucleus) -> Bool {
        if case .symbol(let symbol) = nucleus {
            return symbol.text.count == 1 || symbol.text.allSatisfy(\.isNumber)
        }
        return false
    }

    // MARK: - Scripts

    /// `nucleus` with `scripts` beside it (Appendix G rule 18): the superscript raised by at least `sup1`, `sup2` or
    /// `sup3`, the subscript lowered by at least `sub1` or `sub2`, both kept four rule thicknesses apart, and both
    /// starting where the nucleus ends.
    func attach(_ scripts: MathsScripts, to nucleus: MathsBox, in style: MathsStyle, nucleusIsCharacter: Bool) -> MathsBox {
        let current = parameters(style)
        let superscriptStyle = style.superscriptStyle
        let subscriptStyle = style.subscriptStyle
        var up = nucleusIsCharacter ? 0 : nucleus.height - parameters(superscriptStyle).supDrop
        var down = nucleusIsCharacter ? 0 : nucleus.depth + parameters(subscriptStyle).subDrop
        let space = current.scriptSpace
        switch scripts {
        case .none:
            return nucleus
        case .`subscript`(let list):
            let sub = box(of: list, in: subscriptStyle)
            down = max(down, current.sub1, sub.height - current.xHeight * 4 / 5)
            return beside(nucleus, superscript: nil, lowered: Placed(box: sub, shift: down), space: space)
        case .superscript(let list):
            let sup = box(of: list, in: superscriptStyle)
            up = max(up, superscriptShift(style, current), sup.depth + current.xHeight / 4)
            return beside(nucleus, superscript: Placed(box: sup, shift: up), lowered: nil, space: space)
        case .both(let superscriptList, let subscriptList):
            let sup = box(of: superscriptList, in: superscriptStyle)
            let sub = box(of: subscriptList, in: subscriptStyle)
            up = max(up, superscriptShift(style, current), sup.depth + current.xHeight / 4)
            down = max(down, current.sub2)
            let gap = (up - sup.depth) - (sub.height - down)
            let least = 4 * current.ruleThickness
            if gap < least {
                down += least - gap
                let lift = current.xHeight * 4 / 5 - (up - sup.depth)
                if lift > 0 {
                    up += lift
                    down -= lift
                }
            }
            return beside(nucleus, superscript: Placed(box: sup, shift: up), lowered: Placed(box: sub, shift: down), space: space)
        }
    }

    /// The least superscript shift of `style`: `sup1` in display, `sup3` when cramped, `sup2` otherwise.
    private func superscriptShift(_ style: MathsStyle, _ parameters: MathsMetrics) -> Double {
        switch (style.level, style.cramping) {
        case (_, .cramped): parameters.sup3
        case (.display, .normal): parameters.sup1
        case (.text, .normal), (.script, .normal), (.scriptScript, .normal): parameters.sup2
        }
    }

    /// The nucleus with its placed scripts after it, followed by the script space.
    private func beside(_ nucleus: MathsBox, superscript: Placed?, lowered: Placed?, space: Double) -> MathsBox {
        var result = nucleus
        var scriptsWidth = 0.0
        if let superscript {
            result = result.overlaid(with: superscript.box, at: nucleus.width, raisedBy: superscript.shift)
            scriptsWidth = max(scriptsWidth, superscript.box.width)
        }
        if let lowered {
            result = result.overlaid(with: lowered.box, at: nucleus.width, raisedBy: -lowered.shift)
            scriptsWidth = max(scriptsWidth, lowered.box.width)
        }
        result.width = nucleus.width + scriptsWidth + space
        return result
    }

    // MARK: - Spacing

    /// The width of explicit space: maths units shrink with the style, ems are the base size's.
    private func width(of amount: MathsSpaceAmount, in style: MathsStyle) -> Double {
        switch amount {
        case .mu(let units): units * parameters(style).mu
        case .em(let ems): ems * baseSize
        }
    }

    /// The pieces with TeX's inter-atom spaces between adjacent atoms, explicit kerns kept where they are.
    private func spaced(_ pieces: [MathsPiece]) -> [MathsBox] {
        var boxes: [MathsBox] = []
        var previous: MathsAtomKind?
        for piece in pieces {
            switch piece {
            case .kern(let width):
                boxes.append(.space(width))
            case .atom(let atom):
                if let previous {
                    let units = MathsSpacing.mu(between: previous, and: atom.kind, in: atom.style)
                    if units != 0 {
                        boxes.append(.space(units * parameters(atom.style).mu))
                    }
                }
                boxes.append(atom.box)
                previous = atom.kind
            }
        }
        return boxes
    }

    /// The pieces with TeX's binary rule applied (Appendix G rules 5 and 6): a binary operation at the start, at the
    /// end, or after an operator, a relation, an opening or punctuation is ordinary, and so is one before a relation,
    /// a closing or punctuation.
    static func resolvingBinaries(_ pieces: [MathsPiece]) -> [MathsPiece] {
        var resolved = pieces
        var previousIndex: Int?
        for index in resolved.indices {
            guard case .atom(var atom) = resolved[index] else {
                continue
            }
            let previousKind: MathsAtomKind? = previousIndex.flatMap { resolved[$0].kind }
            if atom.kind == .binary {
                switch previousKind {
                case nil, .binary, .largeOperator, .relation, .opening, .punctuation: atom = atom.as(.ordinary)
                case .ordinary, .closing, .inner: break
                }
            }
            if [.relation, .closing, .punctuation].contains(atom.kind), let previousIndex, previousKind == .binary,
                case .atom(let previousAtom) = resolved[previousIndex]
            {
                resolved[previousIndex] = .atom(previousAtom.as(.ordinary))
            }
            resolved[index] = .atom(atom)
            previousIndex = index
        }
        if let last = previousIndex, case .atom(let atom) = resolved[last], atom.kind == .binary {
            resolved[last] = .atom(atom.as(.ordinary))
        }
        return resolved
    }
}

/// An item of a list being set: an atom's box with its class, or explicit space.
enum MathsPiece {
    /// A set atom.
    case atom(MathsSetAtom)
    /// Explicit space.
    case kern(Double)

    /// The class of an atom; nil for space, which TeX's spacing rules look through.
    var kind: MathsAtomKind? {
        switch self {
        case .atom(let atom): atom.kind
        case .kern: nil
        }
    }
}

/// An atom after its nucleus and scripts were set.
struct MathsSetAtom {
    /// Its class, after the binary rule.
    let kind: MathsAtomKind
    /// Its box.
    let box: MathsBox
    /// The style it was set in, which decides the space before it.
    let style: MathsStyle

    /// The same atom of class `kind`.
    func `as`(_ kind: MathsAtomKind) -> MathsSetAtom {
        MathsSetAtom(kind: kind, box: box, style: style)
    }
}

/// A script box and how far it moves from the baseline.
struct Placed {
    /// The box.
    let box: MathsBox
    /// The distance from the nucleus' baseline: up for a superscript, down for a subscript.
    let shift: Double
}
