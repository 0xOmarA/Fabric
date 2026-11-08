import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// How the account's requests, as the production `AccountSender` reports them, prove a restriction lifted (client-server
/// API "Account locking" and "Account suspension"; EI 1.11; CR-W0-17, CR-W0-18): a suspension lifts only when a later
/// request of a kind it refused is answered, whether that is the parked intent's retry, the user's own Try Again, or the
/// same action submitted again after the parked one was deleted or when nothing was parked; and a request begun before
/// the restriction was learned proves nothing, whichever restriction it is.
@Suite
struct AccountRestrictionWatchTests {
    /// The room the server refuses sends into.
    static let refusedRoom = try! RoomId("!refused:fabric.test")
    /// The room the server's administrators talk to the suspended user in, where sends go through.
    static let adminRoom = try! RoomId("!admins:fabric.test")
    /// The text message event type.
    static let message = try! EventType("m.room.message")

    /// A send refused with `M_USER_SUSPENDED` (nothing parks here, as with a request no intent made) leaves the account
    /// suspended until the same send, with a new transaction ID, is answered: then the watch reads unrestricted, signals
    /// `restricted` and `lifted` in that order, and wakes the owner's release once.
    @Test func suspensionLiftsWhenTheRefusedSendIsAnsweredAgain() async throws {
        // Arrange
        let rig = try SenderRig()
        let signals = rig.watch.signals()
        rig.base.script([.refuse(.suspended), .answer(#"{"event_id":"$sent:fabric.test"}"#)])
        _ = try? await rig.send(Self.send(in: Self.refusedRoom))
        let whileSuspended = rig.watch.current

        // Act
        _ = try await rig.send(Self.send(in: Self.refusedRoom))

        // Assert
        let afterwards = rig.watch.current
        let published = await Self.signals(signals, of: rig.watch)
        #expect(whileSuspended == .restricted(.suspended))
        #expect(afterwards == .unrestricted)
        #expect(published == [.restricted(rig.account, .suspended, reason: nil), .lifted(rig.account)])
        #expect(rig.watch.lifts.generation == 1)
    }

    /// While suspended, the server answering `/whoami`, a send into the administrators' room, a redaction in the refused
    /// room and a reaction there proves nothing: none of them is a kind the suspension refused, so the account stays
    /// suspended and the owner's release is never woken.
    @Test func suspensionStaysWhileOnlyRequestsItNeverRefusedAreAnswered() async throws {
        // Arrange
        let rig = try SenderRig()
        rig.base.script([
            .refuse(.suspended), .answer(Self.whoamiBody), .answer(#"{"event_id":"$a:fabric.test"}"#), .answer(#"{"event_id":"$r:fabric.test"}"#),
            .answer(#"{"event_id":"$x:fabric.test"}"#),
        ])
        _ = try? await rig.send(Self.send(in: Self.refusedRoom))

        // Act
        _ = try await rig.read(GetTokenOwner())
        _ = try await rig.send(Self.send(in: Self.adminRoom))
        _ = try await rig.send(RedactEvent(roomId: Self.refusedRoom, eventId: try EventId("$own:fabric.test"), txnId: .generate()))
        _ = try await rig.send(SendMessage(roomId: Self.refusedRoom, eventType: try EventType("m.reaction"), txnId: .generate(), content: JSONObject()))

        // Assert
        #expect(rig.watch.current == .restricted(.suspended))
        #expect(rig.watch.lifts.generation == 0)
    }

    /// A send that began before the server refused another send of the same kind, and is answered only after that
    /// refusal, may have been taken before the suspension, so it lifts nothing; a send begun after the refusal does.
    @Test func sendBegunBeforeTheRefusalProvesNoSuspensionLift() async throws {
        // Arrange
        let rig = try SenderRig()
        rig.base.script([.hold, .refuse(.suspended), .answer(#"{"event_id":"$later:fabric.test"}"#)])
        let early = Task { try await rig.send(Self.send(in: Self.refusedRoom)) }
        await rig.base.held()
        _ = try? await rig.send(Self.send(in: Self.refusedRoom))

        // Act
        rig.base.release(#"{"event_id":"$early:fabric.test"}"#)
        _ = try await early.value
        let afterEarly = rig.watch.current
        _ = try await rig.send(Self.send(in: Self.refusedRoom))

        // Assert
        #expect(afterEarly == .restricted(.suspended))
        #expect(rig.watch.current == .unrestricted)
        #expect(rig.watch.lifts.generation == 1)
    }

    /// A long poll that began before the server answered another request `401 M_USER_LOCKED` and is answered after it
    /// proves nothing about the lock; the first authenticated request begun after the lock that is answered lifts it.
    @Test func requestBegunBeforeTheLockProvesNoLockLift() async throws {
        // Arrange
        let rig = try SenderRig()
        rig.base.script([.hold, .refuse(.locked), .answer(Self.whoamiBody)])
        let early = Task { try await rig.read(GetTokenOwner()) }
        await rig.base.held()
        _ = try? await rig.send(Self.send(in: Self.refusedRoom))

        // Act
        rig.base.release(Self.whoamiBody)
        _ = try await early.value
        let afterEarly = rig.watch.current
        _ = try await rig.read(GetTokenOwner())

        // Assert
        #expect(afterEarly == .restricted(.locked))
        #expect(rig.watch.current == .unrestricted)
        #expect(rig.watch.lifts.generation == 1)
    }

    /// When the owner's probe's own request already proved the suspension lifted, the probe's success signals nothing
    /// more; a probe of work an earlier process parked, with no restriction learned here, still signals its lift once.
    @Test func probeSignalsALiftOnlyWhenNothingProvedItDuringTheProbe() async throws {
        // Arrange
        let rig = try SenderRig()
        let fresh = AccountRestrictionWatch(account: rig.account)
        rig.base.script([.refuse(.suspended), .answer(#"{"event_id":"$probe:fabric.test"}"#)])
        _ = try? await rig.send(Self.send(in: Self.refusedRoom))
        let probe = rig.watch.begin()
        _ = try await rig.send(Self.send(in: Self.refusedRoom))
        let earlier = fresh.begin()

        // Act
        rig.watch.probeSucceeded(released: [IntentID.random()], began: probe)
        fresh.probeSucceeded(released: [IntentID.random()], began: earlier)

        // Assert
        #expect(rig.watch.current == .unrestricted)
        #expect(rig.watch.lifts.generation == 1)
        #expect(fresh.lifts.generation == 1)
    }

    /// The signals `signals` received so far: `watch` is then told of a lock, whose `restricted` signal it publishes
    /// whatever it knew, and every signal before that one is returned, so the read never waits for a signal that may
    /// not come.
    static func signals(_ signals: TrackedStream<AccountRestrictionSignal>, of watch: AccountRestrictionWatch) async -> [AccountRestrictionSignal] {
        watch.refused(.locked, reason: nil, kind: AccountRequestKind(of: GetTokenOwner()))
        var published: [AccountRestrictionSignal] = []
        for await signal in signals {
            guard signal != .restricted(watch.account, .locked, reason: nil) else {
                break
            }
            published.append(signal)
        }
        return published
    }

    /// A text message into `room`, with a new transaction ID.
    static func send(in room: RoomId) -> SendMessage {
        SendMessage(roomId: room, eventType: message, txnId: .generate(), content: JSONObject())
    }

    /// The server's `/whoami` answer.
    static let whoamiBody = #"{"user_id":"@alice:fabric.test"}"#
}

/// The production sender over a scripted coordinator, reporting to a fresh watch.
private struct SenderRig {
    /// The watched account.
    let account: AccountKey
    /// The scripted coordinator.
    let base: ScriptedCoordinator
    /// The watch under test.
    let watch: AccountRestrictionWatch
    /// The sender under test.
    let sender: AccountSender

    /// A rig with an empty script.
    init() throws {
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        base = ScriptedCoordinator()
        watch = AccountRestrictionWatch(account: account)
        let time = ManualTimeSource()
        sender = AccountSender(
            base: base, clock: ObservedHomeserverClock(continuous: time.continuous),
            estimate: ServerClockEstimate(time: time.timeSource), restrictions: watch,
            limits: ResourceLimitWatch(account: account))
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

/// One scripted answer of the coordinator.
private enum ScriptedAnswer: Sendable {
    /// Refused with the restriction.
    case refuse(AccountRestriction)
    /// Answered `200` with the body.
    case answer(String)
    /// Held until the test releases it with a body.
    case hold
}

/// A coordinator answering requests from a script, in the order they arrive.
private final class ScriptedCoordinator: RequestSender, Sendable {
    /// The answers not yet given, the held request and whether one arrived.
    private let state = Mutex(ScriptState())
    /// Advanced when a request is held.
    private let holding = WakeSignal()

    /// Replaces the script.
    func script(_ answers: [ScriptedAnswer]) {
        state.withLock { $0.answers = answers }
    }

    /// Returns once a request is held.
    func held() async {
        await holding.wait(since: 0)
    }

    /// Answers the held request `200` with `body`.
    func release(_ body: String) {
        let waiter = state.withLock { state -> CheckedContinuation<String, Never>? in
            defer { state.held = nil }
            return state.held
        }
        waiter?.resume(returning: body)
    }

    /// Answers from the script.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let answer = state.withLock { state -> ScriptedAnswer in
            state.answers.isEmpty ? .refuse(.locked) : state.answers.removeFirst()
        }
        let body: String
        switch answer {
        case .refuse(let restriction):
            throw .authentication(.accountRestricted(restriction, reason: nil))
        case .answer(let text):
            body = text
        case .hold:
            body = await withCheckedContinuation { continuation in
                state.withLock { $0.held = continuation }
                holding.notify()
            }
        }
        do throws(ResponseDecodingError) {
            let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(body.utf8))))
            return Received(value: value, receivedAt: ManualClock().continuousInstant, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.trace, attempt: 1))
        } catch {
            throw .protocolViolation(error)
        }
    }

    /// The same script.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// The coordinator's script state.
private struct ScriptState {
    /// The answers not yet given.
    var answers: [ScriptedAnswer] = []
    /// The held request's continuation.
    var held: CheckedContinuation<String, Never>?
}
