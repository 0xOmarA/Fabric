import AppKit
import FabricPresentation
import FabricStrings
import Testing

@testable import FabricUI

/// The results card's header and the card beside it react to the pointer as Slack's controls do (hover audit, batch B16):
/// the unchosen scope chip lights `rowHover` only while the pointer is over it where a click would reach it, so never
/// under something lying over it (the suggestions panel over the chips in a narrow window), and drops it as the pointer
/// leaves; the chips, the tabs and the close circle show the pointing hand; the tabs and the close circle act on the
/// first click into an inactive window and the chips do not; the close circle is DESIGN.md 2.9.2's system glass circle.
/// Hover changes nothing VoiceOver reads.
///
/// The header sits in a window whose content is the main window's flipped `FieldView`, and the pointer walks it as AppKit
/// tracks it (`PointerPath`); each chip's look is read off its layer, where its layout puts the fill.
@MainActor
@Suite(.serialized)
struct SearchHeaderHoverTests {
    /// A window whose content is the main window's field, holding the results header with the scope chips "Everywhere"
    /// (chosen) and "In #social".
    @MainActor
    final class Scene {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let field = FieldView(state: FieldState(options: .shared), frame: CGRect(x: 0, y: 0, width: 600, height: 300))
        let header = SearchResultsHeaderView()

        init() {
            window.isReleasedWhenClosed = false
            window.contentView = field
            header.frame = CGRect(x: 20, y: 20, width: 532, height: SearchResultsViewController.headerHeight)
            field.addSubview(header)
            header.showScope(conversation: SearchScopeName(name: "social", glyph: .number), scoped: false)
            window.layoutIfNeeded()
            header.layoutSubtreeIfNeeded()
        }

        /// The chips.
        var chips: [SearchScopeChip] {
            header.scope.chips
        }

        /// The middle of `view`, in window coordinates.
        func middle(of view: NSView) -> CGPoint {
            let frame = view.convert(view.bounds, to: nil)
            return CGPoint(x: frame.midX, y: frame.midY)
        }

        /// A point of the window outside the header.
        var outside: CGPoint {
            CGPoint(x: 590, y: 10)
        }

        /// Each chip's fill as its layer holds it after its layout: `rowHover`, `filterChipChosen`, `cardBackground` or
        /// another colour.
        func fills() -> [String] {
            let appearance = DesignAppearance(header.effectiveAppearance)
            return chips.map { chip in
                chip.layoutSubtreeIfNeeded()
                let fill = chip.layer?.backgroundColor?.components
                for (name, role) in [("rowHover", ColourRole.rowHover), ("chosen", .filterChipChosen), ("card", .cardBackground)]
                where FabricColor.resolved(role, in: appearance).color.cgColor.components == fill {
                    return name
                }
                return "other"
            }
        }
    }

    /// The pointer over the unchosen chip lights it and only it; over the chosen chip nothing changes its fill; leaving
    /// takes the light away. Run with the exit and enter events in both orders.
    @Test(arguments: PointerPath.Order.allCases)
    func unchosenChipLightsOnlyUnderThePointer(order: PointerPath.Order) {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window, order: order)

        // Act
        var seen: [[String]] = []
        for point in [scene.outside, scene.middle(of: scene.chips[1]), scene.middle(of: scene.chips[0]), scene.middle(of: scene.chips[1]), scene.outside] {
            pointer.move(to: point)
            seen.append(scene.fills())
        }
        scene.window.close()

        // Assert
        #expect(
            seen == [["chosen", "card"], ["chosen", "rowHover"], ["chosen", "card"], ["chosen", "rowHover"], ["chosen", "card"]],
            "\(order): \(seen)")
    }

    /// With a view lying over the unchosen chip and taking its clicks (as the suggestions panel does in a narrow window),
    /// the pointer there lights nothing; once it goes, the pointer's next move lights the chip.
    @Test func chipDoesNotLightUnderAViewLyingOverIt() {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window)
        let cover = NSView(frame: scene.chips[1].convert(scene.chips[1].bounds, to: scene.field).insetBy(dx: -4, dy: -4))
        scene.field.addSubview(cover)
        let point = scene.middle(of: scene.chips[1])

        // Act
        pointer.move(to: scene.outside)
        pointer.move(to: point)
        let covered = scene.fills()
        let coveredShape = scene.chips[1].pointerHand.shape(at: point)
        cover.removeFromSuperview()
        pointer.settle()
        let uncovered = scene.fills()
        let uncoveredShape = scene.chips[1].pointerHand.shape(at: point)
        scene.window.close()

        // Assert
        #expect(covered == ["chosen", "card"], "\(covered)")
        #expect(coveredShape == .arrow)
        #expect(uncovered == ["chosen", "rowHover"], "\(uncovered)")
        #expect(uncoveredShape == .pointingHand)
    }

    /// Moving the pointer costs one hit test per tracking event and changes a look only when the answer changes: across
    /// the unchosen chip and out, two look changes (in, out), each one layout of that chip, whatever the number of moves
    /// over it.
    @Test func pointerMovesCostOneLookChangePerEnterAndLeave() {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window)
        let chip = scene.chips[1].convert(scene.chips[1].bounds, to: nil)
        let across = stride(from: chip.minX + 2, to: chip.maxX - 2, by: 4).map { CGPoint(x: $0, y: chip.midY) }
        pointer.move(to: scene.outside)
        scene.header.layoutSubtreeIfNeeded()
        HoverWork.reset()

        // Act
        pointer.move(through: across)
        pointer.move(to: scene.outside)
        let counts = (looks: HoverWork.lookChanges, hits: HoverWork.hitTests)
        scene.window.close()

        // Assert
        #expect(across.count >= 10)
        #expect(counts.looks == 2, "\(counts)")
        // One hit test for the enter and one per move; the exit needs none.
        #expect(counts.hits == across.count + 1, "\(counts)")
    }

    /// The chips, the tabs and the close circle show the pointing hand where a click reaches them; the tabs and the close
    /// circle take the first click into an inactive window (the lead's list of 2026-11-13). AppKit's buttons take it by
    /// default, so the chips do too; they are not on the list, and which controls refuse it is batch B24's.
    @Test func headerControlsShowTheHandAndTheTabsAndCloseTakeTheFirstClick() {
        // Arrange
        let scene = Scene()
        let close = SearchBesideCloseView()
        close.frame = CGRect(x: 560, y: 20, width: SearchBesideCloseView.side, height: SearchBesideCloseView.side)
        scene.field.addSubview(close)
        scene.window.layoutIfNeeded()
        let tabs = scene.header.tabs.compactMap { $0 as? KeyStopButton }

        // Act
        let chipShapes = scene.chips.map { $0.pointerHand.shape(at: scene.middle(of: $0)) }
        let tabShapes = tabs.map { $0.pointerHand.shape(at: scene.middle(of: $0)) }
        let closeShape = close.button.pointerHand.shape(at: scene.middle(of: close.button))
        let down = { (view: NSView) in
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: scene.middle(of: view), modifierFlags: [], timestamp: 0, windowNumber: scene.window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        let firstClicks = (tabs: scene.header.tabs.map { $0.acceptsFirstMouse(for: down($0)) }, close: close.button.acceptsFirstMouse(for: down(close.button)))
        scene.window.close()

        // Assert
        #expect(tabs.count == SearchTab.allCases.count)
        #expect(chipShapes == [.pointingHand, .pointingHand])
        #expect(tabShapes == Array(repeating: .pointingHand, count: SearchTab.allCases.count))
        #expect(closeShape == .pointingHand)
        #expect(firstClicks.tabs == Array(repeating: true, count: SearchTab.allCases.count))
        #expect(firstClicks.close)
    }

    /// The close circle is the system glass circle DESIGN.md 2.9.2 names, with no glass view of Fabric's own behind it,
    /// named "Close Conversation" for VoiceOver and its tooltip, and a click on it closes the card.
    @Test func closeCircleIsTheSystemGlassButtonAndCloses() {
        // Arrange
        let close = SearchBesideCloseView()
        var closed = 0
        close.onClose = { closed += 1 }

        // Act
        close.button.performClick(nil)

        // Assert
        #expect(close.button.bezelStyle == .glass)
        #expect(close.button.borderShape == .circle)
        #expect(close.button.controlSize == .large)
        #expect(!Self.descendants(of: close).contains { $0 is NSGlassEffectView })
        #expect(close.button.accessibilityLabel() == L10n.searchCloseConversation())
        #expect(close.button.cell?.accessibilityRole() == .button)
        #expect(close.button.toolTip == L10n.searchCloseConversation())
        #expect(closed == 1)
    }

    /// Hovering the chips and the tabs changes nothing VoiceOver reads: each keeps its name, role, value and enabled
    /// state.
    @Test func hoverLeavesWhatVoiceOverReads() {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window)
        let controls: [NSControl] = scene.chips + scene.header.tabs
        func read() -> [String] {
            controls.map { "\($0.accessibilityLabel() ?? "-")|\($0.accessibilityRole()?.rawValue ?? "-")|\(String(describing: $0.accessibilityValue()))|\($0.isEnabled)" }
        }
        let before = read()

        // Act
        var during: [[String]] = []
        for control in controls {
            pointer.move(to: scene.middle(of: control))
            during.append(read())
        }
        scene.window.close()

        // Assert
        #expect(during.allSatisfy { $0 == before }, "\(before) \(during)")
    }

    /// Every view under `view`, depth first.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
