import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Timeline windows (DC 7.8): gaps are rows in every window, identities survive insertions (C44).
@Suite(.serialized, .scratchDirectory)
struct TimelineWindowTests {
    /// C44: E0..E50 stored; the server gains E51..E150; a limited sync delivers E141..E150. After a cold restart
    /// (new readers) the latest window shows E0..E50, one gap row and E141..E150. Filling the gap page by page
    /// keeps every earlier row's identity and order and the gap's ID while it lasts, never shows events on both
    /// sides of a hole as adjacent, and ends with E0..E150 contiguous at a continuous live edge.
    @Test func windowIdentitiesStableAcrossInsertions() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "c44", head: 51)
        let initial = try server.sync(since: nil, limit: 60, epoch: 1)
        server.head = 151
        let limited = try server.sync(since: 51, limit: 10, epoch: 1)
        let pages = try stride(from: 141, to: 51, by: -30).map { try server.backwardPage(from: $0, to: 51, size: 30) }
        let scripted = server
        _ = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            return try TimelineFixture.applySync(limited, &txn)
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: try fixture.schema.readers(), area: .timeline, migrations: .empty))
        let rows = try WindowRows(TimelineWindow.maximumRows)

        // Act
        var snapshots = [try await Self.latest(windows, scripted.room, rows)]
        for page in pages {
            _ = try await fixture.write { txn throws(StoreFailure) in
                guard let gap = try ShapeReader.read(scripted.room, tag: scripted.tag, txn).gaps.last else {
                    throw Fixture.failure("the gap closed early")
                }
                return try TimelineFixture.applyPage(page, into: gap.id, .backward, &txn)
            }
            snapshots.append(try await Self.latest(windows, scripted.room, rows))
        }

        // Assert
        let first = snapshots[0]
        let gapRows = first.items.filter { if case .gap = $0.content { true } else { false } }
        #expect(Self.events(first) == Array(0...50) + Array(141...150))
        #expect(first.items.first?.content == .boundary(.roomStart))
        try #require(gapRows.count == 1)
        #expect(Self.eventBefore(gapRows[0], in: first) == 50)
        #expect(first.liveEdge == .continuous)
        #expect(zip(snapshots, snapshots.dropFirst()).allSatisfy { Self.keepsIdentities(from: $0.0, to: $0.1) })
        #expect(snapshots.allSatisfy(Self.showsNoHole))
        #expect(snapshots.dropFirst().dropLast().allSatisfy { $0.items.contains { $0.id == gapRows[0].id } })
        #expect(Self.events(snapshots[snapshots.count - 1]) == Array(0...150))
        #expect(snapshots[snapshots.count - 1].items.filter { $0.id == gapRows[0].id }.isEmpty)
    }

    /// A window around a placed event holds the rows before and from it, in order; paging before its first
    /// row continues without overlap; a focus that is not placed reports `focusNotPlaced`, and a window that
    /// ends at a live-end gap reports it.
    @Test func windowsAroundAndBeforeACursorJoinWithoutOverlap() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "nav", head: 30)
        let initial = try server.sync(since: nil, limit: 40, epoch: 1)
        server.head = 39
        let overtaken = try server.sync(since: 30, limit: 1, epoch: 1)
        server.head = 40
        let sealing = try server.context(around: 39, before: 1, after: 0)
        let scripted = server
        _ = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(initial, &txn)
            _ = try TimelineFixture.applyContext(sealing, &txn)
            return try TimelineFixture.applySync(overtaken, &txn)
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: try fixture.schema.readers(), area: .timeline, migrations: .empty))

        // Act
        let around = try await windows.window(room: scripted.room, .around(try scripted.eventID(15), try WindowRows(6))).value
        let aroundRows = Self.window(around)
        let before = try await windows.window(
            room: scripted.room, .before(try #require(aroundRows?.items.first?.cursor), try WindowRows(4))).value
        let missing = try await windows.window(room: scripted.room, .around(try scripted.eventID(35), try WindowRows(6))).value
        let latest = try await windows.window(room: scripted.room, .latest(try WindowRows(2))).value

        // Assert
        #expect(aroundRows.map(Self.events) == [12, 13, 14, 15, 16, 17])
        #expect(aroundRows?.liveEdge == .notAtLiveEnd)
        #expect(Self.window(before).map(Self.events) == [8, 9, 10, 11])
        #expect(missing == .focusNotPlaced)
        #expect(Self.window(latest).map(Self.events) == [39])
        #expect(Self.window(latest)?.items.last.map { if case .gap = $0.content { true } else { false } } == true)
        #expect(Self.window(latest).map { if case .gapAtEnd = $0.liveEdge { true } else { false } } == true)
    }

    /// DC 7.3 places a `visibilityLimit` boundary wherever the server says no earlier events are available: the first
    /// sync (events 10 to 19, no `prev_batch`) puts one before event 10, and a later sync that does not continue the
    /// stored live end (events 25 to 29, again no `prev_batch`, from a new epoch) puts a second one after event 19, in the
    /// same main sequence. The window reads both, each in its place, as two rows of different identities, so the list
    /// never drops one as a repeated row.
    ///
    /// Breakage (2026-11-17): both rows read as `boundary(main, visibilityLimit)`, and the transcript's guard against
    /// repeated rows dropped the second line (`PinsTabCompositionTests` failed on it under that guard).
    @Test func twoHistoryHiddenLinesOfOneSequenceAreTwoRows() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "twolimits", head: 20)
        let first = try Self.breakWithoutPrevBatch(server, from: 10, epoch: 1)
        server.head = 30
        let second = try Self.breakWithoutPrevBatch(server, from: 25, epoch: 2)
        let scripted = server
        _ = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            _ = try TimelineFixture.applySync(first, &txn)
            return try TimelineFixture.applySync(second, &txn)
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: try fixture.schema.readers(), area: .timeline, migrations: .empty))

        // Act
        let latest = try await Self.latest(windows, scripted.room, try WindowRows(TimelineWindow.maximumRows))

        // Assert
        let shape = latest.items.map { row -> String in
            switch row.content {
            case .boundary(let boundary): "\(boundary)"
            case .gap: "gap"
            case .event: Self.position(row).map(String.init) ?? "?"
            }
        }
        let before: [String] = (10...19).map { String($0) }
        let after: [String] = (25...29).map { String($0) }
        let expected: [String] = ["visibilityLimit"] + before + ["visibilityLimit"] + after
        #expect(shape == expected)
        #expect(Set(latest.items.map(\.id)).count == latest.items.count)
    }

    /// The `/sync` answer of a room the client does not continue (`since` absent, as after its token was lost) that
    /// holds events `from` up to the head, not limited and without `prev_batch`: the spec's "no earlier events are
    /// available".
    private static func breakWithoutPrevBatch(_ server: ServerRoom, from: Int, epoch: Int64) throws -> SyncResponse {
        let edges = SyncTimelineEdges(limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(50), since: nil, epoch: epoch)
        let batch = try ServerOrderedBatch(
            room: server.room, events: try (from..<server.head).map { try server.event($0) }, arrival: .liveSync, edges: .sync(edges))
        return SyncResponse(batch: batch, edges: edges, indexes: Array(from..<server.head), nextBatch: server.head)
    }

    /// DC 9.9 "Ignored users": an ignored sender's stored events leave every window at read time and come back when
    /// the sender is unignored, with no row changed. The latest window holds the requested number of shown rows and
    /// stays at the continuous live end although the newest stored event is the ignored sender's, and the window
    /// before a cursor skips the hidden events.
    @Test func ignoredSenderEventsLeaveWindowsAndReturnWhenUnignored() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "ign", head: 10)
        server.otherSender = [3, 6, 9]
        let initial = try server.sync(since: nil, limit: 20, epoch: 1)
        let scripted = server
        _ = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            return try TimelineFixture.applySync(initial, &txn)
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: try fixture.schema.readers(), area: .timeline, migrations: .empty))
        let all = try WindowRows(TimelineWindow.maximumRows)

        // Act
        try await IgnoredUserRows.ignore(ServerRoom.other, writer: fixture.writer)
        let hidden = try await Self.latest(windows, scripted.room, all)
        let newestThree = try await Self.latest(windows, scripted.room, try WindowRows(3))
        let cursor = try #require(hidden.items.first { Self.position($0) == 5 }?.cursor)
        let before = try #require(Self.window(try await windows.window(room: scripted.room, .before(cursor, try WindowRows(2))).value))
        try await IgnoredUserRows.unignore(ServerRoom.other, writer: fixture.writer)
        let restored = try await Self.latest(windows, scripted.room, all)

        // Assert
        #expect(Self.events(hidden) == [0, 1, 2, 4, 5, 7, 8])
        #expect(hidden.liveEdge == .continuous)
        #expect(Self.events(newestThree) == [5, 7, 8])
        #expect(newestThree.liveEdge == .continuous)
        #expect(Self.events(before) == [2, 4])
        #expect(Self.events(restored) == Array(0...9))
        #expect(restored.liveEdge == .continuous)
    }

    /// DC 9.9 "Ignored users" in the windows that do not start at the live end: a window around an event (a permalink, a
    /// search hit) leaves out the ignored sender's stored events on both sides of the focus, and a window after a cursor
    /// (scrolling toward newer rows) skips them, each still holding the requested number of the other rows; once the
    /// sender is unignored the same requests show those events again.
    @Test func ignoredSenderEventsLeaveAroundAndAfterWindowsAndReturnWhenUnignored() async throws {
        // Arrange
        let fixture = try await TimelineFixture.make()
        var server = try ServerRoom(tag: "ifa", head: 10)
        server.otherSender = [3, 6]
        let initial = try server.sync(since: nil, limit: 20, epoch: 1)
        let scripted = server
        _ = try await fixture.write { txn throws(StoreFailure) in
            try TimelineFixture.createRoom(scripted.room, &txn)
            return try TimelineFixture.applySync(initial, &txn)
        }
        let windows = TimelineWindows(reader: RepositoryReader(readers: try fixture.schema.readers(), area: .timeline, migrations: .empty))
        let stored = try await Self.latest(windows, scripted.room, try WindowRows(TimelineWindow.maximumRows))
        let start = try #require(stored.items.first { Self.position($0) == 1 }?.cursor)
        let around = WindowRequest.around(try scripted.eventID(5), try WindowRows(4))
        let after = WindowRequest.after(start, try WindowRows(3))

        // Act
        try await IgnoredUserRows.ignore(ServerRoom.other, writer: fixture.writer)
        let hiddenAround = Self.window(try await windows.window(room: scripted.room, around).value)
        let hiddenAfter = Self.window(try await windows.window(room: scripted.room, after).value)
        try await IgnoredUserRows.unignore(ServerRoom.other, writer: fixture.writer)
        let restoredAround = Self.window(try await windows.window(room: scripted.room, around).value)
        let restoredAfter = Self.window(try await windows.window(room: scripted.room, after).value)

        // Assert
        #expect(hiddenAround.map(Self.events) == [2, 4, 5, 7])
        #expect(hiddenAfter.map(Self.events) == [2, 4, 5])
        #expect(restoredAround.map(Self.events) == [3, 4, 5, 6])
        #expect(restoredAfter.map(Self.events) == [2, 3, 4])
    }

    /// The latest window of a room.
    private static func latest(_ windows: TimelineWindows, _ room: RoomId, _ rows: WindowRows) async throws -> TimelineWindow {
        try #require(window(try await windows.window(room: room, .latest(rows)).value))
    }

    /// The window of a read, if any.
    private static func window(_ read: TimelineWindowRead) -> TimelineWindow? {
        switch read {
        case .window(let window): window
        case .focusNotPlaced: nil
        }
    }

    /// The server positions of a window's event rows.
    private static func events(_ window: TimelineWindow) -> [Int] {
        window.items.compactMap(position)
    }

    /// The server position of an event row (event IDs are `$<tag>e<i>`).
    private static func position(_ row: TimelineRow) -> Int? {
        guard case .event(let event) = row.content, let marker = event.id.rawValue.lastIndex(of: "e") else {
            return nil
        }
        return Int(event.id.rawValue[event.id.rawValue.index(after: marker)...])
    }

    /// The position of the event row right before `row`.
    private static func eventBefore(_ row: TimelineRow, in window: TimelineWindow) -> Int? {
        guard let index = window.items.firstIndex(of: row), index > 0 else {
            return nil
        }
        return position(window.items[index - 1])
    }

    /// Whether every row of `older` that `newer` still holds keeps its identity and relative order.
    private static func keepsIdentities(from older: TimelineWindow, to newer: TimelineWindow) -> Bool {
        let newerIDs = newer.items.map(\.id)
        let kept = older.items.map(\.id).filter(newerIDs.contains)
        let events = older.items.filter { if case .event = $0.content { true } else { false } }.map(\.id)
        return events.allSatisfy(newerIDs.contains) && kept == newerIDs.filter(kept.contains)
    }

    /// Whether no two adjacent event rows have server events missing between them.
    private static func showsNoHole(_ window: TimelineWindow) -> Bool {
        let positions = window.items.map(position)
        return zip(positions, positions.dropFirst()).allSatisfy { pair in
            guard let low = pair.0, let high = pair.1 else {
                return true
            }
            return high == low + 1
        }
    }
}
