import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStrings
import FabricTestScratchTesting
import FabricTestViews
import Foundation
import Synchronization
import Testing

@testable import FabricUI

/// Search's suggestions panel and its results list under the pointer and the keyboard (hover batch B17; DESIGN 3.6.2 to
/// 3.6.6, C63, C64, C67): the panel over the window's shell as the field places it, the results list over a real account
/// store. The panel's and the list's hover go through the shared tracker, whose pointer a test sets
/// (`HoverTracker.pointerSource`); buttons and links take the pointer as AppKit tracks it (`PointerPath`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPointerTests {
    /// Twenty typed suggestions: the query row, then conversations, more than the panel's 480 pt hold.
    static func typed(_ count: Int = 20) throws -> SearchPanelContent {
        let conversations = try (1..<count).map { index in
            SearchPanelRow.conversation(
                SearchConversation(
                    room: try RoomId("!room\(index):example.org"), name: "noor \(index)", mark: .publicRoom, line: .members(3), membership: .joined,
                    encrypted: false), query: "noor")
        }
        return SearchPanelContent(chips: [], sections: [SearchPanelSection(header: nil, rows: [.query("noor")] + conversations)], footer: false)
    }

    @Test func theFirstScreenKeepsAHeadingWithItsFirstChoice() throws {
        let bench = try PanelBench()
        defer { bench.close() }
        let panel = bench.panel
        panel.hasQueryRow = true
        let person = SearchPerson(user: try UserId("@noor:example.org"), name: "Noor", photo: nil)
        let profiles = SearchPanelSection(header: .people, rows: [.person(person, query: "noor")])
        panel.show(try SearchPanelContent(chips: [], sections: Self.typed(7).sections + [profiles], footer: true), selection: .row(0))
        panel.frame.size.height = panel.contentHeight
        bench.layout()
        let last = try #require(bench.rows.last)
        let header = try #require(panel.headerViews.first)
        #expect(header.visibleRect.contains(header.bounds))
        #expect(last.visibleRect.contains(last.bounds))

        panel.frame.size.height = panel.contentHeight(width: panel.bounds.width, available: panel.frame.height - 36)
        bench.layout()
        #expect(header.visibleRect.intersection(header.bounds).isEmpty)
        #expect(last.visibleRect.intersection(last.bounds).isEmpty)
        panel.select(.row(7))
        #expect(last.visibleRect.contains(last.bounds))
    }

    @Test func aSuggestionWaitsForReleaseAndNeverOpensAReplacementRow() throws {
        let bench = try PanelBench()
        defer { bench.close() }
        bench.panel.show(try Self.typed(3), selection: .row(0))
        bench.layout()
        var chosen: [Int] = []
        bench.panel.rowClicked = { chosen.append($0) }
        let row = try #require(bench.rows.last)
        let centre = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        let down = try SearchRecentCrossTests.event(.leftMouseDown, at: centre, in: bench.window)
        let up = try SearchRecentCrossTests.event(.leftMouseUp, at: centre, in: bench.window)
        row.mouseDown(with: down)
        let held = chosen
        row.mouseDragged(with: try SearchRecentCrossTests.event(.leftMouseDragged, at: .zero, in: bench.window))
        row.mouseUp(with: up)
        let cancelled = chosen
        row.mouseDown(with: down)
        row.mouseUp(with: up)
        row.mouseDown(with: down)
        bench.panel.show(SearchRecentCrossTests.recents, selection: .row(0))
        bench.layout()
        row.mouseUp(with: up)

        #expect(held.isEmpty && cancelled.isEmpty)
        #expect(chosen == [2])
    }

    /// The pointer over a row selects it (Slack's `search/007`), so Return acts on what it chose; moving on selects the
    /// next one; leaving keeps the keyboard's selection and takes the hand away; rows rebuilt under a resting pointer
    /// (typing) keep the keyboard's selection; a scroll under a resting pointer selects the row now under it.
    @Test func thePointerSelectsTheRowUnderIt() throws {
        let bench = try PanelBench()
        bench.panel.show(try Self.typed(), selection: .row(0))
        bench.layout()
        let rows = bench.rows

        bench.point(at: try checked(3, of: rows, "the suggestion rows"))
        let overFourth = (bench.panel.selection, bench.panel.pointerCursor.shown)
        bench.point(at: try checked(1, of: rows, "the suggestion rows"))
        let overSecond = (bench.panel.selection, bench.selectedRows)
        bench.leave()
        let after = (bench.panel.selection, bench.panel.pointerCursor.shown)
        bench.point(at: try checked(2, of: bench.rows, "the suggestion rows"))
        bench.panel.show(try Self.typed(19), selection: .row(0))
        bench.layout()
        let rebuilt = bench.panel.selection
        let third = try checked(2, of: bench.rows, "the rebuilt suggestion rows")
        bench.point(at: third)
        let resting = third.convert(CGPoint(x: 60, y: 16), to: nil)
        bench.pointer = resting
        bench.panel.hover.recompute(.move)
        try bench.scroll(by: 2 * SearchPanelMetrics.rowHeight)
        let afterScroll = bench.panel.selection
        let underPointer = bench.rows.firstIndex { $0.convert($0.bounds, to: nil).contains(resting) }
        bench.close()

        #expect(overFourth.0 == .row(3) && overFourth.1 == .pointingHand, "\(overFourth)")
        #expect(overSecond.0 == .row(1) && overSecond.1 == [1], "only the row under the pointer is selected: \(overSecond)")
        #expect(after.0 == .row(1) && after.1 == nil, "\(after)")
        #expect(rebuilt == .row(0), "rows rebuilt under a resting pointer took the selection: \(rebuilt)")
        #expect(underPointer == 4 && afterScroll == .row(4), "after the scroll: \(afterScroll), under the pointer \(String(describing: underPointer))")
    }
}

/// The suggestions panel over the window's shell, as the field places it over the window's content, with the pointer
/// its tracker reads.
@MainActor
final class PanelBench {
    let shell: ShellRootController
    let window: NSWindow
    let panel = SearchPanelView()
    /// Where the pointer is, in window coordinates; nil outside the window.
    var pointer: CGPoint?

    init() throws {
        (shell, window) = FieldCoverTests.shell()
        let host = try #require(window.contentView)
        host.addSubview(panel, positioned: .above, relativeTo: nil)
        panel.frame = CGRect(x: 300, y: host.isFlipped ? 60 : host.bounds.height - 60 - SearchSuggestionsSurface.browsingHeight, width: 600, height: SearchSuggestionsSurface.browsingHeight)
        panel.hover.pointerSource = { [weak self] in self?.pointer }
        panel.pointerCursor.show = { _ in }
    }

    func layout() {
        panel.layoutSubtreeIfNeeded()
    }

    /// The selectable rows, top to bottom.
    var rows: [SearchPanelRowView] {
        panel.rowViews
    }

    /// The rows drawn selected, by their place.
    var selectedRows: [Int] {
        rows.enumerated().filter(\.element.selected).map(\.offset)
    }

    /// Moves the pointer to the middle of `row` and lets the tracker decide.
    func point(at row: NSView) {
        pointer = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
        panel.hover.recompute(.move)
    }

    /// The pointer leaves the panel.
    func leave() {
        pointer = CGPoint(x: 5, y: 5)
        panel.hover.recompute(.exit)
    }

    /// Scrolls the panel's rows down by `distance` under the resting pointer.
    func scroll(by distance: CGFloat) throws {
        let scroller = try #require(TestViews.all(in: panel).compactMap { $0 as? NSScrollView }.first)
        scroller.contentView.scroll(to: CGPoint(x: 0, y: scroller.contentView.bounds.minY + distance))
        scroller.reflectScrolledClipView(scroller.contentView)
        layout()
    }

    func close() {
        window.close()
    }
}
