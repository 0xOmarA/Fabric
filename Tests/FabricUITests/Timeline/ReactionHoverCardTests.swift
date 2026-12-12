import AppKit
import FabricComponents
import FabricCore
import FabricRichText
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// Slack's hover on reactions (owner report R5 of 2026-11-17; DESIGN.md C49, `message-actions/062`, `066`, `010`): the
/// pointer resting on a reaction pill lights the pill (Slack's hover edge) and, after the tooltip delay, shows Slack's
/// dark card with the emoji on a white tile and who reacted, the names set apart, "You" for the account; on the Add
/// Reaction pill it darkens the pill and shows the tip "Add reaction…". The card goes when the pointer leaves, another
/// part lights, the pill goes away or is clicked. A hover never acts: nothing is sent, toggled or opened.
///
/// Each test is a real row in a window that is never ordered in (no window or panel reaches the screen), driven as the
/// pointer drives it: `pointerIsAt` with the window point at the middle of a pill, which the window's own hit test must
/// reach. The delay's end is `HoverCard.showPending()`, as no test waits on a clock.
///
/// Breakage (develop 335752b4db, before the fix): hovering a pill changed nothing and no card existed; the pill's words
/// were only an AppKit tooltip, which the owner never saw in the real window.
@MainActor
@Suite(.serialized)
struct ReactionHoverCardTests {
    /// Two others reacted with 🎉; the account and two others with 🔥.
    static func reactions() throws -> [ReactionItem] {
        [
            ReactionItem(key: "🎉", count: 2, own: .none, reactors: .named([WhoReactedTests.named("Ava Chen"), WhoReactedTests.named("Ben Ortiz")])),
            ReactionItem(key: "🔥", count: 3, own: try WhoReactedTests.own(), reactors: .named([WhoReactedTests.named("Ava Chen"), WhoReactedTests.named("Ben Ortiz")])),
        ]
    }

    /// Resting on others' pill lights it and, once the delay has passed, shows the card: the emoji, the sentence with the
    /// names set apart, no note; centred above the pill.
    @Test func restingOnAPillShowsWhoReactedOnTheCard() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }

        // Act
        scene.rest(onPill: 0)
        let beforeDelay = HoverCard.shared.isShown
        HoverCard.shared.showPending()
        let content = HoverCard.shared.content.map(Self.withoutIsolates)
        let frame = HoverCard.shared.frame
        let anchor = scene.screenFrame(ofPill: 0)

        // Assert
        #expect(scene.pills[0].isHovered)
        #expect(!beforeDelay, "the card showed before the delay")
        #expect(content == .reaction(emoji: "🎉", sentence: "Ava Chen and Ben Ortiz reacted with :tada:", names: "Ava Chen and Ben Ortiz", note: nil))
        #expect(frame.map { abs($0.midX - anchor.midX) < 1 } == true, "\(String(describing: frame)) over \(anchor)")
    }

    /// The account's pill says "You" first, set apart with the others, with how to take it back right after it.
    @Test func theOwnPillsCardSaysYouAndHowToTakeItBack() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }

        // Act
        scene.rest(onPill: 1)
        HoverCard.shared.showPending()
        let content = HoverCard.shared.content.map(Self.withoutIsolates)

        // Assert
        #expect(
            content
                == .reaction(
                    emoji: "🔥", sentence: "You (click to remove), Ava Chen, and Ben Ortiz reacted with :fire:",
                    names: "You (click to remove), Ava Chen, and Ben Ortiz", note: nil))
    }

    /// The pointer leaving the pill dims it and takes the card away; leaving before the delay ends means the card never
    /// shows.
    @Test func leavingThePillTakesTheCardAway() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }
        scene.rest(onPill: 0)
        HoverCard.shared.showPending()

        // Act
        scene.pills[0].pointerIsAt(nil)
        let afterLeaving = (HoverCard.shared.isShown, HoverCard.shared.content)
        scene.rest(onPill: 0)
        scene.pills[0].pointerIsAt(nil)
        HoverCard.shared.showPending()
        let afterEarlyLeave = HoverCard.shared.isShown

        // Assert
        #expect(!scene.pills[0].isHovered)
        #expect(afterLeaving.0 == false && afterLeaving.1 == nil)
        #expect(!afterEarlyLeave, "a card showed after the pointer left before the delay ended")
    }

    /// Moving from one pill to the next lights only the second, and the card is the second's.
    @Test func theCardFollowsThePillUnderThePointer() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }
        scene.rest(onPill: 0)
        HoverCard.shared.showPending()

        // Act
        scene.pills[0].pointerIsAt(scene.middle(ofPill: 1))
        scene.rest(onPill: 1)
        HoverCard.shared.showPending()

        // Assert
        #expect(scene.pills.map(\.isHovered) == [false, true])
        #expect(HoverCard.shared.owner === scene.pills[1])
        #expect(HoverCard.shared.content.map(Self.withoutIsolates).map { if case .reaction(let emoji, _, _, _) = $0 { emoji } else { "" } } == "🔥")
    }

    /// A live update should not blink the tooltip or restart the hover delay under a stationary pointer.
    @Test(arguments: [true, false])
    func freshNamesReplaceTheCardInPlace(visible: Bool) throws {
        var reactions = try Self.reactions()
        let scene = try Scene(reactions)
        defer { scene.close() }
        scene.rest(onPill: 0)
        if visible { HoverCard.shared.showPending() }
        let waiting = HoverCard.shared.waiting
        let first = scene.pills[0]
        reactions[0] = ReactionItem(
            key: "🎉", count: 3, own: .none,
            reactors: .named(["Ava Chen", "Ben Ortiz", "Jules Park"].map(WhoReactedTests.named)))
        scene.show(reactions)
        #expect(first === scene.pills[0] && first.isHovered)
        #expect(HoverCard.shared.owner === first)
        #expect(HoverCard.shared.waiting == waiting)
        #expect(HoverCard.shared.isShown == visible)
        #expect(HoverCard.shared.content?.words.contains("Jules Park") == true)
        scene.show([reactions[1]])
        #expect(HoverCard.shared.owner == nil)
    }

    /// Pressing a pill dismisses its card, even if the pointer stays while the server confirms the toggle.
    @Test func clickingKeepsTheCardClosedUntilTheNextVisit() throws {
        var reactions = try Self.reactions()
        let scene = try Scene(reactions)
        defer { scene.close() }
        scene.rest(onPill: 0)
        HoverCard.shared.showPending()
        let pressed = scene.pills[0].accessibilityPerformPress()
        #expect(pressed && HoverCard.shared.owner == nil)
        reactions[0] = ReactionItem(key: "🎉", count: 3, own: try WhoReactedTests.own(), reactors: reactions[0].reactors)
        scene.show(reactions)
        scene.rest(onPill: 0)
        HoverCard.shared.showPending()
        #expect(!HoverCard.shared.isShown)
        scene.pills[0].pointerIsAt(nil)
        scene.rest(onPill: 0)
        HoverCard.shared.showPending()
        #expect(HoverCard.shared.content?.words.contains("You") == true)
    }

    /// A local selection keeps the same native control and follows the injected motion setting after placement.
    @Test func aNewLocalReactionPreservesBothCapsuleIdentities() throws {
        // Arrange
        let reactions = try Self.reactions()
        let scene = try Scene(reactions)
        defer { scene.close() }
        let first = try #require(scene.pills.first)
        let last = try #require(scene.pills.last)
        let initialKeys = first.animationKeys
        let updated = ReactionItem(
            key: first.reaction.key, count: first.reaction.count + 1, own: .reacted(try EventId("$reaction:example.org")),
            reactors: first.reaction.reactors)
        let changed = [updated] + reactions.dropFirst()

        // Act
        scene.show(changed, motion: .reduced)

        // Assert
        #expect(initialKeys.isEmpty)
        #expect(scene.pills.first === first)
        #expect(scene.pills.last === last)
        #expect(first.frame.height == 24)
        #expect(first.animationKeys == ["opacity"])
        #expect(last.animationKeys.isEmpty)
    }

    /// The pill's hover look: others' pill gains Slack's grey edge, drawn where the pill had none.
    @Test func aHoveredPillShowsSlacksEdge() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }
        let pill = scene.pills[0]
        let before = try Self.edgePixel(of: pill)

        // Act
        scene.rest(onPill: 0)
        let hovered = try Self.edgePixel(of: pill)
        pill.pointerIsAt(nil)
        let after = try Self.edgePixel(of: pill)

        // Assert
        #expect(before != hovered, "the hovered pill's edge looks as at rest")
        #expect(after == before)
    }

    /// The Add Reaction pill darkens and shows the tip "Add reaction…"; while adding is not decided it is disabled and
    /// shows neither.
    @Test func theAddReactionPillShowsSlacksTip() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }
        let add = try #require(scene.row.pills.addReactionPill as? AddReactionPill)
        let before = try Self.centrePixel(of: add)

        // Act
        add.pointerIsAt(scene.middle(of: add))
        HoverCard.shared.showPending()
        let tip = HoverCard.shared.content
        let hovered = try Self.centrePixel(of: add)

        // Assert
        #expect(add.isHovered)
        #expect(tip == .tip("Add reaction…"))
        #expect(before != hovered, "the hovered Add Reaction pill looks as at rest")
        #expect(add.toolTip == "Add Reaction", "the audit's tooltip, which starts with the label")
    }

    /// The Add Reaction pill looks the same while the room's rules are not read as once they allow adding; it only takes
    /// no press until then. Drawn dimmed meanwhile, it brightened a few frames after a conversation's rows showed (a
    /// search result's conversation, 2026-12-05).
    @Test func theAddReactionPillKeepsItsLookWhileTheRoomsRulesAreRead() throws {
        // Arrange
        let allowed = try Scene(Self.reactions())
        defer { allowed.close() }
        let reading = try Scene(Self.reactions(), room: .notRead)
        defer { reading.close() }
        let offered = try #require(allowed.row.pills.addReactionPill as? AddReactionPill)
        let waiting = try #require(reading.row.pills.addReactionPill as? AddReactionPill)

        // Act
        let offeredLook = try Self.picture(of: offered)
        let waitingLook = try Self.picture(of: waiting)

        // Assert
        #expect(offered.isEnabled)
        #expect(!waiting.isEnabled && !waiting.isHidden)
        #expect(waitingLook == offeredLook, "the pill waiting for the room's rules draws dimmed")
    }

    /// A hover never acts: resting on every pill and the Add Reaction pill, and leaving, sends no toggle and opens no
    /// picker.
    @Test func aHoverNeverActs() throws {
        // Arrange
        let scene = try Scene(Self.reactions())
        defer { scene.close() }
        let add = try #require(scene.row.pills.addReactionPill as? AddReactionPill)

        // Act
        for index in scene.pills.indices {
            scene.rest(onPill: index)
            HoverCard.shared.showPending()
        }
        add.pointerIsAt(scene.middle(of: add))
        HoverCard.shared.showPending()
        add.pointerIsAt(nil)

        // Assert
        #expect(scene.handler.performed.isEmpty, "\(scene.handler.performed)")
    }

    /// The card's placement: above the pill, centred; under it when the screen has no room above; kept inside the screen.
    @Test func theCardStaysOnTheScreen() {
        // Arrange
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 200, height: 120)

        // Act
        let above = HoverCard.frame(of: size, over: CGRect(x: 400, y: 300, width: 40, height: 24), within: screen)
        let under = HoverCard.frame(of: size, over: CGRect(x: 400, y: 760, width: 40, height: 24), within: screen)
        let edge = HoverCard.frame(of: size, over: CGRect(x: 2, y: 300, width: 40, height: 24), within: screen)

        // Assert
        #expect(above == CGRect(x: 320, y: 324 + HoverCard.gap, width: 200, height: 120))
        #expect(under == CGRect(x: 320, y: 640 - HoverCard.gap, width: 200, height: 120))
        #expect(edge.minX == 0)
    }

    /// `content` without the bidirectional isolates the localised sentence wraps names and the reaction in.
    static func withoutIsolates(_ content: HoverCardContent) -> HoverCardContent {
        switch content {
        case .reaction(let emoji, let sentence, let names, let note):
            .reaction(
                emoji: emoji, sentence: WhoReactedTests.withoutIsolates(sentence), names: names.map(WhoReactedTests.withoutIsolates),
                note: note.map(WhoReactedTests.withoutIsolates))
        case .tip, .control: content
        }
    }

    /// The colour of `view`'s pixel at its leading edge's middle, half a point in, rendered on its own.
    static func edgePixel(of view: NSView) throws -> String {
        try pixel(of: view, at: CGPoint(x: 0.5, y: view.bounds.midY))
    }

    /// The colour of `view`'s pixel at its middle's leading quarter, beside the symbol.
    static func centrePixel(of view: NSView) throws -> String {
        try pixel(of: view, at: CGPoint(x: 4, y: view.bounds.midY))
    }

    /// `view` rendered on its own, as a PNG.
    static func picture(of view: NSView) throws -> Data {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    /// The colour of `view`'s pixel at `point`, rendered on its own.
    static func pixel(of view: NSView, at point: CGPoint) throws -> String {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let colour = try #require(rep.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)))
        return "\(colour.redComponent) \(colour.greenComponent) \(colour.blueComponent) \(colour.alphaComponent)"
    }

    /// A row of Alice's message with `reactions` in a window that is never ordered in.
    @MainActor
    final class Scene {
        let window: NSWindow
        let row: TimelineRowView
        /// The window's room before the row.
        static let leadingRoom: CGFloat = 200
        fileprivate let handler = HoverRecordingRowHandler()
        let context: TimelineRowContext

        init(_ reactions: [ReactionItem], room: RowRoomCapabilities? = nil) throws {
            context = try WhoReactedTests.context(room: room)
            let item = WhoReactedTests.item(reactions)
            let width = WhoReactedTests.width
            let textWidth = TimelineRowMetrics.textWidth(inTableOf: width)
            let height = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: textWidth)
            // Room on the leading side, so the card is judged centred and not kept inside the window's edge.
            let margin = Self.leadingRoom
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: width + margin, height: height + 100), styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            // Away from the screen's corner, as a conversation is, so the card is judged centred and not pushed inside
            // the screen's edge.
            window.setFrameOrigin(NSPoint(x: 400, y: 300))
            let content = HoverFlippedContent(frame: NSRect(x: 0, y: 0, width: width + margin, height: height + 100))
            window.contentView = content
            row = TimelineRowView(frame: NSRect(x: margin, y: 0, width: width, height: height))
            content.addSubview(row)
            show(reactions)
        }

        /// Shows Alice's message with `reactions` in the same row.
        func show(_ reactions: [ReactionItem], motion: MotionSetting = .standard) {
            row.configure(TimelineRowConfiguration(
                item: WhoReactedTests.item(reactions), prepared: nil, textHeight: 0, image: nil, context: context, handler: handler,
                motion: motion))
            row.layoutSubtreeIfNeeded()
        }

        /// The pills shown, in order.
        var pills: [ReactionPill] {
            row.pills.pills.sorted { $0.frame.minX < $1.frame.minX }
        }

        /// The middle of `view` in window coordinates, where the window's own hit test must reach it.
        func middle(of view: NSView) -> CGPoint {
            let frame = view.convert(view.bounds, to: nil)
            let middle = CGPoint(x: frame.midX, y: frame.midY)
            if case .view(let hit) = window.contentView?.windowHit(at: middle) {
                #expect(hit.isDescendant(of: view), "the pointer reaches \(type(of: hit)) over \(type(of: view))")
            } else {
                Issue.record("the window hits nothing over \(type(of: view))")
            }
            return middle
        }

        /// The middle of the `index`th pill in window coordinates.
        func middle(ofPill index: Int) -> CGPoint {
            middle(of: pills[index])
        }

        /// The `index`th pill's frame on screen.
        func screenFrame(ofPill index: Int) -> CGRect {
            window.convertToScreen(pills[index].convert(pills[index].bounds, to: nil))
        }

        /// The pointer rests on the `index`th pill.
        func rest(onPill index: Int) {
            pills[index].pointerIsAt(middle(ofPill: index))
        }

        func close() {
            HoverCard.shared.withdrawAll()
            window.close()
        }
    }
}

/// A row handler that records every action the row performs.
@MainActor
fileprivate final class HoverRecordingRowHandler: TimelineRowHandling {
    /// The actions performed, in order.
    private(set) var performed: [String] = []

    /// Records `action`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        performed.append("\(action)")
    }

    /// Records the target opened.
    func open(_ target: RegionTarget) {
        performed.append("open \(target)")
    }

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// A content view drawn from the top, as the main window's `FieldView` is.
private final class HoverFlippedContent: NSView {
    override var isFlipped: Bool {
        true
    }
}
