import AppKit
import FabricComponents
import FabricCore
import FabricStrings
import FabricUI
import Testing

/// A static row with no value is a statement, and a statement wraps at the details panel's 320 pt (N28F-11): a person's
/// page read "Mara Avery's identity chang…", losing the one word that says what happened. Fails if the row keeps its one
/// 54 pt line, if the sentence's field is narrower or shorter than its wrapped text, or if a short statement grows.
@MainActor
struct DetailsStatementRowTests {
    /// A row of `row` laid out `width` pt wide in a window.
    static func laidOut(_ row: DetailsRow, width: CGFloat) -> (view: DetailsRowView, window: NSWindow) {
        let view = DetailsRowView(row: row) { _ in }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
        view.frame = CGRect(x: 0, y: 0, width: width, height: view.height(forWidth: width))
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return (view, window)
    }

    /// The identity-changed sentence of a long name takes two lines in a taller row and its field holds all of it; the
    /// one-line Verified statement keeps the 54 pt row.
    @Test func aLongStatementWrapsAndAShortOneKeepsItsLine() {
        // Arrange
        let long = DetailsRow.staticValue(
            symbol: .exclamationmarkShield, title: L10n.detailsIdentityChanged(name: UserText("Mara Avery-Lindqvist")), value: nil)
        let short = DetailsRow.staticValue(symbol: .checkmarkSealFill, title: L10n.detailsVerified(), value: nil)

        // Act
        let wrapped = Self.laidOut(long, width: 320)
        let single = Self.laidOut(short, width: 320)
        let field = wrapped.view.title
        let needed = field.sizeThatFits(CGSize(width: field.frame.width, height: .greatestFiniteMagnitude))
        let oneLine = single.view.title.frame.height

        // Assert
        #expect(wrapped.view.frame.height > DetailsRowMetrics.row, "the statement row grows by its lines")
        #expect(field.frame.height >= needed.height.rounded(.up) && field.frame.height > oneLine * 1.5, "the field holds every line")
        #expect(field.frame.maxX <= wrapped.view.bounds.width - DetailsRowMetrics.rowInset, "the sentence stays inside the card's inset")
        #expect(field.frame.maxY <= wrapped.view.bounds.height, "the sentence stays inside its row")
        #expect(single.view.frame.height == DetailsRowMetrics.row)
    }
}
