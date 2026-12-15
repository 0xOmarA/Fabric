import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricSync
import FabricTestTime
import Synchronization
import Testing

/// The preview pane of a room the user has not joined (ES 1.8.1, `room_previews.md`): the summary first, then the
/// peek of a world-readable room, then the room followed through `GET /events` from each answer's `end` token, with
/// the newest open the only one that shows (Law 19).
@MainActor
@Suite
struct RoomPreviewModelTests {
    /// The first room previewed.
    private static let first = try! RoomId("!first:example.org")
    /// The second room previewed.
    private static let second = try! RoomId("!second:example.org")

    /// The exact listing supplies the header immediately. A slow summary cannot hold up history or restart its poll.
    @Test func directoryHistoryRunsAlongsideTheSummary() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let listing = PreviewSamples.summary(Self.first, worldReadable: true)
        let refreshed = PreviewSamples.summary(Self.first, worldReadable: true, membership: .invited)
        previews.answer(.room(Self.first), summary: .success(refreshed), held: true)
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [], listed: listing)
        let immediate = model.state
        await previews.untilHeld()
        defer { previews.release() }
        try #require(immediate.label == "peeking")
        await previews.untilPolled(1)
        let before = model.state.peek
        previews.release()
        await untilObserved {
            guard case .showing(let current) = model.state else { return false }
            return current.summary == refreshed && model.state.peek != nil
        }
        let shown = model.state
        model.close()
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(before?.end == "t1")
        guard case .showing(let final) = shown else {
            Issue.record("The listing disappeared")
            return
        }
        #expect(final.summary == refreshed)
        #expect(final.action == .acceptInvite)
        #expect(previews.peekedRooms == [Self.first])
        #expect(previews.polls.count == 1)
    }

    /// When visibility changes, stop a poll started on the strength of the listing and remove its events.
    @Test func refreshedVisibilityStopsThePeek() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let listing = PreviewSamples.summary(Self.first, worldReadable: true)
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: false)), held: true)
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [], listed: listing)
        await previews.untilHeld()
        defer { previews.release() }
        try #require(model.state.label == "peeking" || model.state.label == "peeked")
        await previews.untilPolled(1)
        let before = model.state.peek
        previews.release()
        await untilObserved { model.state.label == "notPeekable" }
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(before?.end == "t1")
        #expect(model.state.peek == nil)
        #expect(previews.polls.count == 1)
    }

    /// An unrelated directory entry cannot supply facts or authorize a preview when a summary fails.
    @Test func aDifferentListingNeverSuppliesThePreview() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let listing = PreviewSamples.summary(Self.second, worldReadable: true)
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [], listed: listing)
        let immediate = model.state.label
        await untilChanged({ model.state.label }, from: "loading")

        // Assert
        #expect(immediate == "loading")
        #expect(model.state.label == "failed(notFound)")
        #expect(previews.peekedRooms.isEmpty)
    }

    /// A failed peek can finish and be retried before the summary ever arrives.
    @Test func retryingHistoryDoesNotInvalidateThePendingSummary() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let listing = PreviewSamples.summary(Self.first, worldReadable: true)
        let updated = PreviewSamples.summary(Self.first, worldReadable: true, membership: .joined)
        previews.answer(.room(Self.first), summary: .success(updated), held: true)
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        let message = PreviewSamples.message("$late", body: "Here now")

        // Act
        model.open(.room(Self.first), via: [], listed: listing)
        await previews.untilHeld()
        await untilChanged({ model.state.label }, from: "peeking")
        let initial = model.state.label
        previews.answerPeek(Self.first, .success(RoomPeek(events: [message], state: [], end: nil)))
        model.retry()
        model.retry()
        await untilObserved { model.state.peek != nil }
        previews.release()
        await untilObserved {
            guard case .showing(let current) = model.state else { return false }
            return current.action == .alreadyJoined
        }

        // Assert
        #expect(initial == "peekFailed(notFound)")
        #expect(model.state.peek?.events == [message])
        #expect(previews.peekedRooms == [Self.first, Self.first])
        #expect(model.discardedResults == 0)
    }

    /// Updating details in place must not drop a message or repeat the live poll.
    @Test func retryingTheSummaryKeepsThePollAndItsMessages() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let listing = PreviewSamples.summary(Self.first, worldReadable: true)
        let updated = PreviewSamples.summary(Self.first, worldReadable: true, membership: .invited)
        let message = PreviewSamples.message("$latest", body: "Hello!")
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "one")))
        previews.answerPolls(Self.first, [.success(RoomPeek(events: [message], state: [], end: "two"))])
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [], listed: listing)
        await previews.untilPolled(2)
        await untilObserved {
            guard case .showing(let current) = model.state else { return false }
            return current.summaryFailure == .notFound
        }
        previews.answer(.room(Self.first), summary: .success(updated))
        model.retry()
        model.retry()
        await untilObserved {
            guard case .showing(let current) = model.state else { return false }
            return current.summaryFailure == nil && current.summary == updated
        }
        let peek = model.state.peek
        model.close()
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(peek?.events == [message])
        #expect(previews.peekedRooms == [Self.first])
        #expect(previews.polls == [PeekPoll(room: Self.first, token: "one"), PeekPoll(room: Self.first, token: "two")])
    }

    /// A world-readable room shows its summary at once and its peek when the peek arrives, with the join action its
    /// rule gives.
    @Test func worldReadableRoomShowsItsSummaryThenItsPeek() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [])
        await untilChanged({ model.state.label }, from: "idle")
        await untilChanged({ model.state.label }, from: "loading")
        await untilChanged({ model.state.label }, from: "peeking")

        // Assert
        #expect(model.state.label == "peeked")
        guard case .showing(let preview) = model.state else {
            Issue.record("the pane shows \(model.state.label)")
            return
        }
        #expect(preview.summary.id == Self.first)
        #expect(preview.action == .join)
        #expect(previews.peekedRooms == [Self.first])
    }

    /// A summary still on its way is a task of the census the model is given, so a composition on a manual clock, whose
    /// activity that census tracks, waits for its answer instead of resting before it (UNSTABLE-9: the room preview of
    /// an invite-only room came to rest without its caption on loaded runs, the summary's request on the wire and no
    /// tracked task waiting for it). Once answered the census is back where it started. Fails if the model's reads
    /// count in a census of their own.
    @Test func aSummaryOnItsWayCountsInTheCensusTheModelIsGiven() async throws {
        // Arrange
        let time = ManualTimeSource()
        let census = ResourceCensus(activity: time.activity)
        let live = CensusMeasure.live(CensusName("tasks.modelTasks"))
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: false)), held: true)
        let model = RoomPreviewModel(source: previews, time: time.timeSource, census: census)
        let before = census.snapshot()[live]

        // Act
        model.open(.room(Self.first), via: [])
        await previews.untilHeld()
        let reading = census.snapshot()[live]
        previews.release()
        await untilChanged({ model.state.label }, from: "loading")
        await time.settle()
        let after = census.snapshot()[live]

        // Assert
        #expect(reading == before + 1, "\(before) before, \(reading) while the summary was held")
        #expect(after == before, "\(after) after the answer")
        #expect(model.state.label == "notPeekable", "\(model.state.label)")
    }

    /// A room that is not world-readable is never peeked: its summary stays alone.
    @Test func notWorldReadableRoomIsNotPeeked() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: false, joinRule: .invite)))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [])
        await untilChanged({ model.state.label }, from: "loading")

        // Assert
        #expect(model.state.label == "notPeekable")
        #expect(previews.peekedRooms.isEmpty)
        guard case .showing(let preview) = model.state else {
            Issue.record("the pane shows \(model.state.label)")
            return
        }
        #expect(preview.action == .needsInvitation)
    }

    /// A peek the server refuses keeps the summary and says why, instead of an empty list of events.
    @Test func refusedPeekKeepsTheSummaryAndNamesTheReason() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .failure(.rejected(.forbidden, status: 403)))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [])
        await untilChanged({ model.state.label }, from: "loading")
        await untilChanged({ model.state.label }, from: "peeking")

        // Assert
        #expect(model.state.label == "peekFailed(notAllowed)")
    }

    /// Each kind of failure of the summary is told apart: unknown, refused, unreachable and anything else.
    @Test func summaryFailuresAreTypedByKind() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let failures: [NetworkFailure] = [
            .rejected(.notFound, status: 404), .rejected(.forbidden, status: 403), .rejected(.tooLarge, status: 413),
            .serverUnavailable(status: 502), .connectivity(.dns),
        ]
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        var labels: [String] = []

        // Act
        for failure in failures {
            previews.answer(.room(Self.first), summary: .failure(failure))
            model.open(.room(Self.first), via: [])
            await untilChanged({ model.state.label }, from: labels.last ?? "idle")
            await untilChanged({ model.state.label }, from: "loading")
            labels.append(model.state.label)
        }

        // Assert
        #expect(labels == ["failed(notFound)", "failed(notAllowed)", "failed(refused)", "failed(unavailable)", "failed(unavailable)"])
    }

    /// Opening a second room while the first one's summary is still on its way shows the second; when the first
    /// answer arrives it is counted and dropped, and the pane keeps the second room.
    @Test func olderOpenNeverReplacesTheNewerOne() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: false)), held: true)
        previews.answer(.room(Self.second), summary: .success(PreviewSamples.summary(Self.second, worldReadable: false)))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        model.open(.room(Self.first), via: [])
        await previews.untilHeld()

        // Act
        model.open(.room(Self.second), via: [])
        await untilChanged({ model.state.label }, from: "loading")
        previews.release()
        await untilChanged({ model.discardedResults }, from: 0)

        // Assert
        #expect(model.discardedResults == 1)
        guard case .showing(let preview) = model.state else {
            Issue.record("the pane shows \(model.state.label)")
            return
        }
        #expect(preview.summary.id == Self.second)
    }

    /// Closing the pane makes an answer still on its way stale: it is dropped and the pane stays idle.
    @Test func closingDropsTheAnswerStillOnItsWay() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: false)), held: true)
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        model.open(.room(Self.first), via: [])
        await previews.untilHeld()

        // Act
        model.close()
        previews.release()
        await untilChanged({ model.discardedResults }, from: 0)

        // Assert
        #expect(model.state.label == "idle")
    }

    /// What the user can do follows the join rule and the user's own membership: a membership that decides wins over
    /// the rule, an absent rule is a public room, and a restricted room names the rooms that let people in.
    @Test func joinActionFollowsMembershipThenJoinRule() {
        // Arrange
        let room = Self.first
        let allowed = [Self.second]
        let cases: [PreviewActionCase] = [
            PreviewActionCase(rule: nil, membership: nil, expected: .join), PreviewActionCase(rule: .public, membership: .left, expected: .join),
            PreviewActionCase(rule: .knock, membership: nil, expected: .knock),
            PreviewActionCase(rule: .knockRestricted, membership: nil, expected: .joinRestrictedOrKnock(allowedRooms: allowed)),
            PreviewActionCase(rule: .restricted, membership: nil, expected: .joinRestricted(allowedRooms: allowed)),
            PreviewActionCase(rule: .invite, membership: nil, expected: .needsInvitation), PreviewActionCase(rule: .private, membership: nil, expected: .needsInvitation),
            PreviewActionCase(rule: .unknown("future"), membership: nil, expected: .needsInvitation),
            PreviewActionCase(rule: .invite, membership: .invited, expected: .acceptInvite), PreviewActionCase(rule: .public, membership: .joined, expected: .alreadyJoined),
            PreviewActionCase(rule: .public, membership: .banned, expected: .banned), PreviewActionCase(rule: .invite, membership: .knocked, expected: .needsInvitation),
        ]

        // Act
        let actions = cases.map {
            UnjoinedRoomPreview(
                summary: PreviewSamples.summary(room, worldReadable: false, joinRule: $0.rule, membership: $0.membership, allowed: allowed), content: .notPeekable
            ).action
        }

        // Assert
        #expect(actions == cases.map(\.expected))
    }
}

extension RoomPreviewModelTests {
    /// A `knock_restricted` room offers both of its ways in, the restricted join and the knock, and keeps the rooms
    /// whose members may join, so the bar can tell a member of one of them from anyone else (`_index.md` "Join rules":
    /// "joined as though it was `restricted` *or* `knock`").
    @Test func knockRestrictedOffersRestrictedJoinAndKnock() {
        // Arrange
        let allowed = [Self.second, try! RoomId("!space:example.org")]
        let summary = PreviewSamples.summary(Self.first, worldReadable: false, joinRule: .knockRestricted, allowed: allowed)

        // Act
        let action = UnjoinedRoomPreview(summary: summary, content: .notPeekable).action

        // Assert
        #expect(action == .joinRestrictedOrKnock(allowedRooms: allowed))
    }

    /// A shown peek is followed through `GET /events`: the first poll asks from the peek's `end`, the next from the
    /// `end` of the first answer, and the events that arrive are appended below the peeked ones.
    @Test func peekedPreviewFollowsWithTheEndToken() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let first = PreviewSamples.message("$one", body: "one")
        let second = PreviewSamples.message("$two", body: "two")
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [first], state: [], end: "t1")))
        previews.answerPolls(Self.first, [.success(RoomPeek(events: [second], state: [], end: "t2"))])
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [])
        await previews.untilPolled(2)

        // Assert
        #expect(previews.polls == [PeekPoll(room: Self.first, token: "t1"), PeekPoll(room: Self.first, token: "t2")])
        #expect(model.state.peek?.events == [first, second])
        #expect(model.state.peek?.end == "t2")
    }

    /// An empty answer without an `end` is polled again from the same token, since the stream did not move; an answer
    /// that carried events without one leaves nothing to go on from, so the following ends there.
    @Test func answerWithoutATokenPollsAgainOnlyWhenItWasEmpty() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let first = PreviewSamples.message("$one", body: "one")
        let second = PreviewSamples.message("$two", body: "two")
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [first], state: [], end: "t1")))
        previews.answerPolls(Self.first, [.success(RoomPeek(events: [], state: [], end: nil)), .success(RoomPeek(events: [second], state: [], end: nil))])
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [])
        await previews.untilPolled(2)
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(previews.polls.map(\.token) == ["t1", "t1"])
        #expect(model.state.peek?.events == [first, second])
        #expect(model.runningTasks == 0)
    }

    /// Closing the pane stops the following: the poll on its way is cancelled and none follows it.
    @Test func closingStopsFollowing() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        model.open(.room(Self.first), via: [])
        await previews.untilPolled(1)

        // Act
        model.close()
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(model.runningTasks == 0)
        #expect(previews.polls == [PeekPoll(room: Self.first, token: "t1")])
        #expect(previews.cancelledPolls == 1)
        #expect(model.state.label == "idle")
    }

    /// `runningTasks` tells its observers when a following starts and when it returns, so a driver without a view (the
    /// preview capability test) waits for the following to end on the model's own signal instead of polling a clock.
    @Test func runningTasksTellsObserversWhenTheFollowingStartsAndEnds() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        let started = ObservedChanges()
        let ended = ObservedChanges()

        // Act
        started.track { model.runningTasks }
        model.open(.room(Self.first), via: [])
        await previews.untilPolled(1)
        let whileFollowing = model.runningTasks
        ended.track { model.runningTasks }
        model.close()
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(started.count == 1)
        #expect(whileFollowing == 1)
        #expect(ended.count == 1)
        #expect(model.runningTasks == 0)
    }

    /// Opening another room stops following the one shown before: its poll is cancelled, and the newer room shows.
    @Test func newerOpenStopsFollowingTheOlderRoom() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        previews.answer(.room(Self.second), summary: .success(PreviewSamples.summary(Self.second, worldReadable: false)))
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)
        model.open(.room(Self.first), via: [])
        await previews.untilPolled(1)

        // Act
        model.open(.room(Self.second), via: [])
        await untilChanged({ model.state.label }, from: "loading")
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(model.runningTasks == 0)
        #expect(previews.polls == [PeekPoll(room: Self.first, token: "t1")])
        #expect(previews.cancelledPolls == 1)
        guard case .showing(let preview) = model.state else {
            Issue.record("the pane shows \(model.state.label)")
            return
        }
        #expect(preview.summary.id == Self.second)
    }

    /// A poll that fails keeps the events shown and is asked again from the same token only once the pause after it has
    /// passed on the model's clock, a pause that grows with each failure in a row (2 s, then 5 s); the next answer
    /// appends as usual. The clock moves only when the test advances it by exactly the pause the model asked for, so
    /// what is shown between two polls is read while the model sleeps.
    @Test func failedPollShowsTheKeptEventsWhileItsGrowingPauseRunsOnTheManualClock() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let time = ManualTimeSource()
        let first = PreviewSamples.message("$one", body: "one")
        let second = PreviewSamples.message("$two", body: "two")
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [first], state: [], end: "t1")))
        previews.answerPolls(
            Self.first,
            [.failure(.connectivity(.dns)), .failure(.serverUnavailable(status: 502)), .success(RoomPeek(events: [second], state: [], end: "t2"))])
        let model = RoomPreviewModel(source: previews, time: time.timeSource)
        model.open(.room(Self.first), via: [])
        await time.continuous.sleepers(atLeast: 1)
        let afterFirstFailure = model.state.peek?.events
        let pollsDuringFirstPause = previews.polls.count
        let firstPause = time.nextDeadline?.after

        // Act
        await time.advance(by: .seconds(2))
        await time.continuous.sleepers(atLeast: 1)
        let afterSecondFailure = model.state.peek?.events
        let pollsDuringSecondPause = previews.polls.count
        let secondPause = time.nextDeadline?.after
        await time.advance(by: .seconds(5))
        await previews.untilPolled(4)

        // Assert
        #expect(afterFirstFailure == [first])
        #expect(pollsDuringFirstPause == 1)
        #expect(firstPause == .seconds(2))
        #expect(afterSecondFailure == [first])
        #expect(pollsDuringSecondPause == 2)
        #expect(secondPause == .seconds(5))
        #expect(previews.polls.map(\.token) == ["t1", "t1", "t1", "t2"])
        #expect(model.state.peek?.events == [first, second])
        #expect(time.sleeperCount == 0)
    }

    /// A poll the server refuses ends the following and keeps what is shown: asking again would be refused again.
    @Test func refusedPollEndsTheFollowingAndKeepsThePeek() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        let first = PreviewSamples.message("$one", body: "one")
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [first], state: [], end: "t1")))
        previews.answerPolls(Self.first, [.failure(.rejected(.forbidden, status: 403))])
        let model = RoomPreviewModel(source: previews, time: ManualTimeSource().timeSource)

        // Act
        model.open(.room(Self.first), via: [])
        await previews.untilPolled(1)
        await untilObserved { model.runningTasks == 0 }

        // Assert
        #expect(model.runningTasks == 0)
        #expect(previews.polls.map(\.token) == ["t1"])
        #expect(model.state.peek?.events == [first])
    }
}

/// One row of the join-action table.
private struct PreviewActionCase {
    /// The room's join rule.
    let rule: JoinRule?
    /// The user's membership.
    let membership: RoomPreviewMembership?
    /// What the user can do.
    let expected: RoomPreviewAction
}

/// What the pane shows, reduced to a word for waiting and asserting.
extension RoomPreviewState {
    /// The peek shown, if any.
    var peek: RoomPeek? {
        guard case .showing(let preview) = self, case .peeked(let peek) = preview.content else {
            return nil
        }
        return peek
    }

    /// The word for the state.
    var label: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .failed(_, let failure): "failed(\(failure.word))"
        case .showing(let preview):
            switch preview.content {
            case .notPeekable: "notPeekable"
            case .peeking: "peeking"
            case .peeked: "peeked"
            case .peekFailed(let failure): "peekFailed(\(failure.word))"
            }
        }
    }
}

/// The word of a preview failure.
extension RoomPreviewFailure {
    /// The word for the failure.
    var word: String {
        switch self {
        case .notFound: "notFound"
        case .notAllowed: "notAllowed"
        case .unavailable: "unavailable"
        case .refused: "refused"
        }
    }
}

/// Summaries the tests preview.
enum PreviewSamples {
    /// A summary of `room` with the given openness.
    static func summary(
        _ room: RoomId, worldReadable: Bool, joinRule: JoinRule? = .public, membership: RoomPreviewMembership? = nil, allowed: [RoomId] = []
    ) -> RoomPreviewSummary {
        RoomPreviewSummary(
            id: room, name: UserText("Room \(room.rawValue)"), topic: nil, alias: nil, joinedMembers: 3, worldReadable: worldReadable, guestsCanJoin: false,
            avatar: nil, joinRule: joinRule, allowedRooms: allowed, roomType: nil, roomVersion: "11", membership: membership)
    }

    /// A text message `id` saying `body` in a room of the tests.
    static func message(_ id: String, body: String) -> ReceivedEvent {
        let text = #"{"event_id":"\#(id)","type":"m.room.message","room_id":"!first:example.org","sender":"@alice:example.org","origin_server_ts":1,"content":{"msgtype":"m.text","body":"\#(body)"}}"#
        return try! ReceivedEvent(json: try! JSONDocument.parse(Array(text.utf8)).root)
    }
}

/// One poll of `GET /events` a scripted source was asked.
struct PeekPoll: Sendable, Equatable {
    /// The room.
    let room: RoomId
    /// The token it was asked from.
    let token: String
}

/// A preview source scripted per room: summaries and peeks by target, one summary optionally held until released.
final class ScriptedPreviews: RoomPreviewing {
    /// The script and the log.
    private let state = Mutex(PreviewScript())

    /// Answers the summary of `target` with `summary`; a held answer waits for `release()`.
    func answer(_ target: RoomOrAlias, summary: Result<RoomPreviewSummary, NetworkFailure>, held: Bool = false) {
        state.withLock { $0.summaries[target] = ScriptedSummary(result: summary, held: held) }
    }

    /// Answers the peek of `room` with `peek`.
    func answerPeek(_ room: RoomId, _ peek: Result<RoomPeek, NetworkFailure>) {
        state.withLock { $0.peeks[room] = peek }
    }

    /// The rooms peeked, in order.
    var peekedRooms: [RoomId] {
        state.withLock { $0.peeked }
    }

    /// Lets the held summary go on.
    func release() {
        let waiting = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.released = true
            defer { state.holder = nil }
            return state.holder
        }
        waiting?.resume()
    }

    /// Suspends until a summary is held.
    func untilHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.holder == nil else {
                    return true
                }
                state.watcher = continuation
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// The scripted summary; a held one waits.
    func summary(of target: RoomOrAlias, via: [ServerName]) async throws(NetworkFailure) -> RoomPreviewSummary {
        let scripted = state.withLock { $0.summaries[target] }
        guard let scripted else {
            throw .rejected(.notFound, status: 404)
        }
        if scripted.held {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let proceed = state.withLock { state -> Bool in
                    guard !state.released else {
                        return true
                    }
                    state.holder = continuation
                    return false
                }
                if proceed {
                    continuation.resume()
                    return
                }
                let watcher = state.withLock { state -> CheckedContinuation<Void, Never>? in
                    defer { state.watcher = nil }
                    return state.watcher
                }
                watcher?.resume()
            }
        }
        return try scripted.result.get()
    }

    /// Answers the polls of `room` with `answers`, in order; once they run out, a poll waits until it is cancelled.
    func answerPolls(_ room: RoomId, _ answers: [Result<RoomPeek, NetworkFailure>]) {
        state.withLock { $0.polls[room] = answers }
    }

    /// The polls asked, in order.
    var polls: [PeekPoll] {
        state.withLock { $0.asked }
    }

    /// How many polls waited until they were cancelled.
    var cancelledPolls: Int {
        state.withLock { $0.cancelled }
    }

    /// Suspends until `count` polls were asked, or until the test is cancelled (which then fails on what it asserts);
    /// a model that never polls leaves the test parked for the runner's no-progress watchdog.
    func untilPolled(_ count: Int) async {
        let number = state.withLock { state -> Int in
            state.lastWatcher += 1
            return state.lastWatcher
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let ready = state.withLock { state -> Bool in
                    guard state.asked.count < count, !Task.isCancelled else {
                        return true
                    }
                    state.pollWatchers.append(PollWatcher(number: number, count: count, continuation: continuation))
                    return false
                }
                if ready {
                    continuation.resume()
                }
            }
        } onCancel: {
            let watcher = state.withLock { state -> PollWatcher? in
                guard let index = state.pollWatchers.firstIndex(where: { $0.number == number }) else {
                    return nil
                }
                return state.pollWatchers.remove(at: index)
            }
            watcher?.continuation.resume()
        }
    }

    /// The next scripted poll answer of `room`; with none left, waits until the poll is cancelled.
    func peekNext(_ room: RoomId, from token: String) async throws(NetworkFailure) -> RoomPeek {
        let (answer, ready) = state.withLock { state -> (Result<RoomPeek, NetworkFailure>?, [CheckedContinuation<Void, Never>]) in
            state.asked.append(PeekPoll(room: room, token: token))
            let reached = state.pollWatchers.filter { $0.count <= state.asked.count }
            state.pollWatchers.removeAll { $0.count <= state.asked.count }
            let answer = state.polls[room]?.isEmpty == false ? state.polls[room]?.removeFirst() : nil
            return (answer, reached.map(\.continuation))
        }
        for watcher in ready {
            watcher.resume()
        }
        guard let answer else {
            await holdUntilCancelled()
            throw .cancelled
        }
        return try answer.get()
    }

    /// Waits until the calling task is cancelled.
    private func holdUntilCancelled() async {
        let number = state.withLock { state -> Int in
            state.lastHeld += 1
            return state.lastHeld
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let cancelled = state.withLock { state -> Bool in
                    guard !Task.isCancelled else {
                        return true
                    }
                    state.heldPolls[number] = continuation
                    return false
                }
                if cancelled {
                    continuation.resume()
                }
            }
        } onCancel: {
            let held = state.withLock { $0.heldPolls.removeValue(forKey: number) }
            held?.resume()
        }
        state.withLock { $0.cancelled += 1 }
    }

    /// The scripted peek.
    func peek(_ room: RoomId) async throws(NetworkFailure) -> RoomPeek {
        let answer = state.withLock { state -> Result<RoomPeek, NetworkFailure>? in
            state.peeked.append(room)
            return state.peeks[room]
        }
        guard let answer else {
            throw .rejected(.notFound, status: 404)
        }
        return try answer.get()
    }
}

/// The script of `ScriptedPreviews`.
private struct PreviewScript: Sendable {
    /// Summaries by target.
    var summaries: [RoomOrAlias: ScriptedSummary] = [:]
    /// Peeks by room.
    var peeks: [RoomId: Result<RoomPeek, NetworkFailure>] = [:]
    /// The rooms peeked.
    var peeked: [RoomId] = []
    /// Poll answers by room, in order.
    var polls: [RoomId: [Result<RoomPeek, NetworkFailure>]] = [:]
    /// The polls asked.
    var asked: [PeekPoll] = []
    /// The tests waiting for a number of polls.
    var pollWatchers: [PollWatcher] = []
    /// The polls waiting to be cancelled, by number.
    var heldPolls: [Int: CheckedContinuation<Void, Never>] = [:]
    /// The number of the last held poll.
    var lastHeld = 0
    /// The number of the last wait for polls.
    var lastWatcher = 0
    /// How many held polls were cancelled.
    var cancelled = 0
    /// The held summary's continuation.
    var holder: CheckedContinuation<Void, Never>?
    /// The test waiting for a held summary.
    var watcher: CheckedContinuation<Void, Never>?
    /// Whether the held summary was released.
    var released = false
}

/// A test waiting for a number of polls.
private struct PollWatcher: Sendable {
    /// Which wait it is, so a cancelled wait finds its own entry.
    let number: Int
    /// The number of polls it waits for.
    let count: Int
    /// Its continuation.
    let continuation: CheckedContinuation<Void, Never>
}

/// One scripted summary.
private struct ScriptedSummary: Sendable {
    /// What it answers.
    let result: Result<RoomPreviewSummary, NetworkFailure>
    /// Whether it waits for the test.
    let held: Bool
}
