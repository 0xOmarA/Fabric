import AppKit
import FabricComponents
@testable import FabricPresentation
import FabricUI
import Testing

/// VoiceOver names the two Add Reaction controls of DESIGN.md C49 and C51, whose image is a custom symbol with no
/// description of its own: the hover bar's cell and the pill at the end of the reactions.
@MainActor
struct AddReactionLabelTests {
    /// A window holding `view`, so the accessibility tree is the one VoiceOver walks.
    static func window(holding view: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view.frame = CGRect(x: 10, y: 10, width: 300, height: 60)
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return window
    }

    /// Every cell of the hover bar carries a label, Add Reaction's included, and Add Reaction's and Forward's say so.
    @Test func hoverBarAddReactionCellIsLabelled() {
        // Arrange
        let bar = TimelineHoverBar()
        bar.show([.emoji("🎉"), .addReaction, .reply, .replyInThread, .forward, .more], disabled: [])
        let window = Self.window(holding: bar)

        // Act
        let report = AccessibilityAudit.audit(window.contentView)
        let labels = report.elements.filter { $0.role == .button }.map(\.label)

        // Assert
        #expect(report.findings.isEmpty)
        #expect(labels.contains("Add Reaction"))
        #expect(labels.contains("Forward…"))
    }

    /// The Add Reaction pill that shows on a hovered row with reactions carries its label.
    @Test func addReactionPillIsLabelled() {
        // Arrange
        let pills = ReactionPillsView()
        pills.show([ReactionItem(key: "🔥", count: 2, own: .none)], gating: ReactionGating(adding: .allowed, takingBack: .allowed), hovering: true)
        let window = Self.window(holding: pills)

        // Act
        let report = AccessibilityAudit.audit(window.contentView)
        let labels = report.elements.filter { $0.role == .button }.map(\.label)

        // Assert
        #expect(report.findings.isEmpty)
        #expect(labels.contains("Add Reaction"))
    }
}
