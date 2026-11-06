import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The unread counts of a room the user joins by its alias while a gateway answers the first `POST /join` 504 after
/// forwarding it and the user clicks "join" twice (DC 11.4, BB-A9): whichever order the commits of that join land in,
/// the rows `UnreadCounts.apply` leaves after every commit equal what `rebuildRoom` computes. The commits are the sync
/// engine's batches (the forwarded join, with or without a gap before the own join, the server's join-to-join member
/// events for the retried join and the second click, or none of them) and the membership intent's answers
/// (`applyOwnMembership(.joined)`, before or after the room's first batch), scripted on `LocalEngine`'s manual clocks:
/// every case reaches each commit, where the integration scenario's end point can be any one of them.
///
/// Weaker oracle: the rebuild is Fabric's own; the batches are scripted as tuwunel sends them.
@Suite(.scratchDirectory)
struct JoinBatchOrderCountsTests {
    /// Every commit of each order leaves the room's stored count rows equal to its rebuild, and the room ends counted
    /// with exactly the messages Bob sent after the own join unread.
    @Test(arguments: JoinOrder.allCases)
    func everyCommitOfTheJoinLeavesTheCountsEqualToTheirRebuild(order: JoinOrder) async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let room = try RoomId(JoinScript.room)
        let counts = UnreadCounts(account: LocalEngine.me, plaintext: DecryptedRelationPlaintext())
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: order.skeleton)))
        try await local.apply(through: "s1")
        var position = 1

        // Act
        var differing: [JoinCommitAudit] = []
        for (index, step) in order.steps.enumerated() {
            switch step {
            case .batch(let member):
                local.server.answer(since: "s\(position)", with: .body(SyntheticSync.response(nextBatch: "s\(position + 1)", joined: [member])))
                position += 1
                try await local.apply(through: "s\(position)")
            case .joinAnswered:
                try await SchemaFixture.write(local.writer) { txn throws(StoreFailure) in
                    _ = try RoomStateIngest(account: LocalEngine.me).applyOwnMembership(.joined, room: room, in: &txn)
                }
            case .bootstrapChunk(let chunk):
                local.server.answerOtherChunks { _ in chunk.member }
                _ = try await BootstrapJob(parts: local.parts(), stop: SyncStopSwitch()).drain()
            }
            let rows = try await local.read { snapshot throws(StoreFailure) in try counts.auditRows(.room(room), from: snapshot) }
            let equal = try await local.read { snapshot throws(StoreFailure) in
                try counts.digest(.room(room), from: snapshot) == counts.storedDigest(.room(room), in: snapshot)
            }
            if !equal {
                differing.append(JoinCommitAudit(step: index, rows: rows))
            }
        }
        let reading = try await local.read { snapshot throws(StoreFailure) in try UnreadRead.counts(of: room, account: LocalEngine.me, in: snapshot) }
        let unread: Int? =
            switch reading {
            case .counted(let counts): counts.main.unread.value
            case .notCounted: nil
            }

        // Assert
        #expect(differing.isEmpty, "\(differing)")
        #expect(unread == order.unreadAfterJoin)
    }
}

/// One commit of an order whose stored rows differ from their rebuild.
struct JoinCommitAudit: Sendable, CustomStringConvertible {
    /// The step's index in the order.
    let step: Int
    /// The stored and rebuilt rows after it.
    let rows: UnreadAuditRows

    /// The step with both row lists.
    var description: String {
        "after step \(step): stored [\(rows.stored.map(\.description).joined(separator: "; "))], rebuilt [\(rows.rebuilt.map(\.description).joined(separator: "; "))]"
    }
}

/// One commit of the join.
enum JoinStep: Sendable {
    /// The sync engine applies a response holding this `rooms.join` member.
    case batch(String)
    /// The membership intent records the server's answer to a `POST /join`.
    case joinAnswered
    /// The bootstrap job drains, its chunk answering the room so.
    case bootstrapChunk(JoinChunk)
}

/// How a bootstrap chunk response answers the room the skeleton planned.
enum JoinChunk: Sendable {
    /// The room with its state and a timeline that repeats the own join the skeleton placed.
    case overlapping
    /// The room with its state and no timeline.
    case stateOnly
    /// The response does not mention the room.
    case unmentioned

    /// The room's `rooms.join` member in the chunk, if any.
    var member: String? {
        switch self {
        case .overlapping: JoinScript.stateAfter(timeline: [JoinScript.ownJoin], limited: true)
        case .stateOnly: JoinScript.stateAfter(timeline: [], limited: false)
        case .unmentioned: nil
        }
    }
}

/// The orders the commits of the alias join can land in.
enum JoinOrder: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The forwarded join's batch comes first, limited with a gap before the own join; then the retried join's answer
    /// and its join-to-join event, then the second click's.
    case batchFirstWithGap
    /// The retried join's answer lands before the room's first batch; the join-to-join events follow in their own
    /// batches, each also in `state_after`.
    case answerFirst
    /// The first batch carries the whole history (Bob's state events and the own join) unlimited and the server sends
    /// no join-to-join events; both answers land after it.
    case wholeHistoryWithoutRejoins
    /// The own join and both join-to-join events arrive in one limited batch between the two answers.
    case joinAndRejoinsInOneBatch
    /// The first batch is legacy-shaped (`state` at the timeline's start) with the own join only in the timeline; Bob
    /// sends a message after the join, then the join-to-join events arrive with the answers.
    case legacyStateThenMessageThenRejoins
    /// Bob's message arrives between the two join-to-join events, after both answers.
    case messageBetweenRejoins
    /// The forwarded join lands before the engine's first request, so the skeleton holds the room joined and plans
    /// its bootstrap chunk, which repeats the own join; the answers come before and after the chunk.
    case skeletonThenOverlappingChunk
    /// As `skeletonThenOverlappingChunk`, the chunk holding the room's state and no timeline, and nothing follows it.
    case skeletonThenStateOnlyChunk
    /// As `skeletonThenOverlappingChunk`, the chunk response not mentioning the room (marked done without it).
    case skeletonThenUnmentionedChunk
    /// The skeleton holds the room, the chunk holds its state only, then the join-to-join events arrive.
    case skeletonThenChunkThenRejoins

    /// The case's name in the test report.
    var testDescription: String { rawValue }

    /// The skeleton's `rooms.join` members: the room when the forwarded join landed before the engine's first request.
    var skeleton: [String] {
        switch self {
        case .batchFirstWithGap, .answerFirst, .wholeHistoryWithoutRejoins, .joinAndRejoinsInOneBatch, .legacyStateThenMessageThenRejoins,
            .messageBetweenRejoins:
            []
        case .skeletonThenOverlappingChunk, .skeletonThenStateOnlyChunk, .skeletonThenUnmentionedChunk, .skeletonThenChunkThenRejoins:
            [JoinScript.stateAfter(timeline: [JoinScript.ownJoin], limited: true)]
        }
    }

    /// The order's commits after the skeleton.
    var steps: [JoinStep] {
        switch self {
        case .batchFirstWithGap:
            [
                .batch(JoinScript.stateAfter(timeline: [JoinScript.ownJoin], limited: true)), .joinAnswered,
                .batch(JoinScript.timeline([JoinScript.rejoin(1, replacing: JoinScript.ownJoinId)])), .joinAnswered,
                .batch(JoinScript.timeline([JoinScript.rejoin(2, replacing: JoinScript.rejoinId(1))])),
            ]
        case .answerFirst:
            [
                .joinAnswered, .batch(JoinScript.stateAfter(timeline: [JoinScript.ownJoin], limited: true)),
                .batch(JoinScript.rejoinWithStateAfter(1, replacing: JoinScript.ownJoinId)), .joinAnswered,
                .batch(JoinScript.rejoinWithStateAfter(2, replacing: JoinScript.rejoinId(1))),
            ]
        case .wholeHistoryWithoutRejoins:
            [.batch(JoinScript.stateAfter(timeline: JoinScript.bobState + [JoinScript.ownJoin], limited: false)), .joinAnswered, .joinAnswered]
        case .joinAndRejoinsInOneBatch:
            [
                .joinAnswered,
                .batch(
                    JoinScript.stateAfter(
                        timeline: [
                            JoinScript.ownJoin, JoinScript.rejoin(1, replacing: JoinScript.ownJoinId),
                            JoinScript.rejoin(2, replacing: JoinScript.rejoinId(1)),
                        ], limited: true)),
                .joinAnswered,
            ]
        case .legacyStateThenMessageThenRejoins:
            [
                .batch(JoinScript.legacyState(timeline: [JoinScript.ownJoin, JoinScript.bobMessage("$after-join")])), .joinAnswered,
                .batch(JoinScript.timeline([JoinScript.rejoin(1, replacing: JoinScript.ownJoinId)])), .joinAnswered,
                .batch(JoinScript.timeline([JoinScript.rejoin(2, replacing: JoinScript.rejoinId(1))])),
            ]
        case .messageBetweenRejoins:
            [
                .batch(JoinScript.stateAfter(timeline: [JoinScript.ownJoin], limited: true)), .joinAnswered, .joinAnswered,
                .batch(JoinScript.timeline([JoinScript.rejoin(1, replacing: JoinScript.ownJoinId), JoinScript.bobMessage("$between")])),
                .batch(JoinScript.timeline([JoinScript.rejoin(2, replacing: JoinScript.rejoinId(1))])),
            ]
        case .skeletonThenOverlappingChunk:
            [.joinAnswered, .bootstrapChunk(.overlapping), .joinAnswered]
        case .skeletonThenStateOnlyChunk:
            [.joinAnswered, .joinAnswered, .bootstrapChunk(.stateOnly)]
        case .skeletonThenUnmentionedChunk:
            [.joinAnswered, .bootstrapChunk(.unmentioned), .joinAnswered]
        case .skeletonThenChunkThenRejoins:
            [
                .bootstrapChunk(.stateOnly), .joinAnswered, .batch(JoinScript.timeline([JoinScript.rejoin(1, replacing: JoinScript.ownJoinId)])),
                .joinAnswered, .batch(JoinScript.timeline([JoinScript.rejoin(2, replacing: JoinScript.rejoinId(1))])),
            ]
        }
    }

    /// The main timeline's unread count once every commit landed: Bob's messages after the own join.
    var unreadAfterJoin: Int {
        switch self {
        case .batchFirstWithGap, .answerFirst, .wholeHistoryWithoutRejoins, .joinAndRejoinsInOneBatch, .skeletonThenOverlappingChunk,
            .skeletonThenStateOnlyChunk, .skeletonThenUnmentionedChunk, .skeletonThenChunkThenRejoins:
            0
        case .legacyStateThenMessageThenRejoins, .messageBetweenRejoins: 1
        }
    }
}

/// The `rooms.join` members of the alias join's batches: Bob's public room as tuwunel creates it for `createRoom` with
/// an alias, a name and the public chat preset, and the account's join.
enum JoinScript {
    /// The room.
    static let room = "!lounge:example.org"
    /// The account.
    static let me = LocalEngine.me.rawValue
    /// The room's creator.
    static let bob = "@bob:example.org"
    /// The own join's event ID.
    static let ownJoinId = "$own-join"

    /// Bob's state events, in the order `createRoom` sends them.
    static let bobState = [
        SyntheticSync.state("$create", type: "m.room.create", key: "", sender: bob, content: #"{"room_version":"11"}"#),
        SyntheticSync.state("$bob-join", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join","displayname":"bob"}"#),
        SyntheticSync.state("$power", type: "m.room.power_levels", key: "", sender: bob, content: #"{"users":{"@bob:example.org":100}}"#),
        SyntheticSync.state("$alias", type: "m.room.canonical_alias", key: "", sender: bob, content: ##"{"alias":"#lounge:example.org"}"##),
        SyntheticSync.state("$rules", type: "m.room.join_rules", key: "", sender: bob, content: #"{"join_rule":"public"}"#),
        SyntheticSync.state("$visibility", type: "m.room.history_visibility", key: "", sender: bob, content: #"{"history_visibility":"shared"}"#),
        SyntheticSync.state("$name", type: "m.room.name", key: "", sender: bob, content: #"{"name":"Lounge"}"#),
    ]

    /// The account's join of the room, with no `unsigned` fields (the user never held a membership there).
    static let ownJoin = SyntheticSync.state(ownJoinId, type: "m.room.member", key: me, sender: me, content: #"{"membership":"join"}"#)

    /// The ID of the `index`th join-to-join event.
    static func rejoinId(_ index: Int) -> String {
        "$rejoin-\(index)"
    }

    /// The `index`th join-to-join event a repeated `POST /join` makes, replacing the member event `previous`.
    static func rejoin(_ index: Int, replacing previous: String) -> String {
        #"{"event_id":"\#(rejoinId(index))","type":"m.room.member","state_key":"\#(me)","sender":"\#(me)","origin_server_ts":\#(3_000 + index),"content":{"membership":"join"},"unsigned":{"prev_content":{"membership":"join"},"replaces_state":"\#(previous)"}}"#
    }

    /// A later batch holding only the `index`th join-to-join event, in its timeline and in `state_after`.
    static func rejoinWithStateAfter(_ index: Int, replacing previous: String) -> String {
        let event = rejoin(index, replacing: previous)
        return timeline([event], stateAfter: [event])
    }

    /// A message from Bob.
    static func bobMessage(_ id: String) -> String {
        SyntheticSync.message(id, sender: bob, body: "welcome", ts: 4_000)
    }

    /// The room's first batch, `state_after` shape: the state after `timeline` (Bob's state and the own join).
    static func stateAfter(timeline: [String], limited: Bool) -> String {
        let state = (bobState + [ownJoin]).joined(separator: ",")
        return #""\#(room)":{"state_after":{"events":[\#(state)]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":\#(limited),"prev_batch":"p-join"}}"#
    }

    /// The room's first batch, legacy shape: `state` holds Bob's state at the timeline's start, the limited timeline
    /// holds the rest.
    static func legacyState(timeline: [String]) -> String {
        #""\#(room)":{"state":{"events":[\#(bobState.joined(separator: ","))]},"timeline":{"events":[\#(timeline.joined(separator: ","))],"limited":true,"prev_batch":"p-join"}}"#
    }

    /// A later batch of the room: `events` appended to its timeline, unlimited, with no state field (a server that
    /// ignores `use_state_after`, whose timeline state events are applied).
    static func timeline(_ events: [String]) -> String {
        #""\#(room)":{"timeline":{"events":[\#(events.joined(separator: ","))],"limited":false,"prev_batch":"p-next"}}"#
    }

    /// A later batch of the room: `events` appended to its timeline, unlimited, with `state_after` holding the state
    /// they changed.
    static func timeline(_ events: [String], stateAfter: [String]) -> String {
        #""\#(room)":{"state_after":{"events":[\#(stateAfter.joined(separator: ","))]},"timeline":{"events":[\#(events.joined(separator: ","))],"limited":false,"prev_batch":"p-next"}}"#
    }
}
