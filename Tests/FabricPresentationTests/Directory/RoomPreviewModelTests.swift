import FabricAPI
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSync
import Synchronization
import Testing

/// The preview pane of a room the user has not joined (ES 1.8.1, `room_previews.md`): the summary first, then the
/// peek of a world-readable room, with the newest open the only one that shows (Law 19).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RoomPreviewModelTests {
    /// The first room previewed.
    private static let first = try! RoomId("!first:example.org")
    /// The second room previewed.
    private static let second = try! RoomId("!second:example.org")

    /// A world-readable room shows its summary at once and its peek when the peek arrives, with the join action its
    /// rule gives.
    @Test func worldReadableRoomShowsItsSummaryThenItsPeek() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: true)))
        previews.answerPeek(Self.first, .success(RoomPeek(events: [], state: [], end: "t1")))
        let model = RoomPreviewModel(source: previews)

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

    /// A room that is not world-readable is never peeked: its summary stays alone.
    @Test func notWorldReadableRoomIsNotPeeked() async throws {
        // Arrange
        let previews = ScriptedPreviews()
        previews.answer(.room(Self.first), summary: .success(PreviewSamples.summary(Self.first, worldReadable: false, joinRule: .invite)))
        let model = RoomPreviewModel(source: previews)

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
        let model = RoomPreviewModel(source: previews)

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
        let model = RoomPreviewModel(source: previews)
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
        let model = RoomPreviewModel(source: previews)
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
        let model = RoomPreviewModel(source: previews)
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
            PreviewActionCase(rule: .knock, membership: nil, expected: .knock), PreviewActionCase(rule: .knockRestricted, membership: nil, expected: .knock),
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
    /// The held summary's continuation.
    var holder: CheckedContinuation<Void, Never>?
    /// The test waiting for a held summary.
    var watcher: CheckedContinuation<Void, Never>?
    /// Whether the held summary was released.
    var released = false
}

/// One scripted summary.
private struct ScriptedSummary: Sendable {
    /// What it answers.
    let result: Result<RoomPreviewSummary, NetworkFailure>
    /// Whether it waits for the test.
    let held: Bool
}
