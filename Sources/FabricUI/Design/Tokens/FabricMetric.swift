package import QuartzCore

/// What a metric token follows (2.3's "× s" column).
nonisolated package enum MetricScaling: Sendable, Hashable, CaseIterable {
    /// The same at every size.
    case fixed
    /// Multiplied by `TranscriptScale`'s factor.
    case transcript
    /// The list pane's size (`ListSize`).
    case list
}

/// The spacing, radii and sizes of DESIGN.md 2.3 to 2.5 as typed values, read from `MetricToken`'s numbers so the
/// spec's table and the code have one source.
///
/// ```swift
/// let gutter = FabricMetric.cardGutter(windowWidth: 1440, floatingAllowed: ShellLayout.floatingAllowed)   // 8
/// let radius = FabricMetric.avatarRadius(side: 36)                                                      // 8
/// ```
nonisolated package enum FabricMetric {
    /// The first value of a one-number token, at the default sizes.
    package static subscript(_ token: MetricToken) -> CGFloat {
        token.numbers.first ?? 0
    }

    /// A transcript token at `scale`: the value times the factor (2.3).
    package static func scaled(_ token: MetricToken, _ scale: TranscriptScale) -> CGFloat {
        switch token.scaling {
        case .transcript: self[token] * scale.factor
        case .fixed, .list: self[token]
        }
    }

    /// A list token at `size`: the medium value, or the small and large values the table gives in brackets; a token
    /// with no bracketed values is the same at every size.
    package static func listValue(_ token: MetricToken, _ size: ListSize) -> CGFloat {
        let numbers = token.numbers
        guard numbers.count >= 3 else {
            return self[token]
        }
        switch size {
        case .small: return numbers[1]
        case .medium: return numbers[0]
        case .large: return numbers[2]
        }
    }

    /// `cardGutter` (2.3, 2.9.12): 8 pt of field in the floating layout, 0 below `narrowWidth` or when floating is not
    /// allowed.
    package static func cardGutter(windowWidth: CGFloat, floatingAllowed: Bool) -> CGFloat {
        isFloating(windowWidth: windowWidth, floatingAllowed: floatingAllowed) ? self[.cardGutter] : 0
    }

    /// Whether the shell floats its cards at `windowWidth` (2.9.12's table).
    package static func isFloating(windowWidth: CGFloat, floatingAllowed: Bool) -> Bool {
        floatingAllowed && windowWidth >= self[.narrowWidth]
    }

    /// `searchFieldWidth` (2.5): the system's width of the toolbar's centred search field, the same at every window
    /// width. R4 (DESIGN.md 4.2) measured 325 pt at 760, 1100, 1440 and 1680 pt on macOS 27's compact toolbar, which
    /// ignores `preferredWidthForSearchField`, so the shell sets no width and geometry checks compare against this one.
    package static var searchFieldWidth: CGFloat {
        self[.searchFieldWidth]
    }

    /// The avatar radius for a side (C28's table, 2.4 `avatarRadius`): the table's value at a listed size, else the
    /// value between the neighbours, interpolated and rounded to 0.5 pt, held at the ends.
    package static func avatarRadius(side: CGFloat) -> CGFloat {
        interpolatedTable(MetricToken.avatarRadius.numbers.dropLast(), at: side)
    }

    /// The presence dot's diameter for an avatar side (C28's table, 2.5 `presenceDot`); avatars under 18 pt carry
    /// none.
    package static func presenceDot(side: CGFloat) -> CGFloat? {
        let table = MetricToken.presenceDot.numbers
        guard let smallest = table.dropFirst().first, side >= smallest else {
            return nil
        }
        return interpolatedTable(table[...], at: side)
    }

    /// The away ring's stroke (C29): 1.5 pt, 2 pt above 24 pt.
    package static func presenceRingWidth(side: CGFloat) -> CGFloat {
        side > 24 ? 2 : 1.5
    }

    /// The corner badge's side (2.5 `cornerBadge`): 40 percent of the avatar, at least 10 pt.
    package static func cornerBadge(side: CGFloat) -> CGFloat {
        let numbers = MetricToken.cornerBadge.numbers
        return max(numbers[1], side * numbers[0] / 100)
    }

    /// The cut-out's width around overlapping parts (C28): 1.5 pt up to 24 pt, 2 pt above.
    package static func cutOutWidth(side: CGFloat) -> CGFloat {
        side > 24 ? 2 : 1.5
    }

    /// `listRowPitch` (2.5) at `size`.
    package static func listRowPitch(_ size: ListSize) -> CGFloat {
        listValue(.listRowPitch, size)
    }

    /// `listRowAvatar` (2.5) at `size`.
    package static func listRowAvatar(_ size: ListSize) -> CGFloat {
        listValue(.listRowAvatar, size)
    }

    /// `listCountPill`'s height (2.5) at `size`: 18 pt, 16 small, 20 large.
    package static func listCountPillHeight(_ size: ListSize) -> CGFloat {
        let numbers = MetricToken.listCountPill.numbers
        switch size {
        case .small: return numbers[3]
        case .medium: return numbers[0]
        case .large: return numbers[4]
        }
    }

    /// `listCountPill`'s side padding (2.5), 5.5 pt.
    package static var listCountPillPadding: CGFloat {
        MetricToken.listCountPill.numbers[2]
    }

    /// `sheetWidth` (2.5, C67) for a sheet's kind.
    package static func sheetWidth(_ kind: SheetWidth) -> CGFloat {
        let numbers = MetricToken.sheetWidth.numbers
        switch kind {
        case .shortForm: return numbers[0]
        case .standard: return numbers[1]
        case .tabbed: return numbers[2]
        }
    }

    /// A value from a "value at size" table, interpolated between neighbours, rounded to 0.5 pt, held at both ends.
    private static func interpolatedTable(_ flat: ArraySlice<CGFloat>, at side: CGFloat) -> CGFloat {
        let values = Array(flat)
        var pairs: [(side: CGFloat, value: CGFloat)] = []
        var index = 0
        while index + 1 < values.count {
            pairs.append((side: values[index + 1], value: values[index]))
            index += 2
        }
        guard let first = pairs.first, let last = pairs.last else {
            return 0
        }
        if side <= first.side {
            return first.value
        }
        if side >= last.side {
            return last.value
        }
        for (lower, upper) in zip(pairs, pairs.dropFirst()) where side <= upper.side {
            let fraction = (side - lower.side) / (upper.side - lower.side)
            return TextScaling.roundedToHalf(lower.value + (upper.value - lower.value) * fraction)
        }
        return last.value
    }
}

/// The three sheet widths of 2.5 and C67; no sheet takes another.
nonisolated package enum SheetWidth: Sendable, Hashable, CaseIterable {
    /// 420 pt: a short form.
    case shortForm
    /// 520 pt: the standard sheet.
    case standard
    /// A sheet with tabs (room details) or the seven-tile verification row.
    case tabbed
}
