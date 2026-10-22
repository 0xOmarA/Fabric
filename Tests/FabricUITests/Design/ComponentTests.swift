import AppKit
import FabricUI
import Foundation
import Testing

/// The glass controls, content card and empty states of DESIGN.md C15, C20 and C21, and the display options the
/// production drawing reads.
@MainActor
@Suite
struct ComponentTests {
    /// Glass circles take the four sizes as circles (corner radius half the size) holding a borderless button that
    /// carries its label and tooltip and takes keyboard focus (it does not refuse first responder); the floating buttons read "Go Up" and "Jump to
    /// Mention"; the capsule reads "1 New Message" and "12 New Messages" and widens with its words.
    @Test func glassControlsCarryTheirSizesLabelsAndKeyboardReach() {
        // Arrange
        let circles = GlassCircleSize.allCases.map { GlassCircleButton(size: $0, symbol: .add, label: "Add") }
        let goUp = GlassCircleButton(size: .size32, symbol: .goUp, label: FloatingJump.goUp.label)

        // Act
        let capsule = NewMessagesCapsule(count: 1)
        let oneLabel = capsule.button.accessibilityLabel()
        let oneWidth = capsule.frame.width
        capsule.update(count: 12)

        // Assert
        #expect(circles.map(\.cornerRadius) == [9, 12, 15, 16])
        #expect(circles.map(\.frame.width) == [18, 24, 30, 32])
        #expect(circles.allSatisfy { !$0.button.isBordered && $0.contentView === $0.button && !$0.button.refusesFirstResponder })
        #expect(goUp.button.accessibilityLabel() == "Go Up" && goUp.button.toolTip == "Go Up")
        #expect(FloatingJump.mention.label == "Jump to Mention")
        #expect(oneLabel == "1 New Message")
        #expect(capsule.button.accessibilityLabel() == "12 New Messages")
        #expect(capsule.frame.width > oneWidth)
        #expect(capsule.cornerRadius == NewMessagesCapsule.height / 2)
    }

    /// A content card is at most 520 pt wide, its trailing button is the primary one (Return) and a destructive button
    /// says so; pressing a button runs its action; the card is never glass; an empty state shows at most two small
    /// buttons; skeletons wait 150 ms before they appear.
    @Test func cardsAndEmptyStatesFollowTheirLimits() {
        // Arrange
        var pressed: [String] = []
        let content = ContentCardContent(symbol: .warning, title: "Title", body: "Body", buttons: [
            CardButton(title: "Remove", role: .destructive) { pressed.append("remove") }, CardButton(title: "Try Again", role: .primary) { pressed.append("retry") },
        ])
        let card = ContentCardView(content: content, options: .standard)
        let buttons = (0..<3).map { CardButton(title: "B\($0)", role: .secondary) {} }

        // Act
        let size = card.fittingSize(forWidth: 900)
        card.buttonViews[1].performClick(nil)
        let empty = TextOnlyEmptyStateView(title: "No Conversation Selected", body: nil, buttons: buttons)

        // Assert
        #expect(size.width == 520)
        #expect(card.buttonViews[1].keyEquivalent == "\r")
        #expect(card.buttonViews[0].hasDestructiveAction)
        #expect(pressed == ["retry"])
        #expect(card.subviews.allSatisfy { !($0 is NSGlassEffectView) })
        #expect(empty.buttonViews.count == 2)
        #expect(empty.buttonViews.allSatisfy { $0.controlSize == .small })
        #expect(SkeletonView.delay == .milliseconds(150))
    }

    /// The process's shared source is the system source over `NSWorkspace.shared`: it reads the Mac's settings and
    /// refuses injected values, which only a fixed source takes.
    @Test func sharedDisplayOptionsFollowTheSystem() {
        // Arrange
        let shared = DisplayOptionsSource.shared

        // Act
        let reading = shared.options
        shared.set(DisplayOptions(transparency: .reduced, contrast: .increased, motion: .reduced, differentiation: .withoutColour))

        // Assert
        #expect(reading == DisplayOptions.reading(NSWorkspace.shared))
        #expect(shared.options == reading)
    }
}
