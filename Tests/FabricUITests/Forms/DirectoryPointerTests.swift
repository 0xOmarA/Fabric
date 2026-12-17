import AppKit
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestTime
import FabricTestViews
import Testing

@testable import FabricUI

@MainActor
struct DirectoryPointerTests {
    /// The space browser: the group header shows its pill and the hand while the pointer is on it, and drops the pill when
    /// the pointer moves to a row, which then lights with its Join green; leaving the list drops everything. A row's
    /// joined state offers no Join, so nothing turns green there.
    @Test func spaceBrowserHeaderAndRowsLightUnderThePointer() async throws {
        var script = ScriptedRoomGateways.Script()
        script.children = { _ in .page(SpaceChildrenPage(children: [Self.child("alpha", joined: false), Self.child("beta", joined: true)], nextBatch: nil)) }
        let model = SpaceExplorerModel(space: try RoomId("!lobby:example.org"), browser: ScriptedRoomGateways(script), time: ManualTimeSource().timeSource)
        let page = SpaceBrowserPageController(model: model, spaceName: "Fabric", topic: nil)
        page.view.frame.size = CGSize(width: 820, height: 640)
        let window = Self.window(for: page)
        await model.settled()
        Self.apply(page, in: window)
        let pointer = PointerPath(window: window)
        page.hover.tracker.pointerSource = { pointer.location }
        let header = try #require(TestViews.all(GroupHeaderView.self, in: page.view).first)
        let rows = TestViews.all(RoomRowView.self, in: page.view)
        let pill = { header.layer?.backgroundColor == FabricColor.resolved(.rowHover, in: DesignAppearance(header.effectiveAppearance)).color.cgColor }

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

        #expect(!atRest)
        #expect(overHeader.0 && overHeader.1.isEmpty && overHeader.2 == .pointingHand, "\(overHeader)")
        #expect(!overRow.0 && overRow.1 == [0] && overRow.2 == .green(.rest) && overRow.3, "\(overRow)")
        #expect(overJoined.0 == [1] && overJoined.1 == .outlined(.rest), "\(overJoined)")
        #expect(!away.0 && away.1.isEmpty)
    }

    // MARK: - Helpers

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

    /// A point `x` in from `view`'s leading edge, half way down, in its window's coordinates.
    static func point(in view: NSView, x: CGFloat) -> CGPoint {
        let frame = view.convert(view.bounds, to: nil)
        return CGPoint(x: frame.minX + x, y: frame.midY)
    }
}
