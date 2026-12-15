import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The foot of a conversation's transcript through the production window (owner's report 2026-11-16, "I keep trying
/// to scroll down and I can't"): a conversation opened after another one, its gap above filled by a history page, its
/// newest message a thread root with reactions, and the composer's notice strip about unverified devices above the
/// message box. At the end of the transcript every part of the newest message lies above the box, and scrolling to the
/// end rests there.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptFootCompositionTests {
    /// The conversation of the report's shape.
    static let room = try! RoomId("!room0:fabric.test")
    /// Its newest message, a thread root with reactions.
    static let root = "$root:fabric.test"
    /// The root's text: two lines in the window's transcript.
    static let rootBody =
        "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple, visible and fun for everyone who joins the team this month."
    /// The room's `/messages`.
    static let messagesPath = "/_matrix/client/v3/rooms/!room0:fabric.test/messages"

    /// The live part of the conversation: a day of messages, a folded run of joins and profile changes, the next day's
    /// messages, and the root with its reactions and replies on the day after.
    static func live() throws -> [SceneMessage] {
        let day1: Int64 = 1_699_700_000_000
        let day2 = day1 + 86_400_000
        let day3 = day2 + 86_400_000
        var events = (0..<3).map { SceneMessage.text("$d1m\($0):fabric.test", in: room, body: "first day message \($0)", at: day1 + Int64($0) * 60_000) }
        for index in 0..<10 {
            var join = SceneMessage(
                room: room, id: "$join\(index):fabric.test", type: "m.room.member",
                content: #"{"membership":"join","displayname":"Joiner \#(index)"}"#, timestamp: day1 + 3_600_000 + Int64(index) * 1_000)
            join.sender = try UserId("@joiner\(index):fabric.test")
            join.stateKey = "@joiner\(index):fabric.test"
            events.append(join)
        }
        for index in 0..<2 {
            var renamed = SceneMessage(
                room: room, id: "$renamed\(index):fabric.test", type: "m.room.member",
                content: #"{"membership":"join","displayname":"Renamed \#(index)"}"#, timestamp: day1 + 3_700_000 + Int64(index) * 1_000)
            renamed.sender = try UserId("@joiner\(index):fabric.test")
            renamed.stateKey = "@joiner\(index):fabric.test"
            events.append(renamed)
        }
        events += (0..<2).map { SceneMessage.text("$d2m\($0):fabric.test", in: room, body: "second day message \($0)", at: day2 + Int64($0) * 60_000) }
        events.append(SceneMessage.text(root, in: room, body: rootBody, at: day3))
        let reactors = try [AppScene.alice] + (2..<6).map { try UserId("@joiner\($0):fabric.test") }
        for (index, person) in reactors.enumerated() {
            var reaction = SceneMessage(
                room: room, id: "$reaction\(index):fabric.test", type: "m.reaction",
                content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(root)","key":"\#(index == 0 ? "👀" : "➕")"}}"#,
                timestamp: day3 + 1_000 + Int64(index))
            reaction.sender = person
            events.append(reaction)
        }
        events += (0..<2).map { index in
            SceneMessage(
                room: room, id: "$reply\(index):fabric.test", type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"reply \#(index)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}}"#,
                timestamp: day3 + 2_000 + Int64(index))
        }
        return events
    }

    /// The history page above the live part: forty older messages, reaching the room's start.
    static func page() -> String {
        let chunk = (0..<40).reversed().map { index in
            #"{"event_id":"$old\#(index):fabric.test","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":\#(1_699_600_000_000 + Int64(index) * 60_000),"content":{"msgtype":"m.text","body":"older message \#(index)"}}"#
        }
        return #"{"start":"p0","chunk":[\#(chunk.joined(separator: ","))]}"#
    }

    /// The trust statement the report's conversation showed: five people with devices they have not verified.
    static func fivePeople() throws -> ConversationTrust {
        try ConversationTrust(
            changed: [],
            unsigned: (0..<5).map { UnsignedDevicesOwner(user: try UserId("@joiner\($0):fabric.test"), name: UserText("Joiner \($0)"), devices: 1) })
    }

    /// The window launched over two rooms, the second shown first, then the report's conversation.
    static func launch() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 2, messages: 30) { scene, account in
            try await scene.sync(try Self.live(), in: account.key, history: .gapAbove("p0"))
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-foot"}"#)
            scene.transport.answer(.get, Self.messagesPath, status: 200, body: Self.page())
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(open.rooms[0])
        return open
    }

    /// A history page of `count` events ending just before `before` (milliseconds), newest first as `/messages` answers
    /// backwards: its newest `joins` events are people joining, minutes apart, the rest messages an hour apart; it
    /// continues at `next` when given.
    static func page(_ index: Int, count: Int, joins: Int, before: Int64, next: String?) -> String {
        let events = (0..<count).map { offset -> String in
            if offset < joins {
                let user = "@pager\(index)x\(offset):fabric.test"
                return #"{"event_id":"$p\#(index)j\#(offset):fabric.test","room_id":"\#(room.rawValue)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":\#(before - Int64(offset + 1) * 60_000),"content":{"membership":"join","displayname":"Pager \#(index) \#(offset)"}}"#
            }
            return #"{"event_id":"$p\#(index)m\#(offset):fabric.test","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":\#(before - Int64(joins) * 60_000 - Int64(offset - joins + 1) * 3_600_000),"content":{"msgtype":"m.text","body":"paged message \#(index) \#(offset)"}}"#
        }
        let end = next.map { #","end":"\#($0)""# } ?? ""
        return #"{"start":"p\#(index)","chunk":[\#(events.joined(separator: ","))]\#(end)}"#
    }

    /// The four history pages of the owner's opening (16:35:56 to 16:35:57): 81, 50, 50 and 50 events, mostly people
    /// joining, which fold into a line or two, so each page leaves the gap near what shows and the next is asked for at
    /// once; the newest page's joins come just before the folded joins the live part starts with, and the last page
    /// reaches the room's start.
    static func fourPages() -> [String] {
        var before: Int64 = 1_699_700_000_000
        return [81, 50, 50, 50].enumerated().map { index, count in
            let joins = index == 0 ? 75 : 46
            defer { before -= Int64(joins) * 60_000 + Int64(count - joins) * 3_600_000 }
            return Self.page(index, count: count, joins: joins, before: before, next: index < 3 ? "p\(index + 1)" : nil)
        }
    }

    /// The window over the report's conversation, shown at its end after another conversation, with its gap above and
    /// no answer to any `/messages` request yet: the wire holds each one until the test answers it.
    static func launchWithAGapAbove() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 2, messages: 30) { scene, account in
            try await scene.sync(try Self.live(), in: account.key, history: .gapAbove("p0"))
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-foot"}"#)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(open.rooms[0])
        return open
    }

    /// The loaded row views of the conversation's transcript that are not on their row.
    static func misplaced(in timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("\(row): \(view.frame) on \(rect)")
            }
        }
        return found
    }

    /// The owner's opening: the conversation shows at its end while four history pages land above what shows, one
    /// after another, each asked for by the list itself as the one before is placed. The order is forced on the wire:
    /// the test waits for the list's next `/messages` request, answers it with the next page, and waits for that page's
    /// messages to show before the next. Every row view stays on its row, and the newest message's view ends where the
    /// transcript ends, so nothing of it lies below the end a scroll can reach.
    @Test func fourHistoryPagesLandingAboveKeepEveryRowInPlace() async throws {
        // Arrange
        let open = try await Self.launchWithAGapAbove()
        let timeline = open.window.timeline
        let shows = { (page: Int) in timeline.displayed.contains { "\($0.id)".contains("$p\(page)m") } }

        // Act
        for (index, page) in Self.fourPages().enumerated() {
            await open.scene.transport.waitForRequests(index + 1, .get, prefix: Self.messagesPath)
            open.scene.transport.answerOnce(.get, Self.messagesPath, status: 200, body: page)
            await open.scene.settle { shows(index) }
        }
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let placed = (0..<4).map(shows)
        let asked = open.scene.transport.requests(.get, Self.messagesPath).count
        let misplaced = Self.misplaced(in: timeline)
        let last = timeline.table.numberOfRows - 1
        let newest = timeline.table.rowView(atRow: last, makeIfNecessary: false)?.frame
        let tableEnd = timeline.table.bounds.height
        let viewportEnd = timeline.scrollView.contentView.bounds.maxY
        await open.close()

        // Assert
        #expect(placed == [true, true, true, true], "every page was placed: \(placed)")
        #expect(asked == 4, "the list asked for the four pages, one each: \(asked)")
        #expect(misplaced.isEmpty, "row views off their rows: \(misplaced.prefix(4))")
        #expect(newest?.maxY == tableEnd)
        #expect(viewportEnd == tableEnd)
    }

    /// The geometry of the transcript's foot, in the window: the newest row's frame and what its view draws, the
    /// table's end and the viewport's, and the top of the composer's box.
    struct Foot: CustomStringConvertible {
        let row: CGRect
        let drawn: CGRect
        let tableEnd: CGFloat
        let viewportEnd: CGFloat
        let listBottom: CGFloat
        let boxTop: CGFloat
        let lastIsRoot: Bool

        var description: String {
            "row=\(row) drawn=\(drawn) tableEnd=\(tableEnd) viewportEnd=\(viewportEnd) listBottom=\(listBottom) boxTop=\(boxTop) lastIsRoot=\(lastIsRoot)"
        }
    }

    /// Reads the foot after laying the window out.
    static func foot(of open: OpenWindow) -> Foot {
        let window = open.window
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let timeline = window.timeline
        let table = timeline.table
        let last = table.numberOfRows - 1
        let rowView = table.rowView(atRow: last, makeIfNecessary: true)
        rowView?.layoutSubtreeIfNeeded()
        var drawn = table.rect(ofRow: last)
        func walk(_ view: NSView) {
            for sub in view.subviews where !sub.isHidden && sub.alphaValue > 0 && sub.frame.height > 0 {
                drawn = drawn.union(sub.convert(sub.bounds, to: table))
                walk(sub)
            }
        }
        if let rowView {
            walk(rowView)
        }
        let toWindow = { (rect: CGRect) in table.convert(rect, to: nil) }
        let clip = timeline.scrollView.contentView
        let surface = window.pane.composerSurface
        let box = surface.trustRow.isHidden ? surface.convert(surface.bounds, to: nil) : surface.trustRow.convert(surface.trustRow.bounds, to: nil)
        return Foot(
            row: toWindow(table.rect(ofRow: last)), drawn: toWindow(drawn), tableEnd: table.bounds.height, viewportEnd: clip.bounds.maxY,
            listBottom: timeline.scrollView.convert(timeline.scrollView.bounds, to: nil).minY, boxTop: box.maxY,
            lastIsRoot: timeline.displayed.last?.id == .item(.event(try! EventId(root))))
    }

    /// The report's conversation with the strip: at the end of the transcript the newest message's whole frame, with
    /// its reactions and replies bar, lies above the strip, and its row ends where the table ends.
    @Test func newestMessageLiesWhollyAboveTheNoticeStrip() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.scene.settle { open.window.timeline.gapRequestsInFlight == 0 }

        // Act
        open.window.pane.composerSurface.showTrust(try Self.fivePeople())
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let timeline = open.window.timeline
        let clip = timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(timeline.table.bounds.height - clip.bounds.height, 0)))
        timeline.scrollView.reflectScrolledClipView(clip)
        let foot = Self.foot(of: open)
        await open.close()

        // Assert
        #expect(foot.lastIsRoot)
        #expect(foot.drawn.minY >= foot.row.minY - 0.5, "the newest message draws nothing below its row: \(foot)")
        #expect(foot.row.minY >= foot.boxTop, "the newest row lies above the strip: \(foot)")
        #expect(foot.viewportEnd >= foot.tableEnd - 0.5)
    }

    /// The owner's hint (2026-11-16 19:05): the strip is not there when the conversation opens at its end; it appears once
    /// the members' devices are read, so the message box grows upward under a list already at its end, and goes again
    /// when they are verified. Each time the newest message stays whole above the box and the list rests at its end.
    @Test func stripAppearingAndGoingAtTheEndKeepsTheNewestMessageWhole() async throws {
        // Arrange
        let open = try await Self.launch()
        await open.scene.settle { open.window.timeline.gapRequestsInFlight == 0 }
        open.window.pane.composerSurface.showTrust(.quiet)
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let quietFoot = Self.foot(of: open)

        // Act
        open.window.pane.composerSurface.showTrust(try Self.fivePeople())
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let stripFoot = Self.foot(of: open)
        open.window.pane.composerSurface.showTrust(.quiet)
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let goneFoot = Self.foot(of: open)
        await open.close()

        // Assert
        for (name, foot) in [("before", quietFoot), ("with the strip", stripFoot), ("after", goneFoot)] {
            #expect(foot.lastIsRoot, "\(name)")
            #expect(foot.row.minY >= foot.boxTop, "\(name): the newest row lies above the box: \(foot)")
            #expect(foot.drawn.minY >= foot.row.minY - 0.5, "\(name): nothing drawn below the newest row: \(foot)")
            #expect(foot.viewportEnd >= foot.tableEnd - 0.5, "\(name): the list rests at its end: \(foot)")
        }
        #expect(stripFoot.boxTop > quietFoot.boxTop, "the strip made the box taller")
    }

    /// A page of history landing above, far out of sight, gives a row there a new identity and another height (the path
    /// of the owner's opening, which placed four pages): the
    /// conversation's live part starts with one person joining on its first day (a room-change row with its actor's
    /// picture), then three screens and more of messages, the list at its end; the page brings three more people joining
    /// that day just before, and the four changes fold into one line, a row of its own identity, shorter. Every row
    /// view on screen stays on its row and the newest message's view ends where the transcript ends, with nothing for
    /// the table to put back: rows that take new identities with the rows around them are placed right by AppKit; only a
    /// row replaced under its own identity out of sight is not (`TranscriptRowPlacementTests`).
    @Test func pageLandingFarAboveFoldsARowAndKeepsEveryRowInPlace() async throws {
        // Arrange
        let day: Int64 = 1_699_700_000_000
        let open = try await OpenWindow.launch(rooms: 2, messages: 3) { scene, account in
            var join = SceneMessage(
                room: Self.room, id: "$solo:fabric.test", type: "m.room.member", content: #"{"membership":"join","displayname":"Solo Joiner"}"#,
                timestamp: day + 600_000)
            join.sender = try UserId("@solo:fabric.test")
            join.stateKey = "@solo:fabric.test"
            let messages = (0..<70).map { index in
                SceneMessage.text("$live\(index):fabric.test", in: Self.room, body: index.isMultiple(of: 3) ? Self.rootBody : "live message \(index)", at: day + 3_600_000 + Int64(index) * 60_000)
            }
            try await scene.sync([join] + messages, in: account.key, history: .gapAbove("p0"))
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-foot"}"#)
            scene.transport.answer(.get, Self.messagesPath, status: 200, body: Self.page(9, count: 3, joins: 3, before: day + 600_000, next: nil))
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(open.rooms[0])
        let timeline = open.window.timeline
        await open.scene.settle { timeline.gapRequestsInFlight == 0 }
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let solo = TimelineRowID.item(.event(try EventId("$solo:fabric.test")))
        // The live opening is shorter than this fixture. Bring the older local rows
        // into the table before delivering the page that folds their first join.
        if !timeline.displayed.contains(where: { $0.id == solo }) {
            timeline.model?.loadOlder()
            await open.scene.settle { timeline.displayed.contains { $0.id == solo } }
            open.window.window?.contentView?.layoutSubtreeIfNeeded()
        }
        let soloRow = try #require(timeline.displayed.firstIndex { $0.id == solo })
        let soloHeight = timeline.table.rect(ofRow: soloRow).height
        let clip = timeline.scrollView.contentView.bounds
        let farAbove = timeline.table.rect(ofRow: soloRow).maxY < clip.minY - clip.height
        let gap = try #require(try await RoomSettingsFollowCompositionTests.mainGaps(of: Self.room, in: open).first)

        // Act
        _ = await open.session.surface.pagination.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(1)))
        await open.scene.settle { !timeline.displayed.contains { $0.id == solo } }
        let folded = timeline.displayed.firstIndex { if case .collapsedRun = $0.content { true } else { false } }
        let foldedHeight = folded.map { timeline.table.rect(ofRow: $0).height }
        let misplaced = Self.misplaced(in: timeline)
        let last = timeline.table.numberOfRows - 1
        let newest = timeline.table.rowView(atRow: last, makeIfNecessary: false)?.frame
        let tableEnd = timeline.table.bounds.height
        await open.close()

        // Assert
        #expect(farAbove, "the joining row lies more than a screen above what shows")
        #expect(foldedHeight != nil && foldedHeight != soloHeight, "the page folded the joins into a row of another height: \(soloHeight) to \(String(describing: foldedHeight))")
        #expect(misplaced.isEmpty, "row views off their rows: \(misplaced.prefix(4))")
        #expect(newest?.maxY == tableEnd)
    }
}
