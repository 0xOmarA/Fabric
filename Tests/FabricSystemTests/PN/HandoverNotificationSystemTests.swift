import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Notifications across owner changes, kills and crash points (PN 1.3, 1.7.5, 1.8.3, 1.8.4; PN-S3, PN-S4, PN-S7,
/// PN-S55, C3): every expected identifier presented once, whichever process decided and whichever added it.
@Suite(.serialized, .scratchDirectory)
struct HandoverNotificationSystemTests {
    /// PN-S7: thirty messages arrive while Fabric is offline, so the reconnecting batch is limited and its gap holds ten
    /// of them; the owner is killed once the gap's notification work is committed and before its fill completes (the
    /// fill's `/messages` request swallowed, or held in flight), and a fresh owner finishes: each of the thirty events
    /// has exactly one candidate, all thirty are notified individually or in a summary, and no identifier is added twice
    /// with an alert.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: GapCrash.allCases)
    func limitedLiveBatchGapIsEvaluatedAfterCrash(crash: GapCrash) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("gap", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let store = StoreRows(account, in: scenario)
            let network = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-s7", to: room) }
            let events = try await bob.sendBurst(30, prefix: "s7", to: room)
            let rule = try await scenario.proxy.addRule(ProxyMatch(path: "/messages$"), crash.fault)

            // Act
            try await network.end(waking: [agent])
            try await eventually("the gap's notification work is committed", timeout: .seconds(60), interval: .milliseconds(50)) {
                (try? store.gapWorkCount()) ?? 0 > 0
            }
            try await crash.waitUntilReady(scenario)
            try await agent.kill()
            try await scenario.proxy.removeRule(rule)
            _ = try await scenario.proxy.release()
            let next = try await scenario.launch(.agent)
            try await next.waitForOwning(account.key)
            try await scenario.waitForPlaced(events, account: account, through: next)
            try await eventually("every gap event is decided", timeout: .seconds(90), interval: .milliseconds(200)) {
                try store.notifiedCount(of: events) == 30 && store.gapWorkCount() == 0
            }
            let candidates = try store.candidateCount(of: events)
            let adds = try CenterRecords(file: scenario.center).adds().filter { $0.kind == .event }

            // Assert
            #expect(candidates == 30)
            #expect(try store.notifiedCount(of: events) == 30)
            #expect(Dictionary(grouping: adds.alerting, by: \.request.identifier).values.allSatisfy { $0.count == 1 })
        }
    }
}

/// How PN-S7 stops the gap fill before the owner is killed.
enum GapCrash: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The fill's request never reaches the server (the kill falls after the gap work, before any page).
    case beforeFill
    /// The fill's request reached the server and its answer is held (the kill falls in the middle of the fill).
    case midFill

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The proxy fault on `/messages`.
    var fault: ProxyFault {
        switch self {
        case .beforeFill: .blackHole
        case .midFill: .hold(name: "s7-fill", until: .release)
        }
    }

    /// Waits until the fill's request is in the proxy.
    func waitUntilReady(_ scenario: SystemScenario) async throws {
        try await eventually("the fill's request reaches the proxy", timeout: .seconds(60), interval: .milliseconds(50)) {
            let pending = try await scenario.proxy.pending()
            switch self {
            case .beforeFill: return pending.blackHoles > 0
            case .midFill: return !pending.holds.isEmpty
            }
        }
    }
}
