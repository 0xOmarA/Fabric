import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// What a focused window reports and when it asks again (DC 7.5, 9.9; ES 1.3.7, 1.8.5): the model's `focus` state
/// takes DC's answer for the event it is focused on (placed, not found, forbidden, unavailable, waiting for the owner),
/// ignores an answer for an anchor it left, asks again once when connectivity returns and at Try Again, and once when
/// this process owns the account after another process did; a link to an edit centres the original; a jump to date
/// asks `focusDate` for the start of the day and centres the message DC names; a thread with no stored order asks DC
/// to start it. DC is a stand-in that answers when the test says so, over a real account store.
@MainActor
@Suite(.scratchDirectory)
struct FocusOutcomeTests {
    /// The room.
    static let room = try! RoomId("!outcome:example.org")
    /// Midnight UTC of 15 November 2023, in milliseconds.
    static let day: Int64 = 1_700_006_400_000

    /// DC answers that the focused message is not found: the state goes from placing to not found for that message.
    @Test func focusOnUnknownEventReportsNotFound() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        let whileAsking = scene.model.focus

        // Act
        scene.pagination.answerOldest(with: .focused(.notFound))
        await untilObserved { scene.model.focus != .placing(old) }

        // Assert
        #expect(whileAsking == .placing(old))
        #expect(scene.model.focus == .notFound(old))
        #expect(scene.pagination.demands == [.focus(Self.room, old)])
        await scene.store.release()
    }

    /// DC answers that the server refused the message: the state says forbidden.
    @Test func focusOnForbiddenEventReportsForbidden() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)

        // Act
        scene.pagination.answerOldest(with: .focused(.forbidden))
        await untilObserved { scene.model.focus != .placing(old) }

        // Assert
        #expect(scene.model.focus == .forbidden(old))
        await scene.store.release()
    }

    /// An unavailable answer is asked again once when the stream leaves `offline`, not a second time when it leaves it
    /// again, and once more at Try Again.
    @Test func transientFocusFailureIsAskedAgainOnceWhenConnectivityReturnsAndOnRetry() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focused(.unavailable(.connectivity)))
        await untilObserved { scene.model.focus == .unavailable(old, .connectivity) }

        // Act
        await scene.connectivityReturns()
        await scene.frames.run { scene.model.statistics.applications == 3 }
        await scene.pagination.untilAsked(2)
        scene.pagination.answerOldest(with: .focused(.unavailable(.connectivity)))
        await untilObserved { scene.model.focus == .unavailable(old, .connectivity) }
        await scene.connectivityReturns()
        let askedAfterSecondReturn = scene.pagination.demands.count
        let readAfterSecondReturn = scene.frames.hasRequests
        scene.model.retryFocus()
        await scene.frames.run { scene.model.statistics.applications == 4 }
        await scene.pagination.untilAsked(3)

        // Assert
        #expect(askedAfterSecondReturn == 2)
        #expect(!readAfterSecondReturn)
        #expect(scene.pagination.demands == Array(repeating: .focus(Self.room, old), count: 3))
        #expect(scene.model.focus == .placing(old))
        await scene.store.release()
    }

    /// The window moved from `$a` to `$b` while DC answered for `$a` with a placement elsewhere: that answer is ignored,
    /// so the window stays on `$b` and takes `$b`'s answer.
    @Test func staleFocusResultForAPreviousAnchorIsIgnored() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let first = try EventId("$a")
        let second = try EventId("$b")
        let elsewhere = try EventId("$elsewhere")
        scene.model.focus(on: first)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        scene.model.focus(on: second)
        await scene.frames.run { scene.model.statistics.applications == 3 }
        await scene.pagination.untilAsked(2)

        // Act
        scene.pagination.answerOldest(with: .focused(.placed(FocusPlacement(event: elsewhere, sequence: try SequenceID(1), role: .island))))
        scene.pagination.answerOldest(with: .focused(.notFound))
        await untilObserved { scene.model.focus == .notFound(second) || scene.model.focus == .placed(elsewhere) }

        // Assert
        #expect(scene.model.focus == .notFound(second))
        #expect(scene.model.anchor == .around(second))
        await scene.store.release()
    }

    /// A link to a stored edit opens the window on the original, which shows the edit's text: the anchor and the placed
    /// event are the original's, and DC is not asked, since the store has both.
    @Test func focusOnStoredEditCentresOnItsOriginal() async throws {
        // Arrange
        let scene = try await FocusScene.make(extra: [
            TestMessage("$orig", in: Self.room, body: "lunch at noon", at: Self.day + 1_000),
            TestMessage.edit("$edit", of: "$orig", in: Self.room, body: "lunch at one", at: Self.day + 2_000),
        ])
        let original = try EventId("$orig")
        let edit = try EventId("$edit")

        // Act
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.focus != .placing(edit) }
        if scene.model.focus == .placed(original) {
            await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(original) }
        }

        // Assert
        #expect(scene.model.focus == .placed(original))
        #expect(scene.text(of: original) == RichContent.document(plainBody: "lunch at one"))
        #expect(scene.pagination.demands.isEmpty)
        await scene.store.release()
    }

    /// An encrypted edit nothing decrypted names its original in its cleartext `m.relates_to`: the link still opens the
    /// window on the original.
    @Test func focusOnEncryptedEditResolvesThroughCleartextRelation() async throws {
        // Arrange
        let sealed = TestMessage(
            "$sealed-edit", in: Self.room, from: PresentationStore.alice, type: "m.room.encrypted", extra: "",
            content: #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"AwgAEnAc","device_id":"PEER","sender_key":"c2VuZGVy","session_id":"c2Vzc2lvbg","m.relates_to":{"rel_type":"m.replace","event_id":"$orig"}}"#,
            at: Self.day + 2_000)
        let scene = try await FocusScene.make(extra: [TestMessage("$orig", in: Self.room, body: "lunch at noon", at: Self.day + 1_000), sealed])
        let original = try EventId("$orig")
        let edit = try EventId("$sealed-edit")

        // Act
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.focus != .placing(edit) }

        // Assert
        #expect(scene.model.focus == .placed(original))
        #expect(scene.model.anchor == .around(original))
        #expect(scene.pagination.demands.isEmpty)
        await scene.store.release()
    }

    /// DC answers a focus on an unstored edit with the placement of its original in an island: the window re-anchors on
    /// the original and shows the island.
    @Test func focusOnAnEditDCPlacesElsewhereReanchorsOnTheOriginal() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let edit = try EventId("$far-edit")
        let original = try EventId("$old")
        scene.model.focus(on: edit)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")

        // Act
        scene.pagination.answerOldest(with: .focused(.placed(FocusPlacement(event: original, sequence: try SequenceID(1), role: .island))))
        await untilObserved { scene.model.focus != .placing(edit) }
        if scene.model.anchor == .around(original) {
            await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(original) }
        }

        // Assert
        #expect(scene.model.focus == .placed(original))
        #expect(FocusScene.events(in: scene.model.rows) == [try EventId("$before"), original, try EventId("$after")])
        #expect(scene.pagination.demands == [.focus(Self.room, edit)])
        await scene.store.release()
    }

    /// Another process owns the account: the focus waits, shown as waiting, without asking again at commits, and asks
    /// exactly once more when this process owns the account.
    @Test func focusWhileAnotherProcessOwnsWaitsThenAsksOnceWhenOwned() async throws {
        // Arrange
        let scene = try await FocusScene.make()
        let old = try EventId("$old")
        scene.model.focus(on: old)
        await scene.frames.run { scene.model.statistics.applications == 2 }
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focused(.unavailable(.ownershipLost)))
        await untilObserved { scene.model.focus != .placing(old) }
        let waiting = scene.model.focus
        try #require(waiting == .waitingForOwner(old))
        await scene.pagination.untilWaitingForOwner(1)
        try await scene.store.sync([TestMessage("$newer", in: Self.room, body: "still newer", at: Self.day + 10_000)])
        await scene.frames.run { scene.model.statistics.applications == 3 }
        let askedBeforeOwner = scene.pagination.demands.count

        // Act
        scene.pagination.grantOwnership()
        await scene.frames.run { scene.model.statistics.applications == 4 }
        await scene.pagination.untilAsked(2)

        // Assert
        #expect(askedBeforeOwner == 1)
        #expect(scene.pagination.demands == [.focus(Self.room, old), .focus(Self.room, old)])
        #expect(scene.model.focus == .placing(old))
        await scene.store.release()
    }

    /// A jump to 15 November asks for its start forward; DC names a message of an island, and the window shows the rows
    /// around it.
    @Test func focusAtDateShowsTheRowsAroundTheResolvedMessage() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        try await scene.store.island(FocusScene.islandMessages, in: Self.room, focus: "$old", start: "t-start", end: "t-end")
        let old = try EventId("$old")
        let noon = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000) + 43_200)
        let landing = DateFocus(
            placement: FocusPlacement(event: old, sequence: try SequenceID(1), role: .island), timestamp: ServerInstant(milliseconds: Self.day + 2_000),
            asked: ServerInstant(milliseconds: Self.day))

        // Act
        scene.model.focus(at: noon, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.centred(landing)))
        await scene.frames.run { FocusScene.events(in: scene.model.rows).contains(old) }

        // Assert
        #expect(scene.pagination.demands == [.focusDate(Self.room, ServerInstant(milliseconds: Self.day), .forward)])
        #expect(scene.model.dateJump == .landed(old))
        #expect(scene.model.anchor == .around(old))
        #expect(FocusScene.events(in: scene.model.rows) == [try EventId("$before"), old, try EventId("$after")])
        await scene.store.release()
    }

    /// No message lies after the day: the state says so for the day, and the window stays where it was.
    @Test func focusAtDateWithNoMessageAfterShowsNoEventState() async throws {
        // Arrange
        let scene = try await FocusScene.make(versions: ["v1.6"])
        let day = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000))

        // Act
        scene.model.focus(at: day, direction: .forward)
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .focusedDate(.noEventInDirection))
        await untilObserved { scene.model.dateJump != .resolving(day) }

        // Assert
        #expect(scene.model.dateJump == .noEventInDirection(day))
        #expect(scene.model.anchor == .liveEnd)
        await scene.store.release()
    }

    /// A server advertising only v1.5 and a guest's account are not offered jump to date: nothing is asked.
    @Test func focusAtDateIsNotOfferedBelowV16OrToAGuest() async throws {
        // Arrange
        let oldServer = try await FocusScene.make(versions: ["v1.5"])
        let guest = try await FocusScene.make(versions: ["v1.19"], access: .guest)
        let day = Date(timeIntervalSince1970: TimeInterval(Self.day / 1_000))

        // Act
        oldServer.model.focus(at: day, direction: .forward)
        guest.model.focus(at: day, direction: .forward)

        // Assert
        #expect(oldServer.model.dateJump == .notOffered)
        #expect(guest.model.dateJump == .notOffered)
        #expect(oldServer.pagination.demands.isEmpty)
        #expect(guest.pagination.demands.isEmpty)
        await oldServer.store.release()
        await guest.store.release()
    }

    /// A thread opened from the thread list has no stored order, so its view reads no row and no gap: the model asks DC
    /// to start the thread, with no action beyond opening it.
    @Test func threadOpenedFromTheListAsksForItsRepliesWithoutAGapRow() async throws {
        // Arrange
        let root = try EventId("$new")
        let scene = try await FocusScene.make()

        let thread = TimelineModel(context: scene.context, room: Self.room, thread: .thread(root: root))
        let listening = thread.runningTasks

        // Act
        await scene.frames.run { thread.statistics.applications == 1 }
        let asking = thread.runningTasks
        if asking > listening {
            await scene.pagination.untilAsked(1)
        }

        // Assert
        #expect(thread.rows.isEmpty)
        #expect(asking == listening + 1)
        #expect(scene.pagination.demands == [.threadStart(Self.room, root: root, targetReplies: try VisibleItemTarget(TimelineModel.pageTarget))])
        await scene.store.release()
    }

    /// Starting the thread answered that another process owns the account: the model asks once more when this process
    /// owns it.
    @Test func threadStartWaitingForTheOwnerAsksAgainOnceOwned() async throws {
        // Arrange
        let root = try EventId("$new")
        let scene = try await FocusScene.make()
        let thread = TimelineModel(context: scene.context, room: Self.room, thread: .thread(root: root))
        await scene.frames.run { thread.statistics.applications == 1 }
        await scene.pagination.untilAsked(1)
        scene.pagination.answerOldest(with: .threadNotStarted(.ownershipLost))
        await scene.pagination.untilWaitingForOwner(1)
        let waitingTasks = thread.runningTasks

        // Act
        scene.pagination.grantOwnership()
        await scene.frames.run { thread.statistics.applications == 2 }
        let askingTasks = thread.runningTasks
        if askingTasks >= waitingTasks {
            await scene.pagination.untilAsked(2)
        }

        // Assert
        #expect(askingTasks == waitingTasks)
        #expect(scene.pagination.demands.count == 2)
        await scene.store.release()
    }
}

/// A store holding the room's newest message below a gap, a timeline model of its main timeline, and the stand-ins
/// it asks.
@MainActor
private struct FocusScene {
    /// The store.
    let store: PresentationStore
    /// The frames.
    let frames: TestFrames
    /// DC's stand-in.
    let pagination: FocusPagination
    /// The freshness reports.
    let board: FreshnessBoard
    /// The context of the model.
    let context: TimelineContext
    /// The model of the room's main timeline.
    let model: TimelineModel

    /// A scene whose store also holds `extra` in main, on a server advertising `versions`, for an account of `access`.
    static func make(extra: [TestMessage] = [], versions: [String] = [], access: AccountAccess = .member) async throws -> FocusScene {
        let store = try await PresentationStore.make()
        try await store.join(FocusOutcomeTests.room, name: "Outcome", members: [PresentationStore.alice])
        try await store.syncLimited(
            extra + [TestMessage("$new", in: FocusOutcomeTests.room, body: "newest", at: FocusOutcomeTests.day + 9_000)], prevBatch: "t-main")
        let frames = TestFrames()
        let pagination = FocusPagination()
        let board = FreshnessBoard()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        let known: Knowledge<SupportedVersions> = versions.isEmpty ? .unknown(.notYetLoaded) : .known(SupportedVersions(versions: versions))
        let context = TimelineContext(
            account: PresentationStore.account, ownUser: PresentationStore.me, reader: store.readers, feed: store.feed, scheduler: frames,
            pagination: pagination, events: RecordingFetches(), echoes: NoEchoes(), freshness: board, warm: WarmTimelines(),
            formatter: TimeFormatter(calendar: calendar, locale: Locale(identifier: "en_US_POSIX")),
            capabilities: LiveCapabilities(AccountCapabilities(access: access, versions: known)))
        let model = TimelineModel(context: context, room: FocusOutcomeTests.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        return FocusScene(store: store, frames: frames, pagination: pagination, board: board, context: context, model: model)
    }

    /// The stream goes `offline` and back to `live`, each change taken by the model.
    func connectivityReturns() async {
        board.report(.offline, for: PresentationStore.account)
        await untilObserved { model.freshness == .offline }
        board.report(.live, for: PresentationStore.account)
        await untilObserved { model.freshness == .live }
    }

    /// The document of `event`'s message row.
    func text(of event: EventId) -> RichDocument? {
        guard case .message(let message)? = model.rows.first(where: { $0.id == .item(.event(event)) })?.content else {
            return nil
        }
        return message.document
    }

    /// An island around `$old`, oldest first.
    static let islandMessages = [
        TestMessage("$before", in: FocusOutcomeTests.room, body: "before", at: FocusOutcomeTests.day + 1_000),
        TestMessage("$old", in: FocusOutcomeTests.room, body: "older", at: FocusOutcomeTests.day + 2_000),
        TestMessage("$after", in: FocusOutcomeTests.room, body: "after", at: FocusOutcomeTests.day + 3_000),
    ]

    /// The events of `rows`, in order.
    static func events(in rows: [TimelineItem]) -> [EventId] {
        rows.compactMap { row -> EventId? in if case .item(.event(let event)) = row.id { event } else { nil } }
    }
}

/// DC's stand-in: records every demand and answers each, oldest first, when the test says so; ownership is granted by
/// the test as well. Every wait is woken by the change it waits for.
private final class FocusPagination: PaginationRequesting {
    /// The demands, the requests and ownership waits pending, and the tests waiting.
    private let state = Mutex(FocusPaginationState())

    /// A stand-in with nothing asked.
    init() {}

    /// The demands received, in order.
    var demands: [PaginationDemand] {
        state.withLock { $0.demands }
    }

    /// Records `demand` and waits for its answer.
    func paginate(_ demand: PaginationDemand) async -> PaginationResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<PaginationResult, Never>) in
            let ready = state.withLock { state in
                state.demands.append(demand)
                state.answers.append(continuation)
                return state.readyWatchers()
            }
            ready.forEach { $0.resume() }
        }
    }

    /// Waits until the test grants ownership.
    func untilOwned() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state in
                state.ownerWaits.append(continuation)
                return state.readyWatchers()
            }
            ready.forEach { $0.resume() }
        }
    }

    /// Answers the oldest pending demand with `result`.
    func answerOldest(with result: PaginationResult) {
        let pending = state.withLock { state -> CheckedContinuation<PaginationResult, Never>? in
            state.answers.isEmpty ? nil : state.answers.removeFirst()
        }
        pending?.resume(returning: result)
    }

    /// Ends every wait for ownership.
    func grantOwnership() {
        let waits = state.withLock { state in
            defer { state.ownerWaits.removeAll() }
            return state.ownerWaits
        }
        waits.forEach { $0.resume() }
    }

    /// Suspends until `count` demands were received.
    func untilAsked(_ count: Int) async {
        await until { $0.demands.count >= count }
    }

    /// Suspends until `count` ownership waits are pending.
    func untilWaitingForOwner(_ count: Int) async {
        await until { $0.ownerWaits.count >= count }
    }

    /// Suspends until `condition` holds of the state.
    private func until(_ condition: @escaping @Sendable (FocusPaginationState) -> Bool) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard !condition(state) else {
                    return true
                }
                state.watchers.append(FocusWatcher(condition: condition, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }
}

/// The stand-in's state.
private struct FocusPaginationState {
    /// The demands received.
    var demands: [PaginationDemand] = []
    /// The demands waiting for an answer, oldest first.
    var answers: [CheckedContinuation<PaginationResult, Never>] = []
    /// The waits for ownership.
    var ownerWaits: [CheckedContinuation<Void, Never>] = []
    /// The tests waiting for a condition.
    var watchers: [FocusWatcher] = []

    /// Removes and returns the waiting tests whose condition holds now.
    mutating func readyWatchers() -> [CheckedContinuation<Void, Never>] {
        let snapshot = self
        let ready = watchers.filter { $0.condition(snapshot) }
        watchers.removeAll { $0.condition(snapshot) }
        return ready.map(\.continuation)
    }
}

/// A test waiting for a condition of the stand-in's state.
private struct FocusWatcher {
    /// The condition.
    let condition: @Sendable (FocusPaginationState) -> Bool
    /// The waiting test.
    let continuation: CheckedContinuation<Void, Never>
}
