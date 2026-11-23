import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The list pane's foot notices [C36] have their own place below every list (the owner's report of 2026-11-23: the
/// "Syncing history, 82%" notice lay over the Mentions cards; the critic's A128: Home rows under the foot, clicks on
/// them reaching the foot's link). For every view the rail and View menu put in the pane, every set of notices the foot
/// shows and three window sizes, over the production window: no visible row of the list meets the foot, no band wider
/// than the list's own bottom inset lies between the list and the first notice, a click at the middle of each visible
/// row reaches that row's list, and the last row scrolls into view clear of the foot.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FootNoticeClearanceCompositionTests {
    /// The views of the list pane the check walks.
    enum PaneView: String, CaseIterable {
        /// Home's room list.
        case home
        /// The DMs view.
        case directMessages
        /// The Mentions view.
        case mentions
        /// View › All Unreads.
        case unreads
    }

    /// The window sizes: the shortest the shell keeps its list pane at, the default, a large one.
    static let sizes = [NSSize(width: 760, height: 480), NSSize(width: 1_280, height: 800), NSSize(width: 1_680, height: 1_050)]

    /// The sets of notices: the running sync alone (the owner's picture), with this Mac unverified (both pinned, never
    /// folded), with two reminders more that fold into "N more…", and the offline line alone.
    static let noticeSets: [(name: String, lines: [HealthLine])] = {
        let wording = HealthWording(server: "example.org", user: "@me:example.org")
        // The running sync's share as the footer draws it: one line whose words are the link to Settings › Sync.
        let syncWords = "Syncing history, 82%"
        let sync = HealthLine(
            glyph: .syncing, text: syncWords, button: (syncWords, .fix(.showSettings(.sync))), progress: 0.82, pinned: true)
        let unverified = HealthLine.of(.thisMacUnverified, wording: wording)
        let recovery = HealthLine.of(.recoveryNotSetUp, wording: wording)
        return [
            ("sync", [sync]), ("unverified+sync", [unverified, sync]), ("unverified+recovery+offline+sync", [unverified, recovery, HealthLine.offline, sync]),
            ("offline", [HealthLine.offline]),
        ]
    }()

    /// Thirty conversations with a message each (all unread), the last ten direct ones, the first ten with a mention:
    /// every view lists more rows than the shortest window shows.
    @Test func noListRowMeetsTheFootInAnyViewWithAnyNoticesAtAnySize() async throws {
        // Arrange
        let mentioned = try (0..<10).map { (try EventId("$m\($0)-0:fabric.test"), try RoomId("!room\($0):fabric.test")) }
        let open = try await OpenWindow.launch(rooms: 30, messages: 1) { scene, account in
            let direct = (20..<30).map { "\"!room\($0):fabric.test\"" }.joined(separator: ",")
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":[\#(direct)]}"#, in: account.key)
            try await scene.writeAsOwner(of: account.key, projections: true) { transaction throws(StoreFailure) in
                for (event, room) in mentioned {
                    _ = try ServerHighlights.record(event, room: room, threadRoot: nil, in: &transaction)
                }
            }
        }
        await open.waitUntilOwned()
        let native = try #require(open.window.window)
        var problems: [String] = []
        var checked = 0

        // Act
        for view in PaneView.allCases {
            await Self.choose(view, in: open)
            for size in Self.sizes {
                native.setContentSize(size)
                for notices in Self.noticeSets {
                    let found = await Self.problems(in: view, of: open, showing: notices.lines)
                    checked += found.rows
                    problems += found.problems.map { "\(view.rawValue) \(Int(size.width))x\(Int(size.height)) \(notices.name): \($0)" }
                }
            }
        }
        await open.close()

        // Assert
        #expect(checked > 0)
        #expect(problems.isEmpty, "\(problems.count) problems:\n\(problems.prefix(40).joined(separator: "\n"))")
    }

    /// The cover the sidebar measures: the part of its content the foot overlaps, from the content's bottom edge, and
    /// nothing when AppKit stacked the content above the foot (the rebuilt UI's real window, where a list that reserved
    /// the notices' height left an empty band as tall as them), when the foot is hidden, or when it is elsewhere.
    @Test func theCoverIsWhatTheFootOverlapsAndNothingWhenTheContentStandsAboveIt() {
        // Arrange
        let pane = NSView(frame: CGRect(x: 0, y: 0, width: 260, height: 600))
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 260, height: 600))
        let foot = NSView(frame: CGRect(x: 0, y: 0, width: 260, height: 75))
        pane.addSubview(content)
        pane.addSubview(foot)
        let elsewhere = NSView(frame: CGRect(x: 0, y: 0, width: 260, height: 75))

        // Act
        let over = SessionSidebarController.cover(of: foot, over: content)
        content.frame = CGRect(x: 0, y: 75, width: 260, height: 525)
        let stacked = SessionSidebarController.cover(of: foot, over: content)
        content.frame = CGRect(x: 0, y: 40, width: 260, height: 560)
        let partly = SessionSidebarController.cover(of: foot, over: content)
        foot.isHidden = true
        let hidden = SessionSidebarController.cover(of: foot, over: content)
        let apart = SessionSidebarController.cover(of: elsewhere, over: content)
        let none = SessionSidebarController.cover(of: nil, over: content)

        // Assert
        #expect(over == 75)
        #expect(stacked == 0)
        #expect(partly == 35)
        #expect(hidden == 0 && apart == 0 && none == 0)
    }

    /// Chooses `view` and waits until its list shows six rows or more.
    static func choose(_ view: PaneView, in open: OpenWindow) async {
        let window = open.window
        switch view {
        case .home, .directMessages, .mentions:
            if window.unreadsList != nil {
                window.router.perform(.showMessagesScope, sender: nil)
                await open.scene.settle { window.unreadsList == nil }
            }
            let tile = window.shell.rail.tabTiles[view == .home ? 0 : view == .directMessages ? 1 : 2]
            tile.sendAction(tile.action, to: tile.target)
        case .unreads:
            window.router.perform(.showAllUnreads, sender: nil)
        }
        await open.scene.settle { (table(of: view, in: open)?.numberOfRows ?? 0) >= 6 }
    }

    /// The table `view` shows its rows in, when it shows.
    static func table(of view: PaneView, in open: OpenWindow) -> NSTableView? {
        switch view {
        case .home: open.session.listView.tab == .home && open.window.unreadsList == nil ? open.session.list.table : nil
        case .directMessages: open.session.listView.tab == .directMessages ? open.session.list.table : nil
        case .mentions: open.window.mentionsList?.table
        case .unreads: open.window.unreadsList?.table
        }
    }

    /// Shows `lines` at the foot, lets the window lay out, and returns what meets the foot, with how many rows were read.
    static func problems(in view: PaneView, of open: OpenWindow, showing lines: [HealthLine]) async -> (problems: [String], rows: Int) {
        let footer = open.window.windowHealth.footer
        footer.show(lines)
        open.window.window?.layoutIfNeeded()
        await open.scene.settle { !footer.isHiddenOrHasHiddenAncestor && footer.bounds.height > 0 }
        guard let native = open.window.window, let content = native.contentView else {
            return (["no window"], 0)
        }
        native.layoutIfNeeded()
        guard let table = table(of: view, in: open), table.numberOfRows > 0, let clip = table.enclosingScrollView?.contentView else {
            return (["the list shows no rows"], 0)
        }
        guard !footer.isHiddenOrHasHiddenAncestor, footer.bounds.height > 0 else {
            return (["the foot is not shown"], 0)
        }
        let foot = footer.convert(footer.bounds, to: nil)
        var problems: [String] = []
        table.scrollRowToVisible(0)
        native.layoutIfNeeded()
        let visible = clip.convert(clip.bounds, to: nil)
        if visible.intersects(foot) {
            problems.append("the list's visible area \(visible) meets the foot \(foot)")
        }
        let range = table.rows(in: table.visibleRect)
        for row in range.lowerBound..<(range.lowerBound + range.length) {
            let shown = table.rect(ofRow: row).intersection(table.visibleRect)
            guard !shown.isEmpty else { continue }
            let inWindow = table.convert(shown, to: nil)
            if inWindow.intersects(foot) {
                problems.append("row \(row) \(inWindow) lies under the foot \(foot)")
            }
            let middle = CGPoint(x: inWindow.midX, y: inWindow.midY)
            let hit = content.hitTest(middle)
            if !(hit.map { $0 === table || $0.isDescendant(of: table) } ?? false) {
                problems.append("a click on row \(row) reaches \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
            }
        }
        let last = table.numberOfRows - 1
        table.scrollRowToVisible(last)
        native.layoutIfNeeded()
        let lastRow = table.convert(table.rect(ofRow: last), to: nil)
        if lastRow.intersects(foot) {
            problems.append("the last row scrolled into view \(lastRow) lies under the foot \(foot)")
        }
        // No band between the list and the first notice wider than the list's own bottom inset: the room list's rule and
        // its breathing space, and the band of its capsule while that shows (3.4.8); none for a view in its place. Read
        // away from the list's top, where the room list may also end above a section heading it would leave alone at
        // its foot (`SidebarFooterEdge.initialHeight`).
        let end = clip.convert(clip.bounds, to: nil)
        let capsule = view == .home || view == .directMessages ? open.session.list.mentionsCapsule : nil
        let capsuleBand = capsule.map { $0.isHidden ? 0 : $0.intrinsicContentSize.height + 2 * UnreadMentionsCapsule.bottomGap } ?? 0
        let inset = (capsule == nil ? 0 : SidebarFooterEdge.reserve) + capsuleBand
        if end.minY - foot.maxY > inset + 1 {
            problems.append("an empty band of \(end.minY - foot.maxY) pt between the list \(end) and the foot \(foot), the list's own inset \(inset)")
        }
        table.scrollRowToVisible(0)
        return (problems, range.length)
    }
}
