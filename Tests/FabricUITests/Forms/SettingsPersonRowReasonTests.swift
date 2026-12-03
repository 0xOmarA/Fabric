import AppKit
import FabricCore
import Testing

@testable import FabricUI

/// A Banned People row shows a ban's reason whole where it fits in a few lines, and a reason longer than that ends in an
/// ellipsis with the whole reason on hover, never a sentence cut off mid-way with nothing to say so (C-394).
@MainActor
struct SettingsPersonRowReasonTests {
    /// A 241-character reason, as the critic's room had.
    static let reason = String(
        repeating: "The moderators agreed to move the thread about binding proofs elsewhere after repeated warnings. ", count: 3
    ).prefix(241).description

    /// The card holding one banned person whose row's first line is `reason`, laid out 480 pt wide.
    static func card(reason: String) -> (NSWindow, NSTextField?) {
        let row = SettingsPersonRow(
            user: "@bob:example.org", name: UserText("Bob Stone"), lines: [reason, "Banned by Alice on 3 Nov"], spoken: "Bob Stone", button: nil)
        let card = SettingsCardView.make(rows: [.person(row)], target: nil, readOnly: false)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = card
        card.layoutSubtreeIfNeeded()
        return (window, labels(in: card).first { $0.stringValue == reason })
    }

    /// Every text field under `view`.
    static func labels(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { child in [child as? NSTextField].compactMap { $0 } + labels(in: child) }
    }

    /// The height `label`'s whole text needs at its laid-out width.
    static func neededHeight(of label: NSTextField) -> CGFloat {
        let text = NSAttributedString(string: label.stringValue, attributes: [.font: label.font as Any])
        let bounds = text.boundingRect(
            with: NSSize(width: label.frame.width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return bounds.height.rounded(.up)
    }

    /// The 241-character reason is drawn whole: its label is as tall as all of its lines.
    @Test func aLongReasonIsShownWhole() throws {
        // Arrange
        let (window, found) = Self.card(reason: Self.reason)
        defer { window.close() }
        let label = try #require(found)

        // Act
        let needed = Self.neededHeight(of: label)
        let given = label.frame.height

        // Assert
        #expect(needed > 2 * (label.font?.pointSize ?? 0) * 1.5, "the reason should need more than two lines at 480 pt: \(needed)")
        #expect(given >= needed - 1, "the reason is cut: \(given) pt given, \(needed) pt needed")
    }

    /// A reason too long for the row's lines ends in an ellipsis and keeps the whole reason on hover.
    @Test func aReasonTooLongForTheRowEndsInAnEllipsisAndHovers() throws {
        // Arrange
        let reason = String(repeating: Self.reason + " ", count: 8)
        let (window, found) = Self.card(reason: reason)
        defer { window.close() }
        let label = try #require(found)

        // Act
        let ellipsis = label.cell?.truncatesLastVisibleLine == true || label.lineBreakMode == .byTruncatingTail
        let tip = label.toolTip

        // Assert
        #expect(ellipsis, "the last visible line of a cut reason has no ellipsis")
        #expect(tip == reason, "the whole reason is not offered on hover")
        #expect(label.frame.height < Self.neededHeight(of: label), "a reason this long should be cut, not grow the row without bound")
    }
}
