package import AppKit
internal import FabricStrings

/// The rule between the links atop the Home list and its sections (DESIGN.md 3.4.3), Slack's sidebar divider (the
/// reference Slack, 2026-12-05): a 24 pt row with a 1 pt `listDivider` line 12 pt down, inset 12 pt from the pane's inner
/// edges. It takes no hover, no click and no keyboard cursor, and VoiceOver passes over it.
package final class SidebarDividerRowView: NSTableRowView {
    /// The reuse identifier of the rule's row.
    package static let reuseIdentifier = NSUserInterfaceItemIdentifier("roomList.divider")
    var sidebarPalette = SidebarPalette.workspace {
        didSet { if oldValue != sidebarPalette { needsDisplay = true } }
    }
    var listSize = ListSize.medium

    /// An empty row.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The line's rectangle (tests read it back).
    package var ruleRect: NSRect {
        let inset = SidebarRowMetrics.dividerInset
        return NSRect(x: inset, y: inset, width: max(bounds.width - 2 * inset, 0), height: SidebarRowMetrics.dividerThickness)
    }

    /// The line's colour (tests read it back).
    package var ruleColour: NSColor {
        FabricColor.resolved(.listDivider, in: DesignAppearance(effectiveAppearance, contrast: .standard)).color
    }

    /// The same gap can take the first starred conversation. Keep the rows
    /// under the pointer in place for the entire drag.
    var offersStar = false {
        didSet {
            guard oldValue != offersStar else { return }
            setAccessibilityElement(offersStar)
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(offersStar ? L10n.sidebarFavouritesHint() : nil)
            needsDisplay = true
        }
    }

    /// The rule gives way to a labelled drop target only during a drag.
    package override func drawBackground(in dirtyRect: NSRect) {
        if offersStar {
            let label = NSAttributedString(string: L10n.sidebarFavouritesHint(), attributes: [
                .foregroundColor: sidebarPalette.color(.listTextUnread, in: sidebarPalette.appearance(effectiveAppearance)),
                .font: FabricFont.font(.listHint, list: listSize),
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: (bounds.midX - size.width / 2).rounded(), y: (bounds.midY - size.height / 2).rounded()))
            return
        }
        ruleColour.setFill()
        ruleRect.fill(using: .sourceOver)
    }

    /// Never selected.
    package override func drawSelection(in dirtyRect: NSRect) {}

    /// No separators.
    package override func drawSeparator(in dirtyRect: NSRect) {}

    /// Redraws the line in the new appearance.
    package override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
