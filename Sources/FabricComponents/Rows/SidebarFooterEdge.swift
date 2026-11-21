package import AppKit

/// The deliberate end of a scrolling sidebar above its health footer.
package final class SidebarFooterEdge: NSView {
    /// Clear space from the rule to the health footer.
    nonisolated package static let breathingSpace: CGFloat = 8
    /// The thickness of the single boundary line.
    nonisolated package static let ruleHeight: CGFloat = 1
    /// Vertical space to reserve above the footer while it shows.
    nonisolated package static var reserve: CGFloat { breathingSpace + ruleHeight }

    /// Resolves the list-rule role at draw time.
    private let ink: (NSAppearance) -> NSColor

    /// Makes the boundary using the host's list palette.
    package init(ink: @escaping (NSAppearance) -> NSColor) {
        self.ink = ink
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// The boundary's colour comes from its host.
    package required init?(coder: NSCoder) { nil }

    /// The edge passes input through.
    package override func hitTest(_ point: CGPoint) -> NSView? { nil }

    /// Fills the rule across the width of the list.
    package override func draw(_ dirtyRect: CGRect) {
        ink(effectiveAppearance).setFill()
        bounds.fill()
    }

    /// Redraws the line in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Leaves a section heading with its first row at the initial scroll position.
    nonisolated package static func initialHeight(_ height: CGFloat, section: ClosedRange<CGFloat>?) -> CGFloat {
        guard let section, section.lowerBound > 0, section.lowerBound < height, height < section.upperBound else {
            return height
        }
        return section.lowerBound
    }
}
