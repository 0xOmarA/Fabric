import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// AA-B3 (agent access 14) as a counted test: what pending waits cost an idle agent access server, read as the host's
/// sleepers by label on its manual clocks, never as CPU, which `AgentAccessLoadReportTests` reports (`access.waiting`).
/// The server is the production composition (`CompositionWorld`), its connections in-process, so a settle sees every
/// task a call starts.
@Suite(.scratchDirectory)
struct PendingWaitCountTests {
    /// AA-B3 `pendingWaitsWakeOnlyForTheirDeadlinesAndKeepAlives`: four connections of an approved client each send
    /// `wait_for_events` of 50 seconds with a progress token, and the waits add only their deadlines and their
    /// keep-alives to the host's clocks: each its own deadline 50 seconds away, its call's outer deadline (step 13, 115
    /// seconds) and its keep-alive 25 seconds away (8.5), and the calls together one demand window of the account (2.4,
    /// 120 seconds). Advanced to exactly the waits' deadline, each wait has written one progress notification, its
    /// keep-alive at 25 seconds numbered 1 (none at 50, the deadline itself), and answers `timeout` with no event; no
    /// call deadline or keep-alive is left. The other sleepers belong to the account's sync and move with its phase, so
    /// only the ones the waits added are compared.
    @Test func pendingWaitsWakeOnlyForTheirDeadlinesAndKeepAlives() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "pending-waits")
        let serving = try await world.serve()
        let first = try await world.approvedConnection(on: serving, scope: "read").client
        var clients = [first]
        for _ in 1..<4 {
            let connection = serving.listener.open(clientNamed: CompositionWorld.client)
            _ = await connection.initialize()
            clients.append(connection)
        }
        try await world.settle()
        let before = Self.sleepers(world)

        // Act
        for (number, client) in clients.enumerated() {
            client.send(Self.wait(id: 100 + number))
        }
        try await world.settle()
        let waiting = Self.sleepers(world)
        try await world.host.quiescence.advance(by: .seconds(50), asleep: false)
        var answers: [JSONValue] = []
        var progress: [JSONValue] = []
        for (number, client) in clients.enumerated() {
            while let line = await client.nextLine() {
                if line[member: "method"] == "notifications/progress" {
                    progress.append(line[member: "params"])
                } else if line[member: "id"] == .number(JSONNumber(100 + number)) {
                    answers.append(line[member: "result"][member: "structuredContent"])
                    break
                }
            }
        }
        try await world.settle()
        let after = Self.sleepers(world)
        await world.stop(serving)

        // Assert
        let added = Self.difference(waiting, minus: before)
        let keepAlives = added.filter { $0.hasSuffix(" in \(Duration.seconds(25))") }
        #expect(
            added.filter { !keepAlives.contains($0) }
                == Array(repeating: "access.call.body.deadline on continuous in \(Duration.seconds(50))", count: 4)
                + Array(repeating: "access.call.deadline on continuous in \(Duration.seconds(115))", count: 4)
                + ["access.demand.calls on continuous in \(Duration.seconds(120))"], "\(added)")
        #expect(keepAlives.count == 4, "\(added)")
        #expect(Set(keepAlives).count == 1, "\(keepAlives)")
        #expect(Self.difference(before, minus: waiting) == [])
        #expect(answers.map { $0[member: "outcome"] } == Array(repeating: .string("timeout"), count: 4))
        #expect(answers.map { $0[member: "events"] } == Array(repeating: .array([]), count: 4))
        #expect(progress.map { $0[member: "progress"] } == Array(repeating: JSONValue.number(JSONNumber(Int64(1))), count: 4), "\(progress)")
        #expect(progress.map { $0[member: "message"] } == Array(repeating: .string("Still waiting for events."), count: 4))
        #expect(after.filter { $0.hasPrefix("access.call") || keepAlives.contains($0) } == [], "\(after)")
    }

    /// A wait whose request carries no progress token gets no keep-alive (8.5): its call adds its deadline and its
    /// call's outer deadline and no timer of 25 seconds, and it answers at its deadline with no progress notification.
    @Test func waitWithoutAProgressTokenKeepsNoTimer() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "untokened-wait")
        let serving = try await world.serve()
        let client = try await world.approvedConnection(on: serving, scope: "read").client
        try await world.settle()
        let before = Self.sleepers(world)

        // Act
        client.send(Self.wait(id: 100, token: false))
        try await world.settle()
        let waiting = Self.sleepers(world)
        try await world.host.quiescence.advance(by: .seconds(50), asleep: false)
        var progress = 0
        var answer: JSONValue = .null
        while let line = await client.nextLine() {
            if line[member: "method"] == "notifications/progress" {
                progress += 1
            } else if line[member: "id"] == .number(JSONNumber(100)) {
                answer = line[member: "result"][member: "structuredContent"]
                break
            }
        }
        await world.stop(serving)

        // Assert
        let added = Self.difference(waiting, minus: before)
        #expect(added.filter { $0.hasSuffix(" in \(Duration.seconds(25))") } == [], "\(added)")
        #expect(added.contains("access.call.body.deadline on continuous in \(Duration.seconds(50))"), "\(added)")
        #expect(answer[member: "outcome"] == .string("timeout"))
        #expect(progress == 0)
    }

    /// A `wait_for_events` of 50 seconds, with a progress token unless `token` is false, as request `id`.
    static func wait(id: Int, token: Bool = true) -> String {
        let meta = token ? #","_meta":{"progressToken":"wait-\#(id)"}"# : ""
        return #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"wait_for_events","arguments":{"timeout_seconds":50}\#(meta)}}"#
    }

    /// The host's sleepers as `label on clock in distance`, sorted.
    static func sleepers(_ world: CompositionWorld) -> [String] {
        let time = world.manual
        let continuous = time.continuous.now.offset
        let suspending = time.suspending.now.offset
        return time.sleepers.map { sleeper in
            let now: Duration =
                switch sleeper.clock {
                case .continuous: continuous
                case .suspending: suspending
                }
            return "\(sleeper.label ?? "untracked task") on \(sleeper.clock) in \(sleeper.deadline - now)"
        }.sorted()
    }

    /// `lhs` without one of each entry of `rhs`, as multisets.
    static func difference(_ lhs: [String], minus rhs: [String]) -> [String] {
        var left = lhs
        for entry in rhs {
            if let index = left.firstIndex(of: entry) {
                left.remove(at: index)
            }
        }
        return left
    }

}
