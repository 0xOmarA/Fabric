import FabricCore
import FabricTestHarness
import Foundation

/// The `messages_missing` trigger (agent access 17.6, 8.2): a limited sync in the muted room. The owner's listener
/// holds its next `/sync` continuation (a delay before it is forwarded, on the listener's own clock, which nothing else
/// moves) while bob sends more messages into the muted room than the sync filter's timeline limit; the listener's clock
/// then moves past the delay, so tuwunel answers that one sync with only the newest messages and `limited: true`, and
/// Fabric places a gap after the room's notification horizon. A muted room's gap is filled by the journal's own gap
/// work, not by PN's, so the messages behind it arrive only after `messages_missing` told a waiter they may be missing.
///
/// It is not an `EventTrigger` case: the route suites that run every trigger expect one event of its kind per trigger
/// and a fence message after it, while this one produces a gap and the messages around it. `KitCoverage` counts it.
enum GapTrigger {
    /// The kind it produces.
    static let kind = "messages_missing"
    /// The live timeline limit of Fabric's sync filter (`SyncFilterLimits.liveCount`, DC 6.2).
    static let timelineLimit = 20
    /// How long the listener holds the sync: longer than anything else in the scenario waits, so only the trigger's
    /// own advance forwards it.
    static let hold: Duration = .seconds(3_600)
}

/// What one `messages_missing` trigger did at the server.
struct MutedRoomGap: Sendable {
    /// The muted room.
    let room: RoomId
    /// Bob's messages in it, oldest first: the first ends the owner's parked long poll and arrives live; of the rest,
    /// only the newest `GapTrigger.timelineLimit` arrive in the limited sync, and the oldest of them stays behind the gap.
    let sent: [EventId]

    /// The messages the limited sync left behind its gap.
    var behindTheGap: [EventId] {
        Array(sent.dropFirst().dropLast(GapTrigger.timelineLimit))
    }
}

extension MCPScenario {
    /// Fires the `messages_missing` trigger once: bob sends `GapTrigger.timelineLimit + 2` messages into the muted room
    /// around a held sync of the owner's, then `counterpartActed()`; answers the room and the messages in order.
    func fireGap() async throws -> MutedRoomGap {
        let room = try await parts.room(.mutedRoom)
        try await counterpartActed()
        let owner = runningApp ?? agent
        let count = await parts.freshName()
        // The transaction ID goes into the request's path, so it carries only the name's letters and digits.
        let tag = String(count.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
        let poll = try await owner.parkedPoll()
        let rule = try await owner.listener.addRule(
            ProxyMatch(method: .get, path: "^\(NSRegularExpression.escapedPattern(for: SystemSync.path))$", since: .present), .delay(GapTrigger.hold, at: .request),
            times: 1)
        var sent: [EventId] = []
        sent.append(try await rig.post(rig.tenant.name("Gap \(count) live"), to: room, as: world.bob, transaction: "gap-\(tag)-0"))
        try await rig.settle()
        try await owner.waitForAnswer(to: poll)
        try await rig.settle()
        for number in 1...(GapTrigger.timelineLimit + 1) {
            sent.append(try await rig.post(rig.tenant.name("Gap \(count) \(number)"), to: room, as: world.bob, transaction: "gap-\(tag)-\(number)"))
        }
        try await owner.listener.advanceClock(by: GapTrigger.hold)
        try await counterpartActed()
        try? await owner.listener.removeRule(rule)
        return MutedRoomGap(room: room, sent: sent)
    }
}
