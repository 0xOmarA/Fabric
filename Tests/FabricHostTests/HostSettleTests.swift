import FabricAPI
import FabricCore
@testable import FabricHost
import FabricJSON
import FabricNet
import FabricNotify
import FabricRuntime
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Synchronization
import Testing

/// A manual host's `settle` and `advanceClock` answer once everything a stimulus set in motion has reached its next
/// wait (PN 4.4; backbone 3.7), through the production composition of `FabricHost` over an in-process homeserver.
@Suite(.scratchDirectory)
struct HostSettleTests {
    /// The command line of a manual app host whose boot session is fixed, so the custody check reads the same session
    /// on every run.
    static let manualApp = ["--host-role", "app", "--clock", "manual", "--signals", "relay", "--boot-session", "0123456789abcdef0123456789abcdef"]

    /// A provisioned account is acquired, its first pass reconciles and its requests go out, all without the clock
    /// moving: `settle` answers once that is done, so the reconciler it reports right after is settled with its safety
    /// pass the full interval away, and its `exchangesInFlight` and the census's in-flight count are the requests the
    /// homeserver holds.
    @Test func settleAnswersOnceTheProvisionedAccountIsOwnedAndItsReconcilerSettled() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "settle-owned", Self.manualApp)
        let running = try await host.running()
        let account = try await Self.provision(running)

        // Act
        let settled = await running.send("settle")
        let reconciler = await running.send("reconciler", ["account": account])
        let census = await running.send("census")
        let parked = host.server.parked.map(\.request.path)
        await running.quit()

        // Assert
        #expect(settled[member: "ok"] == true)
        #expect(reconciler[member: "result"][member: "state"] == "settled")
        #expect(reconciler[member: "result"][member: "timedPassInMilliseconds"] == 300_000)
        #expect(parked.contains("/_matrix/client/v3/sync"))
        #expect(settled[member: "result"][member: "exchangesInFlight"] == .number(JSONNumber(Int64(parked.count))))
        #expect(census[member: "result"][member: "counts"][member: "live(net.inFlight)"] == .number(JSONNumber(Int64(parked.count))))
        #expect(settled[member: "result"][member: "running"] == [])
        #expect(settled[member: "result"][member: "continuous"] == 0)
    }

    /// The owner's reconciler waits for its safety pass on the host's suspending clock: an advance of one millisecond
    /// short of the safety interval leaves it waiting with that millisecond to go, and the advance that reaches it runs
    /// the pass, which `advanceClock` answers only after the pass parked the reconciler for the next interval.
    @Test func reconcilerSafetyPassRunsOnlyWhenAnAdvanceReachesItAndTheAdvanceAnswersAfterIt() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "settle-pass", Self.manualApp)
        let running = try await host.running()
        let account = try await Self.provision(running)
        _ = await running.send("settle")
        let interval = PresentationReconciler.safetyInterval / .milliseconds(1)

        // Act
        let short = await running.send("advanceClock", ["milliseconds": .number(JSONNumber(Int64(interval - 1)))])
        let afterShort = await running.send("reconciler", ["account": account])
        let reached = await running.send("advanceClock", ["milliseconds": 1])
        let afterPass = await running.send("reconciler", ["account": account])
        await running.quit()

        // Assert
        #expect(short[member: "result"][member: "suspending"] == .number(JSONNumber(Int64(interval - 1))))
        #expect(afterShort[member: "result"][member: "state"] == "settled")
        #expect(afterShort[member: "result"][member: "timedPassInMilliseconds"] == 1)
        #expect(reached[member: "result"][member: "suspending"] == .number(JSONNumber(Int64(interval))))
        #expect(reached[member: "result"][member: "running"] == [])
        #expect(afterPass[member: "result"][member: "state"] == "settled")
        #expect(afterPass[member: "result"][member: "timedPassInMilliseconds"] == .number(JSONNumber(Int64(interval))))
    }

    /// `settle {untilExchanges: 0}` while a request is on the wire waits for the exchange to leave the wire and for its
    /// caller to finish with the answer: the scripted response is delivered only once the wait began, and when `settle`
    /// returns the caller has read it and nothing is in flight, where a plain `settle` a moment earlier answered at once
    /// with the request still on the wire.
    @Test func settleUntilNoExchangesWaitsForAScriptedResponseToBeConsumed() async throws {
        // Arrange
        let host = try await ComposedHost.build(named: "settle-exchanges", Self.manualApp)
        let manual = try host.manual
        let consumed = Mutex<[String]>([])
        let coordinator = host.environment.coordinator
        let homeserver = try HomeserverURL(validating: ComposedHost.homeserver)
        let read = manual.activity.root("test.read") {
            let versions = try? await coordinator.read(
                GetVersions(), scope: .anonymous(homeserver), options: ReadOptions(base: SendOptions(trace: .random())))
            consumed.withLock { $0 = versions?.value.versions ?? [] }
        }
        _ = await host.server.awaitRequest(Self.versions)
        let delivering = DeliveringExchanges(exchanges: host.environment.exchanges) {
            _ = host.server.answer(Self.versions, with: .ok(["versions": ["v1.11"]]))
        }
        let quiescence = HostQuiescence(time: manual, exchanges: delivering)
        try await quiescence.settle(untilExchanges: nil)
        let plain = quiescence.reading

        // Act
        try await quiescence.settle(untilExchanges: 0)
        let settled = quiescence.reading
        let seen = consumed.withLock { $0 }
        await read.value

        // Assert
        #expect(plain[member: "exchangesInFlight"] == 1)
        #expect(delivering.waits == 1)
        #expect(seen == ["v1.11"])
        #expect(settled[member: "exchangesInFlight"] == 0)
        #expect(settled[member: "running"] == [])
    }

    /// A timer an advance wakes starts a local external wait (a Keychain lane, whose answer comes without any stimulus):
    /// `advanceClock` does not answer while the lane runs, where the manual source's own advance has already returned
    /// at quiescence. Cancelled while the lane is pending, the advance fails as still settling; once the lane answers
    /// and its task ends, the host settles with nothing running.
    @Test func advanceAnswersOnlyAfterALocalExternalWaitItsTimerStartedHasEnded() async throws {
        // Arrange
        let manual = ManualTimeSource()
        let lanes = Mutex<[TrackedResumer<Void, Never>]>([])
        let (registered, registering) = AsyncStream<Void>.makeStream()
        let timer = manual.activity.root("test.timer") {
            try? await OpenedClock.continuous(of: manual.timeSource).sleep(for: .seconds(1))
            await ExternalWait.wait(on: "keychain.lane") { (resumer: TrackedResumer<Void, Never>) in
                lanes.withLock { $0.append(resumer) }
                registering.yield()
            }
        }
        await manual.settle()
        let quiescence = HostQuiescence(time: manual, exchanges: NoExchanges())

        // Act
        let advancing = Task { () async -> ControlFailure? in
            do throws(ControlFailure) {
                try await quiescence.advance(by: .seconds(1), asleep: false)
                return nil
            } catch {
                return error
            }
        }
        for await _ in registered {
            break
        }
        advancing.cancel()
        let failure = await advancing.value
        lanes.withLock { $0 }.forEach { _ = $0.resume(returning: ()) }
        await timer.value
        try await quiescence.settle(untilExchanges: nil)
        let settled = quiescence.reading

        // Assert
        #expect(failure == .hostFailure("settle was cancelled"))
        #expect(settled[member: "continuous"] == 1_000)
        #expect(settled[member: "running"] == [])
        #expect(manual.activity.snapshot?.external == [])
    }

    /// The homeserver's `/versions`.
    static let versions = RequestPattern(.get, "/_matrix/client/versions")

    /// Provisions `@alice:fabric.test` through the `provision` line and returns its account.
    static func provision(_ running: RunningHost) async throws -> JSONValue {
        let answer = await running.send(
            "provision", ["user": "@alice:fabric.test", "device": "ALICEDEV", "accessToken": "token-a", "homeserver": .string(ComposedHost.homeserver)])
        let account = answer[member: "result"][member: "account"]
        guard case .string = account else {
            throw ComposedHostFailure.refused(answer)
        }
        return account
    }
}

/// The coordinator's exchange count, whose first wait for the count to fall first delivers a scripted response: the
/// response arrives exactly while `settle` waits for it, as a server's answer arrives while a host waits.
private final class DeliveringExchanges: ExchangeCount {
    /// The coordinator's count.
    private let exchanges: LiveCounter
    /// Delivers the response.
    private let deliver: @Sendable () -> Void
    /// The waits so far.
    private let waited = Mutex(0)

    /// A count over `exchanges` that runs `deliver` at its first wait.
    init(exchanges: LiveCounter, deliver: @escaping @Sendable () -> Void) {
        self.exchanges = exchanges
        self.deliver = deliver
    }

    /// The waits so far.
    var waits: Int {
        waited.withLock { $0 }
    }

    /// The exchanges on the wire now.
    var current: Int {
        exchanges.current
    }

    /// Delivers the response at the first call, then waits on the coordinator's count.
    func untilLive(atMost limit: Int) async -> ActivityWaitEnd {
        let first = waited.withLock { count -> Bool in
            count += 1
            return count == 1
        }
        if first {
            deliver()
        }
        return await exchanges.untilLive(atMost: limit)
    }
}

/// A coordinator with nothing on the wire, for the quiescence of a source no host composed.
private struct NoExchanges: ExchangeCount {
    /// Nothing is on the wire.
    var current: Int {
        0
    }

    /// Nothing is on the wire, so any limit holds at once.
    func untilLive(atMost limit: Int) async -> ActivityWaitEnd {
        .reached
    }
}
