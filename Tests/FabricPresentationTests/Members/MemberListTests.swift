import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The member list over a real account store (DC 9.3; backbone 5.5, STARTUP-09): partial data is labelled partial.
@MainActor
@Suite(.scratchDirectory)
struct MemberListTests {
    /// A room joined with lazily loaded members shows the members it has and labels the list partial with DC's
    /// reason, while a room joined with every member reads complete.
    @Test func partialMemberListIsLabelledPartial() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let lazy = try RoomId("!lazy:example.org")
        let full = try RoomId("!full:example.org")
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice], lazyMembers: .lazy)
        try await store.join(full, name: "Full", members: [PresentationStore.alice, PresentationStore.bob])
        let frames = TestFrames()

        // Act
        let lazyList = MemberListModel(room: lazy, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        let fullList = MemberListModel(room: full, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        await frames.run { lazyList.statistics.applications == 1 && fullList.statistics.applications == 1 }
        let lazyMembers = Self.labels(lazyList)
        let fullMembers = Self.labels(fullList)

        // Assert
        #expect(lazyList.coverage == .partial(.partialData))
        #expect(lazyMembers == [.named(UserText("Alice")), .named(UserText("Me"))])
        #expect(fullList.coverage == .complete)
        #expect(fullMembers == [.named(UserText("Alice")), .named(UserText("Bob")), .named(UserText("Me"))])
        await store.release()
    }

    /// Opening the list of a lazily loaded room asks for the room's whole member list exactly once, however many reads
    /// follow; the list of a complete room asks nothing (DC 9.3 "fetch on open", R169).
    @Test func openingAPartialMemberListLoadsAllMembers() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let lazy = try RoomId("!lazy:example.org")
        let full = try RoomId("!full:example.org")
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice], lazyMembers: .lazy)
        try await store.join(full, name: "Full", members: [PresentationStore.alice, PresentationStore.bob])
        let frames = TestFrames()
        let lazyLoading = RecordingMemberLoading()
        let fullLoading = RecordingMemberLoading()

        // Act
        let lazyList = MemberListModel(room: lazy, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: lazyLoading)
        let fullList = MemberListModel(room: full, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: fullLoading)
        await frames.run { lazyList.statistics.applications == 1 && fullList.statistics.applications == 1 }
        let lazyAsked = lazyList.wholeListRequest
        if case .asked = lazyAsked {
            await lazyLoading.untilRequests(1)
        }
        try await store.join(lazy, name: "Lazy", members: [PresentationStore.alice, PresentationStore.bob], lazyMembers: .lazy)
        await frames.run { lazyList.statistics.applications == 2 }

        // Assert
        #expect(lazyAsked == .asked)
        #expect(fullList.wholeListRequest == .notAsked)
        #expect(lazyList.coverage == .partial(.partialData))
        #expect(lazyLoading.rooms == [lazy])
        #expect(fullList.coverage == .complete)
        #expect(fullLoading.rooms.isEmpty)
        await store.release()
    }

    /// A room of 201 joined members (the user, Alice and 199 more), one invited and one asking to join: the list's page
    /// holds the first 200 joined in user order with more to come, the request to join apart from the page, and the
    /// invited and knocking counted in full though the page never reached them (DESIGN.md 3.13.5's Members tab counts
    /// everyone and leads with Asked to Join).
    @Test func memberListReadsRequestsToJoinAndCountsEveryGroupPastItsPage() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!big:example.org")
        let crowd = try (0..<199).map { try UserId("@m\(1_000 + $0):example.org") }
        let member = { (user: String, membership: String, index: Int) in
            #"{"event_id":"$big-extra\#(index)","type":"m.room.member","state_key":"\#(user)","sender":"\#(user)","origin_server_ts":1700000000000,"content":{"membership":"\#(membership)"}}"#
        }
        try await store.join(
            room, name: "Big", members: [PresentationStore.alice] + crowd,
            state: [member("@ivy:example.org", "invite", 0), member("@kim:example.org", "knock", 1)])
        let frames = TestFrames()

        // Act
        let list = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        await frames.run { list.statistics.applications == 1 }
        guard case .loaded(let output) = list.content else {
            Issue.record("the list did not load")
            await store.release()
            return
        }

        // Assert
        #expect(output.items.count == 200)
        #expect(output.items.allSatisfy { $0.membership == .join })
        #expect(output.more == .available)
        #expect(output.knocking.map(\.id) == [try UserId("@kim:example.org")])
        #expect(output.knocks == 1)
        #expect(output.invited == 1)
        #expect(output.present == .counted(202))
        await store.release()
    }

    /// A member the list leads with is read though the page of 200 ends before them: Zed, joined after 200 others in
    /// user order, is in the list's led members once it leads with him, and nowhere before.
    @Test func ledMembersAreReadWhereverThePageEnds() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!led:example.org")
        let zed = try UserId("@zed:example.org")
        let crowd = try (0..<199).map { try UserId("@m\(1_000 + $0):example.org") }
        try await store.join(room, name: "Led", members: [PresentationStore.alice] + crowd + [zed])
        let frames = TestFrames()
        let list = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        await frames.run { list.statistics.applications == 1 }
        let before = Self.output(list)

        // Act
        list.lead([zed])
        await frames.run { list.statistics.applications == 2 }
        let after = Self.output(list)

        // Assert
        #expect(before?.items.contains { $0.id == zed } == false)
        #expect(before?.leading.isEmpty == true)
        #expect(after?.leading.map(\.id) == [zed])
        #expect(after?.items.count == 200)
        #expect(after?.items.contains { $0.id == zed } == false)
        await store.release()
    }

    /// A match past the first page is found by name, word of the local part or prefix of the full address.
    @Test func findMatchesMembersPastTheFirstPageWithoutSearchingServerNames() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!filtered:example.org")
        let crowd = try (0..<206).map { try UserId("@crowd\($0):example.org") }
        let artist = try UserId("@zed.illustrator:art.example")
        let event =
            #"{"event_id":"$artist","type":"m.room.member","state_key":"@zed.illustrator:art.example","sender":"@zed.illustrator:art.example","origin_server_ts":1700000000000,"content":{"membership":"join","displayname":"Zoë Müller"}}"#
        try await store.join(room, name: "Filtered", members: crowd, state: [event])
        let frames = TestFrames()
        let list = MemberListModel(room: room, own: nil, reader: store.readers, feed: store.feed, scheduler: frames, loading: RecordingMemberLoading())
        await frames.run { list.statistics.applications == 1 }

        // Act
        var matches: [[UserId]?] = []
        for (index, query) in ["  mul ", "ZÖE", "Illust", "zed.illustrator:ar", "art.example"].enumerated() {
            list.find(query)
            await frames.run { list.statistics.applications == index + 2 }
            matches.append(Self.output(list)?.items.map(\.id))
        }
        list.find("")
        await frames.run { list.statistics.applications == 7 }

        // Assert
        #expect(matches == [[artist], [artist], [artist], [artist], []])
        #expect(Self.output(list)?.items.count == 200)
        await store.release()
    }

    /// A second character reuses only the same room in the same snapshot. A later commit replaces
    /// the matching rows, including a member who did not appear in the first search.
    @Test func memberFilterReusesOnlyAnUnchangedRoster() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        let room = try RoomId("!seen:example.org")
        let other = try RoomId("!other:example.org")
        let crowd = try (0..<320).map { try UserId("@person\($0):example.org") }
        let new = try UserId("@personnew:example.org")
        try await store.join(room, name: "Seen", members: crowd)
        try await store.join(other, name: "Other", members: [PresentationStore.alice])
        let definition = MemberListDefinition(own: PresentationStore.me)
        let initial = MemberListParameters(room: room, rows: PageRows(clamping: 10), filter: MemberFilter("per"))
        let next = MemberListParameters(room: room, rows: PageRows(clamping: 10), filter: MemberFilter("personnew"))
        let elsewhere = MemberListParameters(room: other, rows: PageRows(clamping: 10), filter: MemberFilter("person"))

        // Act
        let prior = try await store.readers.read { snapshot throws(StoreFailure) in
            let page = try definition.read(initial, in: snapshot)
            return definition.build(page, parameters: initial, prior: .nothingShown)
        }.value
        let reads = try await store.readers.read { snapshot throws(StoreFailure) in
            let start = snapshot.statementSteps
            let reused = try definition.read(next, prior: .shown(prior), in: snapshot)
            let middle = snapshot.statementSteps
            let fresh = try definition.read(next, in: snapshot)
            let end = snapshot.statementSteps
            let otherRoom = try definition.read(elsewhere, prior: .shown(prior), in: snapshot)
            return (reused.members, fresh.members, otherRoom.members, middle - start, end - middle)
        }.value
        try await store.join(room, name: "Seen", members: crowd + [new])
        let after = try await store.readers.read { snapshot throws(StoreFailure) in
            try definition.read(next, prior: .shown(prior), in: snapshot).members
        }.value
        await store.release()

        // Assert
        #expect(reads.0 == reads.1)
        #expect(reads.0.isEmpty)
        #expect(reads.2.isEmpty)
        #expect(reads.3 * 4 < reads.4)
        #expect(after.map(\.id) == [new])
    }

    /// The list's output, once loaded.
    static func output(_ list: MemberListModel) -> MemberListOutput? {
        guard case .loaded(let output) = list.content else {
            return nil
        }
        return output
    }

    /// The labels a list shows, in its order.
    static func labels(_ list: MemberListModel) -> [SenderLabel] {
        guard case .loaded(let output) = list.content else {
            return []
        }
        return output.items.map(\.label)
    }
}

/// Records each whole-list request a member list makes, so a test can wait for the n-th.
final class RecordingMemberLoading: MemberListLoading {
    /// The rooms asked for, in order.
    private let asked = Mutex<[RoomId]>([])
    /// Counts the requests for waiters.
    private let calls = CountWaiters()

    /// The rooms asked for so far.
    var rooms: [RoomId] {
        asked.withLock { $0 }
    }

    /// Records `room`.
    func loadAllMembers(of room: RoomId) async {
        asked.withLock { $0.append(room) }
        calls.increment()
    }

    /// Returns once `count` requests were made.
    func untilRequests(_ count: Int) async {
        _ = await calls.wait(atLeast: count)
    }
}
