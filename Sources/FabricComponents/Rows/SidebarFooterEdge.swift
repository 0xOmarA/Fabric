package import AppKit

/// The deliberate end of a scrolling sidebar above its health footer.
package final class SidebarFooterEdge: NSView {
    package static let breathingSpace: CGFloat = 8
    package static let ruleHeight: CGFloat = 1
    package static var reserve: CGFloat { breathingSpace + ruleHeight }

    private let ink: (NSAppearance) -> NSColor

    package init(ink: @escaping (NSAppearance) -> NSColor) {
        self.ink = ink
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    package required init?(coder: NSCoder) { nil }

    package override func hitTest(_ point: CGPoint) -> NSView? { nil }

    package override func draw(_ dirtyRect: CGRect) {
        ink(effectiveAppearance).setFill()
        bounds.fill()
    }

    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// Leaves a section heading with its first row at the initial scroll position.
    package static func initialHeight(_ height: CGFloat, section: ClosedRange<CGFloat>?) -> CGFloat {
        guard let section, section.lowerBound > 0, section.lowerBound < height, height < section.upperBound else {
            return height
        }
        return section.lowerBound
    }
}
