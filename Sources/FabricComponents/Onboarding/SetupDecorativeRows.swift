package import AppKit

/// Size of the application mark beside its name in compact identity headers.
nonisolated package enum ApplicationIdentityMetrics {
    /// The square occupied by the application icon.
    package static let iconSide: CGFloat = 36
}

/// A native action and the space the page gives its title or full face.
@MainActor
package struct SetupActionSlot {
    /// The existing action while the column changes size.
    package let view: NSView
    /// Its measured size in the row.
    let size: CGSize
    /// The gap if placed beside the previous action.
    let gap: CGFloat
    /// Places the control using its native hit geometry.
    let place: (CGRect) -> Void

    /// Supplies a native control and the same placement rules used in its own button component.
    package init(view: NSView, size: CGSize, gap: CGFloat, place: @escaping (CGRect) -> Void) {
        self.view = view
        self.size = size
        self.gap = gap
        self.place = place
    }
}

/// Measured header, divider and step actions on the centred sign-in and leading onboarding pages.
@MainActor
package enum SetupDecorativeRows {
    /// The success symbol and its slot.
    package static let successPointSize: CGFloat = 28
    /// The success symbol's layout height.
    package static let successSide: CGFloat = 32
    /// The gap on each side of the divider's title.
    private static let ruleGap: CGFloat = 20
    /// The height of either divider rule.
    private static let ruleHeight: CGFloat = 1
    /// The gap when an onboarding action wraps onto a new line.
    private static let wrappedActionGap: CGFloat = 12
    /// The gap between neighboring primary and secondary actions.
    package static let stepActionGap: CGFloat = 20
    /// The measured start of the skip title after the preceding action's trailing edge.
    package static let stepSkipGap: CGFloat = 55

    /// Builds a decorative heading image from the host's app icon or success symbol.
    package static func headingImage(_ image: NSImage?, tint: NSColor? = nil, scales: Bool = false) -> NSView {
        let view = NSImageView()
        view.image = image
        view.imageScaling = scales ? .scaleProportionallyUpOrDown : .scaleNone
        view.contentTintColor = tint
        view.setAccessibilityElement(false)
        view.cell?.setAccessibilityElement(false)
        return view
    }

    /// Centres the square header on the sign-in column, keeping a server tile's accessible name.
    package static func header(_ view: NSView, side: CGFloat) -> SetupRow {
        SetupRow(kind: .header, height: side, views: [view]) { frame in
            view.frame = CGRect(x: frame.midX - side / 2, y: frame.minY, width: side, height: side)
        }
    }

    /// Draws a hairline on each side of the passive, spoken divider word.
    package static func divider(_ word: SetupFormLabel, in width: CGFloat, rule: @escaping (NSAppearance) -> NSColor) -> SetupRow {
        let left = SetupRuleView(colour: rule)
        let right = SetupRuleView(colour: rule)
        let wordWidth = min(width, word.unwrappedWidth)
        let height = word.height(forColumnWidth: wordWidth)
        return SetupRow(kind: .divider, height: height, views: [left, word, right]) { frame in
            word.frame = CGRect(x: (frame.midX - wordWidth / 2).rounded(), y: frame.minY, width: wordWidth, height: height)
            let ruleY = frame.midY.rounded()
            left.frame = CGRect(x: frame.minX, y: ruleY, width: max(0, word.frame.minX - frame.minX - ruleGap), height: ruleHeight)
            right.frame = CGRect(
                x: word.frame.maxX + ruleGap, y: ruleY, width: max(0, frame.maxX - word.frame.maxX - ruleGap), height: ruleHeight)
        }
    }

    /// Fits native buttons in reading order, with a new row when the next button reaches the column's edge; with
    /// `trailing`, each row of buttons ends at the column's trailing edge, as a sheet's footer does.
    package static func actions(
        _ actions: [SetupActionSlot], width: CGFloat, lineHeight: CGFloat, trailing: Bool = false
    ) -> SetupRow {
        var positions: [CGPoint] = []
        var rowOf: [CGFloat] = []
        var x: CGFloat = 0
        var row: CGFloat = 0
        for (index, item) in actions.enumerated() {
            let gap = index == 0 ? 0 : item.gap
            if index > 0, x + gap + item.size.width > width {
                x = 0
                row += 1
            } else {
                x += gap
            }
            rowOf.append(row)
            positions.append(CGPoint(x: x, y: row * (lineHeight + wrappedActionGap) + ((lineHeight - item.size.height) / 2).rounded()))
            x += item.size.width
        }
        let height = (row + 1) * lineHeight + row * wrappedActionGap
        if trailing {
            var ends: [CGFloat: CGFloat] = [:]
            for (index, item) in actions.enumerated() {
                ends[rowOf[index]] = max(ends[rowOf[index]] ?? 0, positions[index].x + item.size.width)
            }
            for index in positions.indices {
                positions[index].x += width - (ends[rowOf[index]] ?? width)
            }
        }
        let origins = positions
        return SetupRow(kind: .buttons, height: height, views: actions.map(\.view)) { frame in
            for (item, origin) in zip(actions, origins) {
                item.place(CGRect(x: frame.minX + origin.x, y: frame.minY + origin.y, width: item.size.width, height: item.size.height))
            }
        }
    }
}

/// A passive hairline adapting to the setup page's effective appearance.
private final class SetupRuleView: NSView {
    /// Reads the divider role in the current appearance.
    private let colour: (NSAppearance) -> NSColor

    /// Creates a rule with no accessible action.
    init(colour: @escaping (NSAppearance) -> NSColor) {
        self.colour = colour
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = colour(effectiveAppearance).cgColor
        setAccessibilityElement(false)
    }

    /// Rules are created in code only.
    required init?(coder: NSCoder) { nil }

    /// Resolves the role again when the page changes appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = colour(effectiveAppearance).cgColor
    }
}
