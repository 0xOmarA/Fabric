import AppKit
import FabricAPI
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestTime
import Testing

@testable import FabricUI

/// Browse Public Rooms' and the space browser's rows under the pointer (hover batch B23, DESIGN 3.16.1, 3.16.3, C33):
/// each page is laid out in a window of its own as the app opens it, and the pointer moves through it as AppKit tracks
/// it (`PointerPath`); the page's one tracker reads the same pointer when the list scrolls under it. What each row,
/// button and header draws is read from its layer after it drew; nothing reaches the screen or the real pointer.
@MainActor
struct DirectoryPointerTests {
    /// Only the row under the pointer fills `rowHover`, and only its Join turns green (with `onPrimary` text); the pointer
    /// on that Join keeps the row lit and darkens the green a step; moving to another row moves both; the list scrolled
    /// under a resting pointer lights the row then under it and no other; the pointer over the header, or over a view lying
    /// over the list, lights nothing. A move costs at most a few window hit tests and redraws only the rows that changed.
    /// Both orders of AppKit's exits and enters.
    @Test(arguments: PointerPath.Order.allCases)
    func onlyTheRowUnderThePointerLightsAndItsJoinTurnsGreen(order: PointerPath.Order) async throws {
        // Arrange
        let rooms = (0..<30).map { Self.room("room\($0)") }
        var script = ScriptedRoomGateways.Script()
        script.search = { _, _ in .page(DirectoryPage(rooms: rooms, nextBatch: nil)) }
        let model = DirectoryModel(directory: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let page = DirectoryPageController(model: model, server: "example.org", placement: .window(CGSize(width: 820, height: 640)))
        let window = Self.window(for: page)
        await model.settled()
        Self.apply(page, in: window)
        let pointer = PointerPath(window: window, order: order)
        page.hover.tracker.pointerSource = { pointer.location }
        let rows = Self.views(of: RoomRowView.self, in: page.view)
        let scroll = try #require(Self.views(of: NSScrollView.self, in: page.view).first)
        let joins = rows.map { $0.litWithRow.first }
        let bare = { (row: RoomRowView) in Self.point(in: row, x: 80) }

        // Act
        HoverWork.reset()
        pointer.move(to: bare(rows[2]))
        let overThird = Self.lit(rows)
        let thirdJoin = try #require(joins[2])
        let greenAtRest = (Self.look(of: thirdJoin), thirdJoin.contentTintColor)
        pointer.move(to: Self.middle(of: thirdJoin))
        let overJoin = (Self.lit(rows), Self.look(of: thirdJoin), thirdJoin.pointerHand.shape(at: Self.middle(of: thirdJoin)))
        pointer.move(to: bare(rows[3]))
        let overFourth = (Self.lit(rows), joins.map { $0.flatMap(Self.look) })
        let cost = (HoverWork.hitTests, HoverWork.lookChanges)
        let resting = bare(rows[3])
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 64 * 4))
        scroll.reflectScrolledClipView(scroll.contentView)
        Self.apply(page, in: window)
        let afterScroll = Self.lit(rows)
        let underPointer = rows.indices.filter { rows[$0].convert(rows[$0].bounds, to: nil).contains(resting) }
        pointer.move(to: CGPoint(x: 400, y: window.frame.height - 20))
        let overHeader = Self.lit(rows)
        let cover = NSView(frame: page.view.convert(rows[underPointer.first ?? 0].bounds, from: rows[underPointer.first ?? 0]))
        page.view.addSubview(cover, positioned: .above, relativeTo: nil)
        pointer.move(to: resting)
        let underCover = Self.lit(rows)
        window.close()

        // Assert
        #expect(rows.count == 30)
        #expect(overThird == [2], "\(overThird)")
        #expect(greenAtRest.0 == .green(.rest))
        #expect(greenAtRest.1 == FabricColor.resolved(.onPrimary, in: DesignAppearance(thirdJoin.effectiveAppearance)).color)
        #expect(overJoin.0 == [2] && overJoin.1 == .green(.hovered) && overJoin.2 == .pointingHand, "\(overJoin)")
        #expect(overFourth.0 == [3], "\(overFourth.0)")
        #expect(overFourth.1.enumerated().allSatisfy { $0.offset == 3 ? $0.element == .green(.rest) : $0.element == .outlined(.rest) }, "\(overFourth.1)")
        #expect(cost.0 <= 10, "\(cost.0) window hit tests for three moves")
        #expect(cost.1 == 3, "\(cost.1) rows redrawn: the third lit, the third dropped, the fourth lit")
        #expect(underPointer.count == 1 && underPointer != [3])
        #expect(afterScroll == underPointer, "\(afterScroll) lit after the scroll; \(underPointer) under the pointer")
        #expect(overHeader.isEmpty)
        #expect(underCover.isEmpty, "\(underCover)")
    }

    /// The space browser: the group header shows its pill and the hand while the pointer is on it, and drops the pill when
    /// the pointer moves to a row, which then lights with its Join green; leaving the list drops everything. A row's
    /// joined state offers no Join, so nothing turns green there.
    @Test func spaceBrowserHeaderAndRowsLightUnderThePointer() async throws {
        // Arrange
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child("alpha", joined: false), Self.child("beta", joined: true)], nextBatch: nil)) }
        let model = SpaceExplorerModel(space: try RoomId("!lobby:example.org"), browser: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil, placement: .window(CGSize(width: 820, height: 640)))
        let window = Self.window(for: page)
        model.load()
        await model.settled()
        Self.apply(page, in: window)
        let pointer = PointerPath(window: window)
        page.hover.tracker.pointerSource = { pointer.location }
        let header = try #require(Self.views(of: GroupHeaderView.self, in: page.view).first)
        let rows = Self.views(of: RoomRowView.self, in: page.view)
        let pill = { header.layer?.backgroundColor == FabricColor.resolved(.rowHover, in: DesignAppearance(header.effectiveAppearance)).color.cgColor }

        // Act
        let atRest = pill()
        pointer.move(to: Self.point(in: header, x: 40))
        let overHeader = (pill(), Self.lit(rows), header.pointerHand.shape(at: Self.point(in: header, x: 40)))
        pointer.move(to: Self.point(in: rows[0], x: 80))
        let overRow = (pill(), Self.lit(rows), rows[0].litWithRow.first.flatMap(Self.look), rows[1].litWithRow.isEmpty)
        pointer.move(to: Self.point(in: rows[1], x: 80))
        let overJoined = (Self.lit(rows), rows[0].litWithRow.first.flatMap(Self.look))
        pointer.move(to: CGPoint(x: 400, y: window.frame.height - 20))
        let away = (pill(), Self.lit(rows))
        window.close()

        // Assert
        #expect(!atRest)
        #expect(overHeader.0 && overHeader.1.isEmpty && overHeader.2 == .pointingHand, "\(overHeader)")
        #expect(!overRow.0 && overRow.1 == [0] && overRow.2 == .green(.rest) && overRow.3, "\(overRow)")
        #expect(overJoined.0 == [1] && overJoined.1 == .outlined(.rest), "\(overJoined)")
        #expect(!away.0 && away.1.isEmpty)
    }

    /// The server chip fills `rowHover` only while the pointer is over it where a click reaches it, with the hand while it
    /// has a menu to open; a view lying over it keeps it at rest with the arrow, and leaving puts it back.
    @Test func serverChipLightsWhereAClickReachesIt() throws {
        // Arrange
        let chip = FilterChip(title: "on example.org")
        chip.frame = CGRect(x: 40, y: 40, width: 140, height: 28)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView?.addSubview(chip)
        let pointer = PointerPath(window: window)
        let middle = Self.middle(of: chip)
        let filled = { (role: ColourRole) in
            chip.layer?.display()
            return chip.layer?.backgroundColor == FabricColor.resolved(role, in: DesignAppearance(chip.effectiveAppearance)).color.cgColor
        }

        // Act
        let handWithoutMenu = chip.pointerHand.shape(at: middle)
        chip.menu = NSMenu()
        pointer.move(to: middle)
        let over = (filled(.rowHover), chip.pointerHand.shape(at: middle))
        pointer.move(to: CGPoint(x: 300, y: 150))
        let left = filled(.cardBackground)
        window.contentView?.addSubview(NSView(frame: chip.frame), positioned: .above, relativeTo: nil)
        pointer.move(to: middle)
        let covered = (filled(.cardBackground), chip.pointerHand.shape(at: middle))
        window.close()

        // Assert
        #expect(handWithoutMenu == .arrow)
        #expect(over.0 && over.1 == .pointingHand)
        #expect(left)
        #expect(covered.0 && covered.1 == .arrow)
    }

    // MARK: - Helpers

    /// A public room of the scenarios.
    nonisolated static func room(_ name: String) -> PublicRoomSummary {
        PublicRoomSummary(id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, alias: nil, memberCount: 2, worldReadable: false, joinRule: .public)
    }

    /// A child of the space scenarios.
    nonisolated static func child(_ name: String, joined: Bool) -> SpaceChild {
        SpaceChild(id: try! RoomId("!\(name):example.org"), name: UserText(name), topic: nil, memberCount: 3, isSpace: false, joined: joined)
    }

    /// A window holding `page` as its content, never shown, in light mode and sRGB.
    static func window(for page: NSViewController) -> NSWindow {
        let window = NSWindow(contentViewController: page)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.appearance = NSAppearance(named: .aqua)
        return window
    }

    /// Applies the page's state and lays it out, as the window's next pass would.
    static func apply(_ page: NSViewController, in window: NSWindow) {
        page.view.needsUpdateConstraints = true
        page.view.layoutSubtreeIfNeeded()
        window.layoutIfNeeded()
    }

    /// Every view of `type` under `root`, in order.
    static func views<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var found: [T] = []
        func walk(_ view: NSView) {
            if let match = view as? T {
                found.append(match)
            }
            view.subviews.forEach(walk)
        }
        walk(root)
        return found
    }

    /// The indices of the rows that draw `rowHover`, read from each row's layer after it drew.
    static func lit(_ rows: [RoomRowView]) -> [Int] {
        rows.indices.filter { index in
            let row = rows[index]
            row.layer?.display()
            return row.layer?.backgroundColor == FabricColor.resolved(.rowHover, in: DesignAppearance(row.effectiveAppearance)).color.cgColor
        }
    }

    /// What a row button draws, read from its layer: the outlined or the green face in a state; nil for anything else.
    enum Look: Equatable {
        case outlined(ContentButtonState)
        case green(ContentButtonState)
    }

    /// The look `button`'s layer draws.
    static func look(of button: FormButton) -> Look? {
        let appearance = DesignAppearance(button.effectiveAppearance)
        let drawn = button.layer?.backgroundColor
        for state in ContentButtonState.allCases {
            if ContentButtonLook.fill(of: .outlined, in: state, appearance: appearance)?.cgColor == drawn {
                return .outlined(state)
            }
            if ContentButtonLook.fill(of: .green, in: state, appearance: appearance)?.cgColor == drawn {
                return .green(state)
            }
        }
        return nil
    }

    /// The middle of `view`, in its window's coordinates.
    static func middle(of view: NSView) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// A point `x` in from `view`'s leading edge, half way down, in its window's coordinates.
    static func point(in view: NSView, x: CGFloat) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.minX + x, y: frame.midY)
    }
}
