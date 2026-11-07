import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricWork
import Foundation

/// Row 17 (DESIGN.md 5.2): "Launch Notes", Ava's room, where the render-time states of held and failed requests are made:
/// Noor's send held on the world for 2 s of clock, with the window showing the room and its pending row meanwhile; and
/// a period in which Fabric's transport fails while Release Bot posts more messages than a sync carries, so the sync
/// after it is limited and the room's history has a gap. What the window shows of the failure itself ("Offline · Fabric
/// will reconnect") reads the freshness board (`OwedPart.offlineLine`).
extension DesignCorpus {
    /// Noor's held message.
    static let heldText = "Draft notes for the launch are in the doc."
    /// How long the world holds Noor's send.
    static let sendHold = Duration.seconds(2)
    /// How many messages Release Bot posts while Fabric's transport fails: more than a sync's timeline carries.
    static let missedCount = 60

    /// Row 17's room, made on Monday afternoon.
    func delaySteps() -> [CorpusStep] {
        [
            action(at: CorpusTime.monday(hour: 16, minute: 40)) { corpus in
                let room = try await corpus.createRoom(
                    by: .ava, ["name": "Launch Notes", "invite": [.string(CorpusPerson.noor.userID), .string(CorpusPerson.releaseBot.userID)]])
                corpus.manifest.rooms[.launchNotes] = room
                try await corpus.noorAccepts(room, named: false)
                _ = try await corpus.peer(.releaseBot).join(room)
                corpus.manifest.expect(.room(room, named: "Launch Notes"), for: .delays)
            }
        ]
    }

    /// Noor's send held on the world: the window shows Launch Notes, the composer's send path submits the message, the
    /// world holds its `PUT`, and the room's send queue is pending with the window's pending row. Leaving the state
    /// moves the clock 2 s and lets the send go on, so the world holds the message and the queue empties.
    func enterHeldSend() async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let room = try room(.launchNotes)
        let held = Self.sendPrefixes(of: room).map { RequestPattern(.put, pathPrefix: $0) }
        for match in held {
            world.server.hold(match)
        }
        session.show(room, anchor: .liveEnd, thread: .main)
        let send = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: ["msgtype": "m.text", "body": .string(Self.heldText)],
            kind: .message, target: .none, thread: .main)
        _ = try await session.surface.sends.submit(send, origin: .ui)
        let readers = session.surface.readers
        try await scene.settle("Noor's send held on the world and pending in the window") { () async -> Bool in
            guard world.server.parked.contains(where: { parked in held.contains { $0.matches(parked.request) } }) else {
                return false
            }
            return await (try? readers.read { snapshot throws(StoreFailure) -> Bool in
                guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else {
                    return false
                }
                return summary.sendQueue == .pending
            }.value) ?? false
        }
        guard let window = scene.window else {
            throw CorpusFailure.fabric("no main window")
        }
        let model = world.model
        let noor = CorpusPerson.noor.userID
        return CorpusStateEntry(window: window, selection: .pendingSend, words: [Self.heldText], shown: { [] }) {
            await self.scene.advance(by: Self.sendHold)
            for match in held {
                _ = world.server.release(match)
            }
            try await self.scene.settle("Noor's held message on the world") {
                model.timeline(of: room).contains { $0.sender == noor && $0.type == "m.room.message" }
            }
        }
    }

    /// Fabric's transport failing: every request of Fabric's devices fails before it reaches the world (its parked sync
    /// included), Release Bot posts `missedCount` messages into Launch Notes meanwhile, and Fabric's sync is seen
    /// failing again. Leaving the state lets the requests through; the next sync is limited, and the store holds the
    /// last message behind a gap.
    func enterTransportFailure() async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let room = try room(.launchNotes)
        let devices = world.routes.loggedInDevices(of: try user(.noor))
        let matches = devices.flatMap { device in
            [HTTPMethod.get, .post, .put].map { RequestPattern($0, pathPrefix: "/_matrix/", caller: .only(.bearer(device.accessToken))) }
        }
        let syncs = RequestPattern.sync
        let failedBefore = Self.failedSyncs(on: world, matching: syncs)
        for match in matches {
            world.server.answerAlways(match, with: .fault(.notConnected))
        }
        let bot = try account(.releaseBot)
        var last: EventId?
        for number in 1...Self.missedCount {
            last = try await rawSend(as: bot, in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": .string("Deploy step \(number) done.")])
        }
        try await scene.settleOnClock("Fabric's sync failing", within: .seconds(60)) {
            Self.failedSyncs(on: world, matching: syncs) >= failedBefore + 2
        }
        guard let window = scene.window, let last else {
            throw CorpusFailure.fabric("no main window or no message")
        }
        let readers = session.surface.readers
        return CorpusStateEntry(window: window, selection: .transportFailed, words: [], shown: { [] }) {
            for match in matches {
                world.server.stopAnswering(match)
            }
            try await self.scene.settleOnClock("the missed messages in Fabric's store", within: .seconds(600), untilAsync: {
                (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                    if case .interned = try snapshot.lookup(last) { true } else { false }
                }.value) ?? false
            })
            self.manifest.expect(.event(last, in: room), for: .delays)
        }
    }

    /// How many syncs on `world` that `match` names failed in transport.
    private static func failedSyncs(on world: DesignWorld, matching match: RequestPattern) -> Int {
        world.server.exchanges(matching: match).count { exchange in
            if case .failed = exchange.disposition { true } else { false }
        }
    }
}
