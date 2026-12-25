import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Poll folds over reference relations (DC 8.10, MSC3381). The expected tally is MSC3381's rules applied
/// by hand to the scenario.
@Suite(.scratchDirectory)
struct PollFoldTests {
    /// Each voter's latest response counts in either spelling, a redacted response stops counting, a
    /// response without a valid answer is spoiled, an end event from anyone but the poll's sender is
    /// ignored and responses after the sender's end do not count.
    @Test func pollTallyFollowsLatestValidResponseUntilTheCreatorEndsIt() async throws {
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("polls")
        let poll = EventID.make("poll")
        func reference() -> JSONValue {
            ["rel_type": "m.reference", "event_id": .string(poll.rawValue)]
        }
        func response(_ id: String, _ sender: UserId, _ answers: [JSONValue], at timestamp: Int64) -> TestEvent {
            TestEvent(
                id, type: "m.poll.response", sender: sender, timestamp: timestamp,
                content: ["m.relates_to": reference(), "m.selections": .array(answers)])
        }
        let start = TestEvent(
            "poll", type: "m.poll.start", sender: RelationsFixture.bob, timestamp: 10,
            content: [
                "m.poll": [
                    "kind": "m.disclosed", "max_selections": 1, "question": ["m.text": [["body": "Lunch?"]]],
                    "answers": [["m.id": "a", "m.text": [["body": "Soup"]]], ["m.id": "b", "m.text": [["body": "Salad"]]]],
                ]
            ])
        try await fixture.store(
            [
                start,
                response("alice-vote", RelationsFixture.alice, ["a", "b"], at: 100),
                TestEvent(
                    "carol-vote", type: "org.matrix.msc3381.poll.response", sender: RelationsFixture.carol, timestamp: 110,
                    content: ["m.relates_to": reference(), "org.matrix.msc3381.poll.response": ["answers": ["b"]]]),
                response("carol-change", RelationsFixture.carol, ["a"], at: 120),
                response("bob-spoiled", RelationsFixture.bob, ["zzz"], at: 130),
                TestEvent(
                    "carol-end", type: "m.poll.end", sender: RelationsFixture.carol, timestamp: 140,
                    content: ["m.relates_to": reference(), "m.poll.end": [:]]),
                TestEvent(
                    "bob-end", type: "m.poll.end", sender: RelationsFixture.bob, timestamp: 150,
                    content: ["m.relates_to": reference(), "m.poll.end": [:]]),
                response("alice-late", RelationsFixture.alice, ["b"], at: 160),
            ], in: room)
        try await fixture.store([.redaction("undo-change", of: "carol-change", sender: RelationsFixture.carol, timestamp: 170)], in: room)
        let fold = PollFold(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        let read = try await fixture.read { snapshot throws(StoreFailure) in try fold.tally(of: poll, in: snapshot) }

        #expect(
            read
                == .tally(
                    PollTally(
                        answers: [
                            PollAnswerVotes(answerID: "a", voters: 1, people: [RelationsFixture.alice]),
                            PollAnswerVotes(answerID: "b", voters: 1, people: [RelationsFixture.carol]),
                        ], voters: 2, spoiled: 1, undecrypted: 0, state: .ended(by: EventID.make("bob-end")), ownVote: .voted(["a"]))))
    }

    /// A response's selections are cut to `max_selections` before an answer named twice counts once (MSC3381: "truncate
    /// this array to `max_selections`", then "If an entry is repeated after truncation, only one of those entries
    /// counts"), so `[a, a, b]` under a limit of two counts for `a` alone.
    @Test func selectionsAreCutToTheLimitBeforeRepeatsCountOnce() async throws {
        let poll = try await PollScenario.make(maxSelections: 2)
        try await poll.store([poll.response("alice-vote", RelationsFixture.alice, ["a", "a", "b"], at: 100)])

        let tally = try await poll.tally(own: RelationsFixture.alice)

        #expect(
            tally.answers == [
                PollAnswerVotes(answerID: "a", voters: 1, people: [RelationsFixture.alice]), PollAnswerVotes(answerID: "b", voters: 0),
                PollAnswerVotes(answerID: "c", voters: 0),
            ])
        #expect(tally.ownVote == .voted(["a"]))
    }

    /// A response naming any answer the poll does not offer is spoiled whole (MSC3381: "If *any* of the supplied
    /// answers is unknown, the sender's vote is spoiled"), and so is one naming the twenty-first answer, which a poll
    /// truncates; a spoiled latest response replaces the voter's earlier valid one ("even if that event is invalid").
    @Test func anUnknownAnswerSpoilsTheWholeResponseAndReplacesAnEarlierVote() async throws {
        let answers = (1...21).map { "x\($0)" }
        let poll = try await PollScenario.make(answers: answers, maxSelections: 2)
        try await poll.store([
            poll.response("alice-vote", RelationsFixture.alice, ["x1", "zzz"], at: 100),
            poll.response("bob-first", RelationsFixture.bob, ["x2"], at: 100),
            poll.response("bob-late", RelationsFixture.bob, ["x2", "x21"], at: 110),
            poll.response("carol-vote", RelationsFixture.carol, ["x3", "x1"], at: 100),
        ])

        let tally = try await poll.tally(own: RelationsFixture.alice)

        #expect(tally.answers.count == 20)
        #expect(
            tally.answers.filter { $0.voters > 0 } == [
                PollAnswerVotes(answerID: "x1", voters: 1, people: [RelationsFixture.carol]),
                PollAnswerVotes(answerID: "x3", voters: 1, people: [RelationsFixture.carol]),
            ])
        #expect(tally.voters == 1)
        #expect(tally.spoiled == 2)
        #expect(tally.ownVote == .voted([]))
    }

    /// Votes sent at or before the end's `origin_server_ts` count, a later one does not (MSC3381: "only votes sent on or
    /// before that timestamp are considered"): a response with the end's own timestamp counts whatever its event ID.
    @Test func aVoteAtTheEndsTimestampCountsAndALaterOneDoesNot() async throws {
        let poll = try await PollScenario.make()
        try await poll.store([
            poll.response("alice-vote", RelationsFixture.alice, ["a"], at: 100),
            poll.end("bob-end", RelationsFixture.bob, at: 140),
            poll.response("zzz-carol-tie", RelationsFixture.carol, ["b"], at: 140),
            poll.response("alice-late", RelationsFixture.alice, ["c"], at: 141),
        ])

        let tally = try await poll.tally(own: RelationsFixture.alice)

        #expect(tally.answers.map(\.voters) == [1, 1, 0])
        #expect(tally.state == .ended(by: EventID.make("bob-end")))
        #expect(tally.ownVote == .voted(["a"]))
    }

    /// An end from a member who is not the poll's sender counts only when their power may redact other people's events
    /// (MSC3381): Carol at 50 with `redact` 50 ends Bob's poll, Alice at 0 does not, and while the room's power levels
    /// are unknown only Bob's own end would count.
    @Test func anEndCountsFromTheSenderOrFromAMemberWhoMayRedactOthers() async throws {
        let poll = try await PollScenario.make()
        try await poll.store([
            poll.end("alice-end", RelationsFixture.alice, at: 120),
            poll.response("dave-vote", PollScenario.dave, ["a"], at: 125),
            poll.end("carol-end", RelationsFixture.carol, at: 130),
            poll.response("dave-late", PollScenario.dave, ["b"], at: 135),
        ])
        let power = try PollScenario.power(#"{"users":{"@bob:fabric.test":100,"@carol:fabric.test":50},"redact":50}"#)

        let known = try await poll.tally(own: RelationsFixture.alice, power: power)
        let unknown = try await poll.tally(own: RelationsFixture.alice)

        #expect(known.state == .ended(by: EventID.make("carol-end")))
        #expect(known.answers.map(\.voters) == [1, 0, 0])
        #expect(unknown.state == .open)
        #expect(unknown.answers.map(\.voters) == [0, 1, 0])
    }

    /// The account's newest queued response is its vote at once while the poll is open: the counts follow it and the vote
    /// reads as being sent; a failed one leaves the counts and the vote as the server has them and says what was tried.
    @Test func aQueuedVoteShowsAtOnceAndAFailedOneLeavesTheCountedVote() async throws {
        let poll = try await PollScenario.make()
        try await poll.store([poll.response("alice-vote", RelationsFixture.alice, ["a"], at: 100), poll.response("bob-vote", RelationsFixture.bob, ["a"], at: 100)])
        try await poll.fixture.queuePollVote("t1", ["b"], to: poll.start, in: poll.room)

        let queued = try await poll.tally(own: RelationsFixture.alice)
        try await poll.fixture.queuePollVote("t2", ["c"], to: poll.start, in: poll.room, failed: true)
        let failed = try await poll.tally(own: RelationsFixture.alice)

        #expect(queued.answers.map(\.voters) == [1, 1, 0])
        #expect(queued.ownVote == .sending(["b"]))
        #expect(failed.answers.map(\.voters) == [2, 0, 0])
        #expect(failed.ownVote == .notSent(counted: ["a"], attempted: ["c"]))
    }

    @Test func aChangedVoteWinsWhenTheQueuePositionIsReused() async throws {
        let poll = try await PollScenario.make()
        let room = poll.room
        try await poll.fixture.queuePollVote("initial", ["a"], to: poll.start, in: room)
        try await poll.fixture.queuePollVote("z-first", ["b"], to: poll.start, in: room)
        try await poll.fixture.unqueue(
            "initial", target: poll.start, in: room, alongside: [poll.response("vote", RelationsFixture.alice, ["a"], at: 100)])
        try await poll.fixture.queuePollVote("a-second", ["c"], to: poll.start, in: room)

        let tally = try await poll.tally(own: RelationsFixture.alice)
        #expect(tally.ownVote == .sending(["c"]))
        #expect(tally.answers.map(\.voters) == [0, 0, 1])
    }

    /// Each answer names its voters, the latest counted response first (ties by event ID), and the account's queued vote
    /// leads them at once, leaving the answer it no longer chooses.
    @Test func eachAnswerNamesItsVotersTheLatestFirstWithTheQueuedVoteAhead() async throws {
        let poll = try await PollScenario.make(maxSelections: 2)
        try await poll.store([
            poll.response("alice-vote", RelationsFixture.alice, ["a"], at: 100),
            poll.response("bob-vote", RelationsFixture.bob, ["a", "b"], at: 120),
            poll.response("carol-vote", RelationsFixture.carol, ["a"], at: 110),
            poll.response("dave-vote", PollScenario.dave, ["b"], at: 105),
            poll.response("dave-tie", PollScenario.dave, ["a", "b"], at: 120),
        ])

        let counted = try await poll.tally(own: RelationsFixture.alice)
        try await poll.fixture.queuePollVote("t1", ["b"], to: poll.start, in: poll.room)
        let queued = try await poll.tally(own: RelationsFixture.alice)

        #expect(counted.answers.map(\.people) == [[PollScenario.dave, RelationsFixture.bob, RelationsFixture.carol, RelationsFixture.alice], [PollScenario.dave, RelationsFixture.bob], []])
        #expect(queued.answers.map(\.people) == [[PollScenario.dave, RelationsFixture.bob, RelationsFixture.carol], [RelationsFixture.alice, PollScenario.dave, RelationsFixture.bob], []])
    }

    /// A poll without `max_selections`, or with one below one, takes one answer per vote.
    @Test func anAbsentOrZeroLimitTakesOneAnswer() async throws {
        let poll = try await PollScenario.make(maxSelections: 0)
        try await poll.store([poll.response("alice-vote", RelationsFixture.alice, ["b", "a"], at: 100)])

        let tally = try await poll.tally(own: RelationsFixture.alice)

        #expect(tally.answers.map(\.voters) == [0, 1, 0])
    }

    /// An event that is not a poll start reads as such instead of an empty tally.
    @Test func messageIsNotAPoll() async throws {
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("not-poll")
        try await fixture.store([.message("plain", "hello")], in: room)
        let fold = PollFold(ownUser: RelationsFixture.alice, plaintext: fixture.plaintexts)

        let read = try await fixture.read { snapshot throws(StoreFailure) in
            [try fold.tally(of: EventID.make("plain"), in: snapshot), try fold.tally(of: EventID.make("absent"), in: snapshot)]
        }

        #expect(read == [.notAPoll, .notStored])
    }
}

/// One poll Bob started in a room of its own, with answers `a`, `b` and `c` unless given, and its responses and ends.
private struct PollScenario {
    /// A fourth member.
    static let dave = UserID.make("@dave:fabric.test")

    /// The store.
    let fixture: RelationsFixture
    let room: RoomId
    let start: EventId

    /// A stored poll start (stable spelling) with `answers` and `maxSelections`, absent when nil.
    static func make(answers: [String] = ["a", "b", "c"], maxSelections: Int64? = nil) async throws -> PollScenario {
        let fixture = try await RelationsFixture.make()
        let room = RoomID.make("poll-rules")
        // A `null` limit reads as absent, as a mistyped optional member does.
        let poll: JSONValue = [
            "kind": "m.disclosed", "question": ["m.text": [["body": "Lunch?"]]], "max_selections": maxSelections.map { .number(JSONNumber($0)) } ?? .null,
            "answers": .array(answers.map { ["m.id": .string($0), "m.text": [["body": .string($0)]]] }),
        ]
        _ = try await fixture.store(
            [TestEvent("poll", type: "m.poll.start", sender: RelationsFixture.bob, timestamp: 10, content: ["m.poll": poll])], in: room)
        return PollScenario(fixture: fixture, room: room, start: EventID.make("poll"))
    }

    /// The power levels `content` in a version 11 room Bob created.
    static func power(_ content: String) throws -> RoomPowerReading {
        let rules = KnownRoomVersion.v11.rules
        let creators = try rules.creators(createSender: RelationsFixture.bob, content: try JSONDocument.parse(Array(#"{"room_version":"11"}"#.utf8)).root)
        let levels = try rules.powerLevels(from: try JSONDocument.parse(Array(content.utf8)).root, creators: creators)
        return .known(RoomPowerFacts(rules: rules, creators: creators, levels: levels))
    }

    /// A stable-spelling response of `sender` choosing `answers`.
    func response(_ id: String, _ sender: UserId, _ answers: [String], at timestamp: Int64) -> TestEvent {
        TestEvent(
            id, type: "m.poll.response", sender: sender, timestamp: timestamp,
            content: ["m.relates_to": reference, "m.selections": .array(answers.map { .string($0) })])
    }

    /// An unstable-spelling end of `sender`.
    func end(_ id: String, _ sender: UserId, at timestamp: Int64) -> TestEvent {
        TestEvent(
            id, type: "org.matrix.msc3381.poll.end", sender: sender, timestamp: timestamp,
            content: ["m.relates_to": reference, "org.matrix.msc3381.poll.end": [:], "org.matrix.msc1767.text": "Ended"])
    }

    /// The `m.reference` to the start.
    private var reference: JSONValue {
        ["rel_type": "m.reference", "event_id": .string(start.rawValue)]
    }

    /// Stores `events` in the room.
    func store(_ events: [TestEvent]) async throws {
        _ = try await fixture.store(events, in: room)
    }

    /// The tally for `own` under `power`; a test failure when the fold reads no tally.
    func tally(own: UserId, power: RoomPowerReading = .unknown(.notYetLoaded)) async throws -> PollTally {
        let fold = PollFold(ownUser: own, plaintext: fixture.plaintexts)
        let start = start
        let read = try await fixture.read { snapshot throws(StoreFailure) in try fold.tally(of: start, in: snapshot, power: power) }
        guard case .tally(let tally) = read else {
            Issue.record("no tally: \(read)")
            throw PollScenarioError.noTally
        }
        return tally
    }
}

/// A scenario read no tally.
private enum PollScenarioError: Error {
    /// No tally.
    case noTally
}
