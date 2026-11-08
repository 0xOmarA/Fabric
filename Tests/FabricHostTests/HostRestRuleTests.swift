import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// The rest rule of the hosts composed in the test process (`HostRestRule`, CR-W13-168): a host counts as settled while
/// its requests are on the wire, so at every rest its harness reaches (a `settle` or `advanceClock` line's answer, a
/// settle or advance through `ComposedHost.quiescence`, the settle after a quit: `RunningHost.quit()`,
/// `ComposedHost.settleAfterQuit`, `StartedMember.settleAfterQuit`) the exchanges its coordinator has on the wire must
/// be exactly the requests the homeserver holds of its wire. Each test holds the account's `/sync` at a
/// gate between the coordinator and the wire that no activity tracks (`HandOffGate`), as an untracked hand-off would:
/// the host reads settled with one exchange more on the wire than the server holds, and the rule finds it. The
/// expected counts are read relative to the server's parked requests right after the rest, so a request the server
/// parks for its own reasons cannot make a test depend on timing.
@Suite(.scratchDirectory)
struct HostRestRuleTests {
    /// The path the gate holds: the account's sync, which the owner sends without any answer once it owns the account.
    static let sync = "/_matrix/client/v3/sync"

    /// A host whose `/sync` the gate holds answers `settle` and `advanceClock` `ok`, and each answer breaks the rule with
    /// exactly one exchange on the wire more than the server holds; once the gate sends the request on, the next
    /// `settle` holds the rule with every exchange on the wire parked at the server, and so does the settle after the
    /// quit.
    @Test func settlingLinesWithARequestHeldBeforeTheWireBreakTheRestRule() async throws {
        // Arrange
        let gate = HandOffGate()
        gate.close(holding: Self.sync)
        let breaches = RestBreaches()
        let host = try await ComposedHost.build(
            named: "rest-rule-lines", HostSettleTests.manualApp, reporting: .kept(breaches), handOff: { gate.transport(over: $0) })
        let running = try await host.running()
        _ = try await HostSettleTests.provision(running)

        // Act
        let settled = await running.send("settle")
        let parkedAtSettle = host.server.parked.count
        let advanced = await running.send("advanceClock", ["milliseconds": 1])
        let parkedAtAdvance = host.server.parked.count
        let held = gate.heldCount
        let released = gate.open()
        let again = await running.send("settle")
        let parkedAgain = host.server.parked.map(\.request.path)
        let matched = host.rule.reading
        await running.quit()

        // Assert
        #expect(settled[member: "ok"] == true)
        #expect(advanced[member: "ok"] == true)
        #expect(held == 1)
        #expect(released == 1)
        #expect(again[member: "ok"] == true)
        #expect(
            breaches.recorded == [
                RestBreach(moment: "the settle line", exchanges: HostExchanges(onTheWire: parkedAtSettle + 1, heldByServer: parkedAtSettle)),
                RestBreach(moment: "the advanceClock line", exchanges: HostExchanges(onTheWire: parkedAtAdvance + 1, heldByServer: parkedAtAdvance)),
            ])
        #expect(matched == HostExchanges(onTheWire: parkedAgain.count, heldByServer: parkedAgain.count))
        #expect(parkedAgain.contains(Self.sync))
    }

    /// A settle and an advance through the host's quiescence, as a test's own world settles, throw `exchangesUnmatched`
    /// with both counts while the gate holds the `/sync`; once it sent the request on, the settle returns.
    @Test func settleAndAdvanceThroughTheHostsQuiescenceThrowWhileARequestIsHeldBeforeTheWire() async throws {
        // Arrange
        let gate = HandOffGate()
        gate.close(holding: Self.sync)
        let host = try await ComposedHost.build(named: "rest-rule-quiescence", HostSettleTests.manualApp, handOff: { gate.transport(over: $0) })
        let running = try await host.running()
        _ = try await HostSettleTests.provision(running)
        let quiescence = try host.quiescence

        // Act
        let settled = await Self.outcome { () async throws(ComposedHostFailure) in try await quiescence.settle(untilExchanges: nil) }
        let parkedAtSettle = host.server.parked.count
        let advanced = await Self.outcome { () async throws(ComposedHostFailure) in try await quiescence.advance(by: .milliseconds(1), asleep: false) }
        let parkedAtAdvance = host.server.parked.count
        _ = gate.open()
        let afterOpen = await Self.outcome { () async throws(ComposedHostFailure) in try await quiescence.settle(untilExchanges: nil) }
        await running.quit()

        // Assert
        #expect(settled == .failed(.exchangesUnmatched(HostExchanges(onTheWire: parkedAtSettle + 1, heldByServer: parkedAtSettle))))
        #expect(advanced == .failed(.exchangesUnmatched(HostExchanges(onTheWire: parkedAtAdvance + 1, heldByServer: parkedAtAdvance))))
        #expect(afterOpen == .rested)
    }

    /// A quit while the gate holds the `/sync`: the runtime ends with the held exchange still on the wire and nothing
    /// held by the server, and the settle after the quit breaks the rule with exactly that; once the gate lets the
    /// cancelled request go on, it is withdrawn and nothing is on the wire.
    @Test func settleAfterAQuitThatLeftARequestHeldBeforeTheWireBreaksTheRestRule() async throws {
        // Arrange
        let gate = HandOffGate()
        gate.close(holding: Self.sync)
        let breaches = RestBreaches()
        let host = try await ComposedHost.build(
            named: "rest-rule-quit", HostSettleTests.manualApp, reporting: .kept(breaches), handOff: { gate.transport(over: $0) })
        let running = try await host.running()
        _ = try await HostSettleTests.provision(running)
        _ = await running.send("settle")

        // Act
        await running.quit()
        let released = gate.open()
        await host.settleAfterQuit()
        let afterRelease = host.rule.reading

        // Assert
        #expect(breaches.recorded.map(\.moment) == ["the settle line", "the runtime's quit"])
        #expect(breaches.recorded.last?.exchanges == HostExchanges(onTheWire: 1, heldByServer: 0))
        #expect(released == 1)
        #expect(afterRelease == HostExchanges(onTheWire: 0, heldByServer: 0))
    }

    /// The settle after a quit that a test drives itself (the runtime's quit and its run's end, then
    /// `ComposedHost.settleAfterQuit`, as the composition worlds stop) holds the rule there: with the `/sync` still at the
    /// gate, the quit left that exchange on the wire and nothing of the host's at the server, so the settle records a
    /// breach of exactly one on the wire and none held; once the gate lets the cancelled request go on, the server
    /// withdraws it, and the next settle after the quit finds nothing on the wire.
    @Test func settleAfterAQuitTheTestDroveWithARequestStillHeldBeforeTheWireBreaksTheRestRule() async throws {
        // Arrange
        let gate = HandOffGate()
        gate.close(holding: Self.sync)
        let breaches = RestBreaches()
        let host = try await ComposedHost.build(
            named: "rest-rule-settle-after-quit", HostSettleTests.manualApp, reporting: .kept(breaches), handOff: { gate.transport(over: $0) })
        let running = try await host.running()
        _ = try await HostSettleTests.provision(running)
        _ = await running.send("settle")
        await running.runtime.quit(.terminating)
        await running.task.value

        // Act
        await host.settleAfterQuit()
        let atTheQuit = breaches.recorded
        let released = gate.open()
        await host.settleAfterQuit()

        // Assert
        #expect(atTheQuit.map(\.moment) == ["the settle line", "the settle after the quit"])
        #expect(atTheQuit.last?.exchanges == HostExchanges(onTheWire: 1, heldByServer: 0))
        #expect(released == 1)
        #expect(breaches.recorded == atTheQuit)
        #expect(host.rule.reading == HostExchanges(onTheWire: 0, heldByServer: 0))
    }

    /// A rig member's settle after it quit holds the rule there: with its `/sync` still at the gate, its quit left that
    /// exchange on the wire and nothing of its at the server, so `StartedMember.settleAfterQuit` records a breach of
    /// exactly one on the wire and none held; once the gate lets the cancelled request go on, the next settle after the
    /// quit finds nothing on the wire.
    @Test func memberSettleAfterItsQuitWithARequestStillHeldBeforeItsWireBreaksTheRestRule() async throws {
        // Arrange
        let gate = HandOffGate()
        gate.close(holding: Self.sync)
        let breaches = RestBreaches()
        let rig = try MemberRig(named: "rest-rule-member-quit")
        let member = try await rig.start(
            .app, as: ProcessIdentity(pid: 90_052, instance: .drawn()), reporting: .kept(breaches), handOff: { gate.transport(over: $0) })
        let run = member.time.activity.root("test.member") { await member.member.run() }
        let provisioned = await member.send(
            "provision", ["user": "@alice:fabric.test", "device": "ALICEDEV", "accessToken": "token-a", "homeserver": .string(MemberRig.homeserver)])
        _ = await member.send("settle")
        await member.member.quit()
        _ = await run.value

        // Act
        await member.settleAfterQuit()
        let atTheQuit = breaches.recorded
        let released = gate.open()
        await member.settleAfterQuit()

        // Assert
        #expect(provisioned[member: "ok"] == true)
        #expect(atTheQuit.map(\.moment) == ["the settle line", "the member's quit"])
        #expect(atTheQuit.last?.exchanges == HostExchanges(onTheWire: 1, heldByServer: 0))
        #expect(released == 1)
        #expect(breaches.recorded == atTheQuit)
        #expect(member.rule.reading == HostExchanges(onTheWire: 0, heldByServer: 0))
    }

    /// A rig member whose `/sync` the gate holds answers `settle` `ok` and breaks the rule with one exchange on the wire
    /// more than the server holds of its wire; once the gate sends the request on, the next `settle` holds it.
    @Test func memberSettleLineWithARequestHeldBeforeItsWireBreaksTheRestRule() async throws {
        // Arrange
        let gate = HandOffGate()
        gate.close(holding: Self.sync)
        let breaches = RestBreaches()
        let rig = try MemberRig(named: "rest-rule-member")
        let member = try await rig.start(
            .app, as: ProcessIdentity(pid: 90_051, instance: .drawn()), reporting: .kept(breaches), handOff: { gate.transport(over: $0) })
        let run = member.time.activity.root("test.member") { await member.member.run() }
        let provisioned = await member.send(
            "provision", ["user": "@alice:fabric.test", "device": "ALICEDEV", "accessToken": "token-a", "homeserver": .string(MemberRig.homeserver)])

        // Act
        let settled = await member.send("settle")
        let parked = rig.server.parked.count
        let released = gate.open()
        let again = await member.send("settle")
        let matched = member.rule.reading
        await member.member.quit()
        _ = await run.value
        await member.settleAfterQuit()

        // Assert
        #expect(provisioned[member: "ok"] == true)
        #expect(settled[member: "ok"] == true)
        #expect(released == 1)
        #expect(again[member: "ok"] == true)
        #expect(breaches.recorded == [RestBreach(moment: "the settle line", exchanges: HostExchanges(onTheWire: parked + 1, heldByServer: parked))])
        #expect(matched.isMatched)
        #expect(matched.onTheWire > 0)
    }

    /// How `operation`, a settle or advance of the host, ended.
    static func outcome(_ operation: () async throws(ComposedHostFailure) -> Void) async -> RestOutcome {
        do throws(ComposedHostFailure) {
            try await operation()
            return .rested
        } catch {
            return .failed(error)
        }
    }
}

/// How a settle or advance of a composed host ended.
enum RestOutcome: Equatable {
    /// It returned with the rest rule held.
    case rested
    /// It threw.
    case failed(ComposedHostFailure)
}
