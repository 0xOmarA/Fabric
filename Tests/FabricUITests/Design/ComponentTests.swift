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

    /// The new-messages capsule holds its words and arrow inside the glass with the same padding on both sides, for one
    /// and for twelve messages and right to left: nothing reaches the rim.
    @Test func newMessagesCapsuleKeepsItsContentInsideEvenPadding() {
        // Arrange
        let capsules = [NewMessagesCapsule(count: 1), NewMessagesCapsule(count: 12), NewMessagesCapsule(count: 12)]
        capsules[2].contentView?.userInterfaceLayoutDirection = .rightToLeft

        // Act
        for capsule in capsules {
            capsule.layoutSubtreeIfNeeded()
        }

        // Assert
        for (index, capsule) in capsules.enumerated() {
            let ink = capsule.title.frame.insetBy(dx: TextFieldPadding.horizontal, dy: 0).union(capsule.arrow.frame)
            let leading = ink.minX - capsule.bounds.minX, trailing = capsule.bounds.maxX - ink.maxX
            #expect(capsule.title.frame.width >= capsule.title.fittingSize.width, "\(index)")
            #expect(abs(leading - trailing) <= 1 && min(leading, trailing) >= NewMessagesCapsule.padding - 0.5, "\(index): \(leading) \(trailing)")
            #expect(capsule.title.frame.intersection(capsule.arrow.frame).isEmpty, "\(index)")
            #expect(capsule.button.frame == capsule.bounds, "\(index)")
        }
        #expect(capsules[1].arrow.frame.minX > capsules[1].title.frame.maxX)
        #expect(capsules[2].arrow.frame.maxX < capsules[2].title.frame.minX)
    }

    /// A bubble whose text wraps is as wide as its widest laid-out line plus the two insets, not as wide as the wrap
    /// limit, so its trailing padding equals its leading one (C5 Size, M26); its words start at the inset, and the label
    /// draws them in as many lines as were measured, so a one-line bubble's words stay on one line; a photo bubble holds no
    /// text view. The sample's long last word cannot join the first line, which therefore ends well short of the wrap
    /// limit at both scales.
    @Test func wrappedBubbleIsAsWideAsItsWidestLine() throws {
        // Arrange
        let scales: [TranscriptScale] = [.standard, .size26]
        let text = "Bring the extra rope and cams: Llanfairpwllgwyngyll"

        // Act
        let views = scales.map { scale in
            GalleryBubbleView(
                bubble: GalleryBubble.received.style(side: .received, position: .single, scale: scale, appearance: .dark), text: text, options: .standard)
        }
        let oneLiners = scales.map { scale in
            GalleryBubbleView(
                bubble: GalleryBubble.sent.style(side: .sent, position: .single, scale: scale, appearance: .dark), text: GalleryBubble.sent.text,
                options: .standard)
        }
        let photo = GalleryBubbleView(
            bubble: GalleryBubble.media.style(side: .sent, position: .single, scale: .standard, appearance: .dark), text: "", options: .standard)
        for view in views + oneLiners {
            view.layoutSubtreeIfNeeded()
        }

        // Assert
        for (scale, view) in zip(scales, views) {
            let font = FabricFont.font(.bubbleBody, scale: scale)
            let limit = BubbleGeometry.textWidthLimit(transcriptWidth: GalleryBubbleView.transcriptWidth * scale.factor, scale: scale)
            let lines = GalleryBubbleView.measure(text, font: font, limit: limit)
            let oneLine = GalleryBubbleView.measure(text, font: font, limit: .greatestFiniteMagnitude)
            let inset = FabricMetric[.bubbleInsetH, scale: scale]
            #expect(lines.height > oneLine.height && lines.width < limit - 1, "\(scale): the sample must wrap")
            let firstLine = GalleryBubbleView.measure("Bring the extra rope and cams:", font: font, limit: .greatestFiniteMagnitude)
            #expect(lines.width == firstLine.width, "\(scale): the widest line is \(lines.width) pt with the space it wraps at")
            #expect(view.bodySize.width == lines.width + 2 * inset, "\(scale): \(view.bodySize.width) vs \(lines.width)")
            let label = try #require(view.label)
            let padding = TextFieldPadding.horizontal
            #expect(label.frame.width == lines.width + 2 * padding && label.frame.minX + padding - view.bodyFrame.minX == inset, "\(scale)")
            let cell = try #require(label.cell)
            let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            #expect(needed <= label.frame.height + 0.5, "\(scale): the text needs \(needed) pt, the label has \(label.frame.height)")
        }
        for (scale, view) in zip(scales, oneLiners) {
            let label = try #require(view.label)
            let cell = try #require(label.cell)
            let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            let line = GalleryBubbleView.measure(GalleryBubble.sent.text, font: FabricFont.font(.bubbleBody, scale: scale), limit: .greatestFiniteMagnitude)
            #expect(needed <= line.height + 0.5 && label.frame.height == line.height, "\(scale): one line needs \(needed) pt")
        }
        #expect(photo.label == nil && photo.subviews.isEmpty)
    }

    /// Every gallery bubble with text, on each side and at both gallery scales, gives its label room for the lines it
    /// was measured in (the field's own padding included), so no word moves to a line the body has no room for: an
    /// emoji-only message keeps both emoji, a one-line bubble its whole sentence.
    @Test func everyGalleryBubbleKeepsItsTextOnItsMeasuredLines() throws {
        // Arrange
        let scales: [TranscriptScale] = [.standard, .size26]

        // Act
        let views = scales.flatMap { scale in
            GalleryBubble.allCases.flatMap { bubble in
                bubble.sides.map { side in
                    GalleryBubbleView(
                        bubble: bubble.style(side: side, position: .single, scale: scale, appearance: .dark), text: bubble.text, options: .standard)
                }
            }
        }
        for view in views {
            view.layoutSubtreeIfNeeded()
        }

        // Assert
        let labelled = views.filter { $0.label != nil }
        #expect(labelled.count == 2 * 7)
        for view in labelled {
            let label = try #require(view.label)
            let cell = try #require(label.cell)
            let needed = cell.cellSize(forBounds: CGRect(x: 0, y: 0, width: label.frame.width, height: 10_000)).height
            #expect(needed <= label.frame.height + 0.5, "\(view.style.variant) \(view.style.side) \(view.style.scale): needs \(needed), has \(label.frame.height)")
        }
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
