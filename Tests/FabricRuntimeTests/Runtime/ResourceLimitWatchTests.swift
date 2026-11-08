import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// The account's `resourceLimited` health fact (PN 1.10.1; DC 6.3; DESIGN 3.20.5; CR-W6-16), through the production
/// `AccountSender`, `ResourceLimitWatch`, `ResourceLimitReporting` loop and `HealthBoard`: a request refused with
/// `M_RESOURCE_LIMIT_EXCEEDED` makes the account degraded with the error's contact and message, telling whether the sync
/// engine's retry waits on it, and the limit clears when a later state-changing request, or a request of a refused kind,
/// is answered; a read it never refused proves nothing.
@Suite
struct ResourceLimitWatchTests {
    /// The limit the scripted server refuses with.
    static let limit = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Monthly users reached"))

    /// `/sync` refused for a resource limit is the account's `resourceLimited` problem with the contact and the message,
    /// waiting on the sync engine's retry; the next `/sync` the server answers clears it.
    @Test func resourceLimitedSyncIsAnAccountHealthProblemWithTheContact() async throws {
        // Arrange
        let rig = try LimitRig()
        let changes = rig.board.changes()
        rig.base.script([.limit(Self.limit), .answer(#"{"next_batch":"s1"}"#)])
        let reporting = rig.startReporting()
        _ = try? await rig.read(Self.sync)
        let limited = await Self.next(changes, of: rig.account)

        // Act
        _ = try await rig.read(Self.sync)
        let cleared = await Self.next(changes, of: rig.account)
        reporting.cancel()

        // Assert
        #expect(limited == .degraded(.resourceLimited(Self.limit, retry: .syncRetrying)))
        #expect(cleared == .healthy)
        #expect(rig.watch.current == .clear)
    }

    /// A send refused for a resource limit is the account's problem, waiting for the user since nothing retries a send
    /// by itself; a `/whoami` read the limit never refused leaves it, and a later state-changing request (a send into
    /// another room) that the server answers clears it.
    @Test func refusedSendWaitsForTheUserUntilALaterChangeIsAnswered() async throws {
        // Arrange
        let rig = try LimitRig()
        let changes = rig.board.changes()
        rig.base.script([.limit(Self.limit), .answer(#"{"user_id":"@me:fabric.test"}"#), .answer(#"{"event_id":"$sent:fabric.test"}"#)])
        let reporting = rig.startReporting()
        _ = try? await rig.send(Self.message(in: "!refused:fabric.test"))
        let limited = await Self.next(changes, of: rig.account)
        _ = try await rig.read(GetTokenOwner())
        let afterARead = rig.watch.current

        // Act
        _ = try await rig.send(Self.message(in: "!other:fabric.test"))
        let cleared = await Self.next(changes, of: rig.account)
        reporting.cancel()

        // Assert
        #expect(limited == .degraded(.resourceLimited(Self.limit, retry: .awaitingUser)))
        #expect(afterARead == .problem(.resourceLimited(Self.limit, retry: .awaitingUser)))
        #expect(cleared == .healthy)
    }

    /// A `/keys/query` is a `POST` the spec defines as a query, so its answer after a send refused for a resource limit
    /// proves nothing about the limit, which still refuses every send: the account stays limited.
    @Test func answeredKeyQueryPostLeavesTheLimitOfARefusedSend() async throws {
        // Arrange
        let rig = try LimitRig()
        rig.base.script([.limit(Self.limit), .answer(#"{"device_keys":{}}"#)])
        _ = try? await rig.send(Self.message(in: "!refused:fabric.test"))
        let query = QueryKeys(request: QueryKeysRequest(deviceKeys: JSONMap(["@other:fabric.test": [String]()])))

        // Act
        _ = try await rig.read(query)

        // Assert
        #expect(rig.watch.current == .problem(.resourceLimited(Self.limit, retry: .awaitingUser)))
    }

    /// The fact is an account problem ranked next to unreadable responses, with a code of its own for each retry, which
    /// `agent_account.problem` and health notices carry.
    @Test func resourceLimitedIsAnAccountProblemRankedAfterUnreadableResponses() {
        // Arrange
        let waiting = DeliveryProblem.resourceLimited(Self.limit, retry: .syncRetrying)
        let user = DeliveryProblem.resourceLimited(Self.limit, retry: .awaitingUser)

        // Act
        let codes = [waiting.code, user.code]
        let ranks = [DeliveryProblem.serverResponsesUnreadable.rank, waiting.rank, DeliveryProblem.ownershipUnavailable.rank]

        // Assert
        #expect(codes == ["resourceLimited.syncRetrying", "resourceLimited.awaitingUser"])
        #expect(ranks == [10, 11, 12])
        #expect(waiting.scope == .account)
        #expect(DeliveryProblem.mostImportant(of: [user, .ownershipUnavailable, .serverResponsesUnreadable]) == .serverResponsesUnreadable)
    }

    /// The `/sync` request, as the sync engine reads it.
    static let sync = Sync(serverTimeout: .seconds(30), profile: .longPoll(serverTimeout: .seconds(30), attempt: 0))

    /// A text message into `room`.
    static func message(in room: String) -> SendMessage {
        SendMessage(roomId: try! RoomId(room), eventType: try! EventType("m.room.message"), txnId: .generate(), content: JSONObject())
    }

    /// The next published health of `account`.
    static func next(_ changes: TrackedStream<HealthSnapshot>, of account: AccountKey) async -> DeliveryHealth? {
        for await snapshot in changes where snapshot.account == account {
            return snapshot.health
        }
        return nil
    }
}

/// The production sender over a scripted coordinator, reporting to a fresh limit watch whose loop publishes to a board.
private struct LimitRig {
    /// The watched account.
    let account: AccountKey
    /// The scripted coordinator.
    let base: LimitCoordinator
    /// The watch under test.
    let watch: ResourceLimitWatch
    /// The board it publishes to.
    let board: HealthBoard
    /// The sender under test.
    let sender: AccountSender

    /// A rig with an empty script.
    init() throws {
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        let manual = ManualTimeSource()
        let time = manual.timeSource
        base = LimitCoordinator(time: time)
        watch = ResourceLimitWatch(account: account)
        board = HealthBoard()
        sender = AccountSender(
            base: base, clock: ObservedHomeserverClock(continuous: manual.continuous), estimate: ServerClockEstimate(time: time),
            restrictions: AccountRestrictionWatch(account: account), limits: watch)
    }

    /// Runs the owner's reporting loop until the returned task is cancelled.
    func startReporting() -> Task<Void, Never> {
        let loop = ResourceLimitReporting(watch: watch, board: board)
        return Task { try? await loop.run(liveness: LivenessReporter(loop: ResourceLimitReporting.name)) }
    }

    /// Sends `endpoint` as the account.
    func send<E: Endpoint>(_ endpoint: E) async throws(NetworkFailure) -> E.Response {
        try await sender.send(endpoint, scope: .account(account), options: SendOptions(trace: .random())).value
    }

    /// Reads `endpoint` as the account.
    func read<E: ReadEndpoint>(_ endpoint: E) async throws(NetworkFailure) -> E.Response {
        try await sender.read(endpoint, scope: .account(account), options: ReadOptions(base: SendOptions(trace: .random()))).value
    }
}

/// One scripted answer.
private enum LimitAnswer: Sendable {
    /// Refused `403 M_RESOURCE_LIMIT_EXCEEDED` with the limit.
    case limit(ResourceLimit)
    /// Answered `200` with the body.
    case answer(String)
}

/// A coordinator answering requests from a script, in the order they arrive; an unscripted request is a local fault.
private final class LimitCoordinator: RequestSender, Sendable {
    /// The answers not yet given.
    private let answers = Mutex<[LimitAnswer]>([])
    /// The rig's clocks, which stamp each answer's arrival.
    private let time: TimeSource

    /// A coordinator with an empty script, stamping answers from `time`.
    init(time: TimeSource) {
        self.time = time
    }

    /// Replaces the script.
    func script(_ script: [LimitAnswer]) {
        answers.withLock { $0 = script }
    }

    /// Answers from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer = answers.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        switch answer {
        case .none:
            throw .localFault(.unclassifiedTransportOutcome)
        case .limit(let limit):
            throw .rejected(.resourceLimitExceeded(limit), status: 403)
        case .answer(let text):
            do throws(ResponseDecodingError) {
                let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(text.utf8))))
                return Received(value: value, receivedAt: time.continuousNow, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        }
    }

    /// The same script.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
