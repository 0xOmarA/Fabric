import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The sidebar's hover is a function of where the pointer is and how the rows are laid out (`HoverTracker`): at any
/// moment at most one row shows the hover look, and it is the row under the pointer, or none where the pointer is off
/// the list or over something lying over it that takes the click. The tests set the tracker's pointer (its seam) and
/// recompute as the list's own tracking area, scroll observation and reloads do; nothing models AppKit's enter and
/// exit events.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarHoverTests {
    /// Twenty busy rooms and one mention below them, so the list scrolls and the "↓" capsule shows.
    static func scene() async throws -> (RoomListWindow, ListsStore) {
        let store = try await ListsStore.make()
        let rooms = (0..<20).map { SidebarListControllerTests.id("busy\($0)") }
        let mention = SidebarListControllerTests.id("mention")
        try await store.joinAll((rooms + [mention]).map { ListsRoom(room: $0, name: SidebarListControllerTests.name(of: $0), members: [ListsStore.alice]) })
        try await store.sync(
            rooms.enumerated().map { ListsMessage("$b\($0)", in: $1, body: "hi", at: 1_700_000_200_000 + Int64($0) * 1_000) } + [
                ListsMessage(
                    "$mention", in: mention, from: ListsStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"look","m.mentions":{"user_ids":["@me:example.org"]}}"#, at: 1_700_000_100_000)
            ])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.last?.id == mention && !list.mentionsCapsule.isHidden && window.scheduler.state == .paused }
        window.window.layoutIfNeeded()
        return (window, store)
    }

    /// The rows that show the hover look.
    static func lit(_ list: RoomListViewController) -> [SidebarRowID] {
        var ids: [SidebarRowID] = []
        list.table.enumerateAvailableRowViews { view, index in
            let shows =
                (view as? RoomListRowView)?.hovered == true || (view as? SidebarSectionHeaderView)?.hovered == true
                || (view as? SidebarAddRowView)?.hovered == true
            if shows, list.rows.indices.contains(index) {
                ids.append(list.rows[index].id)
            }
        }
        return ids
    }

    /// The row the layout puts under `point` (window coordinates), if any.
    static func under(_ point: CGPoint, in list: RoomListViewController) -> [SidebarRowID] {
        guard let clip = list.table.enclosingScrollView?.contentView, clip.convert(clip.bounds, to: nil).contains(point) else {
            return []
        }
        let index = list.table.row(at: list.table.convert(point, from: nil))
        return list.rows.indices.contains(index) ? [list.rows[index].id] : []
    }

    /// The pointer, set as the window would report it, and the list told as its tracking area tells it.
    @MainActor
    final class Pointer {
        var location: CGPoint?
        let list: RoomListViewController

        init(_ list: RoomListViewController) {
            self.list = list
            list.hover.pointerSource = { [unowned self] in self.location }
        }

        func move(to point: CGPoint) {
            location = point
            list.hover.recompute(.move)
        }

        func leave() {
            location = nil
            list.hover.recompute(.exit)
        }
    }

    /// Down the list over rows and a header, then five scrolls of 37 pt under the still pointer, then a scroll back and
    /// the pointer leaving: after every step at most one row shows the hover, and it is the one under the pointer.
    @Test func oneRowLitAndItIsTheOneUnderThePointerAfterMovesAndScrolls() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list
        let scroll = try #require(list.table.enclosingScrollView)
        let clip = scroll.contentView
        let shown = clip.convert(clip.bounds, to: nil)
        let pointer = Pointer(list)
        var steps: [(String, lit: [SidebarRowID], under: [SidebarRowID])] = []
        let record = { (name: String, point: CGPoint) in steps.append((name, Self.lit(list), Self.under(point, in: list))) }

        // Act
        for fraction in [0.95, 0.8, 0.6, 0.4, 0.2] {
            let point = CGPoint(x: 60, y: shown.minY + shown.height * fraction)
            pointer.move(to: point)
            record("move \(fraction)", point)
        }
        let resting = CGPoint(x: 60, y: shown.midY)
        pointer.move(to: resting)
        for step in 1...5 {
            clip.scroll(to: CGPoint(x: 0, y: clip.bounds.minY + 37))
            scroll.reflectScrolledClipView(clip)
            window.window.layoutIfNeeded()
            record("scroll \(step)", resting)
        }
        clip.scroll(to: .zero)
        scroll.reflectScrolledClipView(clip)
        window.window.layoutIfNeeded()
        record("scroll back", resting)
        pointer.leave()
        let afterLeaving = Self.lit(list)
        window.close()
        await store.release()

        // Assert
        let wrong = steps.filter { $0.lit != $0.under }
        #expect(wrong.isEmpty, "steps where the lit rows differ from the row under the pointer: \(wrong)")
        #expect(steps.filter { $0.0.hasPrefix("scroll") }.contains { !$0.under.isEmpty }, "rows passed under the pointer")
        #expect(Set(steps.filter { $0.0.hasPrefix("scroll") }.map(\.under)).count > 1, "the scrolls brought other rows under the pointer")
        #expect(afterLeaving.isEmpty, "\(afterLeaving)")
    }

    /// Just above the "Unread mentions" capsule the list's lowest row under the pointer shows its hover; on the capsule,
    /// where the list now ends (no row lies under its glass), none does; with the Delete modal's scrim over the window,
    /// none does either; once it goes, the row does again.
    @Test func noRowLitUnderTheCapsuleOrTheDeleteModal() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list
        let capsule = list.mentionsCapsule.convert(list.mentionsCapsule.bounds, to: nil)
        let scroll = try #require(list.table.enclosingScrollView)
        let rows = scroll.convert(scroll.bounds, to: nil)
        let beside = CGPoint(x: 6, y: rows.minY + 10)
        let on = CGPoint(x: capsule.midX, y: capsule.midY)
        let pointer = Pointer(list)

        // Act
        pointer.move(to: beside)
        let besideCapsule = Self.lit(list)
        pointer.move(to: on)
        let onCapsule = Self.lit(list)
        pointer.move(to: beside)
        let preview = MessagePreview(sender: "Noor", senderID: "@noor:example.org", time: "10:00 AM", text: "hello")
        let modal = try #require(DeleteMessageModal.show(preview, in: window.window) { _ in })
        pointer.move(to: CGPoint(x: beside.x + 2, y: beside.y))
        let underScrim = Self.lit(list)
        modal.close(confirmed: false)
        pointer.move(to: beside)
        let afterModal = Self.lit(list)
        window.close()
        await store.release()

        // Assert
        #expect(besideCapsule == Self.under(beside, in: list) && !besideCapsule.isEmpty, "\(besideCapsule)")
        #expect(onCapsule.isEmpty, "\(onCapsule)")
        #expect(underScrim.isEmpty, "\(underScrim)")
        #expect(afterModal == besideCapsule, "\(afterModal)")
    }

    /// The pointer rests on a row and the list reloads under it (the density changes, so every row's height does): only
    /// the row now under the pointer shows the hover, and a row view reused for another row drops the look it had.
    @Test func reloadUnderAStillPointerLightsOnlyTheRowNowUnderIt() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list
        let scroll = try #require(list.table.enclosingScrollView)
        let clip = scroll.contentView
        let shown = clip.convert(clip.bounds, to: nil)
        let resting = CGPoint(x: 60, y: shown.minY + shown.height * 0.3)
        let pointer = Pointer(list)
        pointer.move(to: resting)
        let before = (lit: Self.lit(list), under: Self.under(resting, in: list))

        // Act
        list.setDensity(.compact)
        window.window.layoutIfNeeded()
        let after = (lit: Self.lit(list), under: Self.under(resting, in: list))
        window.close()
        await store.release()

        // Assert
        #expect(before.lit == before.under && !before.lit.isEmpty, "\(before)")
        #expect(after.under != before.under, "the reload moved another row under the pointer: \(after)")
        #expect(after.lit == after.under, "\(after)")
    }

    /// Each change of the hovered row is traced in the `hover` log category at info level, by kinds and the hit view's
    /// class only: ten changes in one burst write at most four lines, the first names the sidebar, a row, the move and
    /// the class the window's hit test returned, and no line carries a room's name or identifier.
    @Test(.enabled(if: LogLines.tapped, "skipped in release: it reads the app's log lines through LogTap, which FabricCore builds in debug only"))
    func hoverChangesAreTracedByKindAtMostFourLinesASecond() async throws {
        #if DEBUG
            // Arrange
            let (window, store) = try await Self.scene()
            let list = window.list
            let scroll = try #require(list.table.enclosingScrollView)
            let shown = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
            let pointer = Pointer(list)
            let points = (0..<10).map { CGPoint(x: 60, y: shown.minY + shown.height * (0.15 + 0.08 * Double($0))) }

            // Act
            let lines = await LogTap.listen { tap in
                for point in points {
                    pointer.move(to: point)
                }
                return tap.records.filter { $0.category == .hover && $0.text.contains("sidebar") }
            }
            window.close()
            await store.release()

            // Assert
            #expect(!lines.isEmpty && lines.count <= 4, "\(lines.map(\.publicText))")
            #expect(lines.allSatisfy { $0.level == .info })
            #expect(lines.first?.publicText.contains("sidebar hover row after move; hit") == true, "\(lines.first?.publicText ?? "")")
            #expect(lines.first.map { !$0.publicText.contains("hit nothing") && $0.publicText.contains("_NS") || $0.publicText.contains("View") } == true, "the hit view's class: \(lines.first?.publicText ?? "")")
            #expect(lines.allSatisfy { !$0.text.contains("busy") && !$0.text.contains("example.org") }, "\(lines.map(\.text))")
        #endif
    }

    /// Over a row the pointer is the pointing hand, as over anything a click acts on (Slack shows it over a hovered row);
    /// moving to another row reasserts it after a native cursor reset; onto the capsule, where no row is hovered, it goes back
    /// to the arrow, and leaving the list sets nothing more.
    @Test func pointingHandWhileARowIsHovered() async throws {
        // Arrange
        let (window, store) = try await Self.scene()
        let list = window.list
        var shapes: [PointerShape] = []
        list.pointerCursor.show = { shapes.append($0) }
        let scroll = try #require(list.table.enclosingScrollView)
        let shown = scroll.contentView.convert(scroll.contentView.bounds, to: nil)
        let capsule = list.mentionsCapsule.convert(list.mentionsCapsule.bounds, to: nil)
        let pointer = Pointer(list)

        // Act
        pointer.move(to: CGPoint(x: 60, y: shown.minY + shown.height * 0.6))
        list.table.didTrackClick()
        pointer.move(to: CGPoint(x: 60, y: shown.minY + shown.height * 0.4))
        pointer.move(to: CGPoint(x: capsule.midX, y: capsule.midY))
        pointer.leave()
        window.close()
        await store.release()

        // Assert
        #expect(shapes == [.pointingHand, .pointingHand, .pointingHand, .arrow], "\(shapes)")
    }
}

/// Whether this build can read the app's log lines in a test (`LogTap`, debug builds only).
private enum LogLines {
    /// True in a debug build.
    static let tapped: Bool = {
        #if DEBUG
            true
        #else
            false
        #endif
    }()
}
