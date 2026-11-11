import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Synchronization

/// Row 17 (DESIGN.md 5.2): "Launch Notes", Ava's room, where the render-time states of held and failed requests are made:
/// Noor's send held on the world for 2 s of clock, with the window showing the room and its pending row meanwhile;
/// Noor's file upload held on the world after 40 percent of its body went out, which the process's transfer board
/// counts; and a period in which Fabric's transport fails while Release Bot posts more messages than a sync carries, so
/// the sync after it is limited and the room's history has a gap. What the window shows of the failure itself reads the
/// freshness board's standing: with the network path up the transport failure is Noor's server out of reach, "Can't
/// reach example.org · Fabric will keep trying" (ES 1.8.3, DESIGN 3.20.2), never the no-path line "Offline · Fabric
/// will reconnect" (`RowPart.offlineLine`, owed to W14.17b); the upload bar and pill that draw the transfer board's
/// count are W14.5's and W14.7's (`RowPart.uploadProgressDrawn`, owed to them).
extension DesignCorpus {
    /// Noor's held message.
    static let heldText = "Draft notes for the launch are in the doc."
    /// How long the world holds Noor's send.
    static let sendHold = Duration.seconds(2)
    /// How long a send stays as it is before it shows the pending look, its text greyed (DESIGN 3.12.2).
    static let pendingLook = Duration.seconds(2)
    /// How many messages Release Bot posts while Fabric's transport fails: more than a sync's timeline carries.
    static let missedCount = 60
    /// The file Noor uploads.
    static let uploadName = "launch-plan.pdf"
    /// How much of the upload's body goes out before the world holds it.
    static let uploadPercent = 40

    /// The footer's sentence while `server` is out of reach with the network path up (ES 1.8.3's `serverUnreachable`,
    /// DESIGN 3.20.2, MAP §21): row 17's transport failure.
    static func unreachableLine(of server: String) -> String {
        "Can't reach \(server) · Fabric will keep trying"
    }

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
        await scene.show(room, in: session)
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
        // A send turns grey, Slack's quiet sending look, once it has been on its way for 2 s on the composition's clock
        // (DESIGN 3.12.2); before that its row stays as it is. Nothing is written under it either way.
        await scene.advance(by: Self.pendingLook)
        guard let window = scene.window else {
            throw CorpusFailure.fabric("no main window")
        }
        let model = world.model
        let noor = CorpusPerson.noor.userID
        return CorpusStateEntry(window: window, selection: .pendingSend, drawn: .text([Self.heldText])) {
            await self.scene.advance(by: Self.sendHold)
            for match in held {
                _ = world.server.release(match)
            }
            try await self.scene.settle("Noor's held message on the world") {
                model.timeline(of: room).contains { $0.sender == noor && $0.type == "m.room.message" }
            }
        }
    }

    /// Noor's upload held: the window shows Launch Notes, the composer's file send stages a PDF and submits it, the world
    /// reserves its media ID and holds its `PUT`, and the wire reports `uploadPercent` of the body sent. The state holds
    /// once the process's transfer board counts exactly those bytes of the file for the item's transfer and the room's
    /// send queue is pending with the item uploading. Leaving it releases the upload, so the world holds the file and
    /// Noor's message naming it.
    func enterPacedUpload() async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let room = try room(.launchNotes)
        let upload = RequestPattern(.put, pathPrefix: "/_matrix/media/v3/upload/")
        world.server.hold(upload)
        await scene.show(room, in: session)
        let file = CorpusFile.pdf(seed: 17).bytes()
        let outcome = await session.mediaSends.send(.bytes(Data(file), name: Self.uploadName), in: room, thread: .main)
        guard outcome == .sent else {
            throw CorpusFailure.fabric("the upload was not submitted: \(outcome)")
        }
        try await scene.settle("Noor's upload held on the world") { world.server.parked.contains { upload.matches($0.request) } }
        let echoes = session.surface.echoes
        guard let item = try await echoes.echoes(in: room).first(where: { if case .uploading = $0.phase { true } else { false } }),
            case .uploading(_, let total) = item.phase
        else {
            throw CorpusFailure.fabric("no uploading item in Launch Notes")
        }
        guard let coordinator = scene.composition.process?.environment.network.transfers as? RequestCoordinator else {
            throw CorpusFailure.fabric("the process's transfers are not FabricNet's coordinator")
        }
        let progress = TransferRecord()
        let follower = scene.time.activity.root("corpus.uploadProgress") { [progress] in
            for await reported in coordinator.progress.progress(of: TransferID(owner: item.transaction.rawValue, part: .original)) {
                progress.append(reported)
            }
        }
        let sent = scene.wire.reportSent(percent: Self.uploadPercent)
        let expected = TransferProgress(completedBytes: total * Int64(Self.uploadPercent) / 100, totalBytes: .known(total))
        try await scene.settle("the transfer board counting \(Self.uploadPercent) percent of the upload") { progress.values.last == expected }
        follower.cancel()
        guard sent == [expected.completedBytes] else {
            throw CorpusFailure.fabric("the wire reported \(sent), not \(expected.completedBytes) of \(total) bytes")
        }
        guard let window = scene.window else {
            throw CorpusFailure.fabric("no main window")
        }
        let model = world.model
        let noor = CorpusPerson.noor.userID
        return CorpusStateEntry(window: window, selection: .uploadHeld, drawn: .text([Self.uploadName])) {
            world.server.release(upload)
            try await self.scene.settle("Noor's file message on the world") {
                model.timeline(of: room).contains { $0.sender == noor && $0.content.field("msgtype")?.textValue == "m.file" }
            }
        }
    }

    /// Fabric's transport failing: every request of Fabric's devices fails before it reaches the world (its parked sync
    /// included), Release Bot posts `missedCount` messages into Launch Notes meanwhile, and Fabric's sync is seen
    /// failing again. Leaving the state lets the requests through; the next sync is limited (Fabric's filter and the
    /// world's timeline limit are both below `missedCount`), so the store holds the last message and the room's
    /// timeline holds a gap before the earliest message the sync carried, with the first missed message absent. Fabric
    /// fills such a gap at once (the window's visible gap, the notification count's page), so the world holds the room's
    /// `/messages` while the limited sync lands and the gap is read; a store without the gap fails the corpus there.
    /// Then the history is let through, and the fill brings the missed messages. `atTheGap` runs while the gap is in the
    /// store and its history held, with the room: row 17's gap row render shows it.
    func enterTransportFailure(atTheGap: @escaping @MainActor (RoomId) async throws -> Void = { _ in }) async throws -> CorpusStateEntry {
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
        var missed: [EventId] = []
        for number in 1...Self.missedCount {
            missed.append(try await rawSend(as: bot, in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": .string("Deploy step \(number) done.")]))
        }
        try await scene.settleOnClock("Fabric's sync failing", within: .seconds(60)) {
            Self.failedSyncs(on: world, matching: syncs) >= failedBefore + 2
        }
        /* Fabric counts its server unreachable after the failures (ES 1.3.7) and the runtime tells the freshness board
           (G-FRESHNESS), so the list reads offline for the server out of reach, the path still up, and the window's
           footer draws the Can't reach line. */
        let list = session.listModel
        try await scene.settleOnClock("the server out of reach on the freshness board", within: .seconds(300)) { list.standing == .serverUnreachable }
        scene.renderedFreshness = .offline
        guard let window = scene.window, let first = missed.first, let last = missed.last else {
            throw CorpusFailure.fabric("no main window or no message")
        }
        let readers = session.surface.readers
        let history = Self.clientPaths("rooms/", room.rawValue).map { RequestPattern(.get, $0 + "/messages") }
        let unreachable = Self.unreachableLine(of: CorpusPerson.noor.server)
        return CorpusStateEntry(window: window, selection: .transportFailed, drawn: .text([unreachable])) {
            self.scene.renderedFreshness = .live
            for match in history {
                world.server.hold(match)
            }
            for match in matches {
                world.server.stopAnswering(match)
            }
            try await self.scene.settleOnClock("the limited sync's last message in Fabric's store", within: .seconds(600), untilAsync: {
                (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                    if case .interned = try snapshot.lookup(last) { true } else { false }
                }.value) ?? false
            })
            guard try await CorpusPresence.gap(before: last, missing: first, in: room, readers: readers) else {
                throw CorpusFailure.unmet("no gap before the limited sync's messages in Launch Notes, or the first missed message held")
            }
            try await atTheGap(room)
            for match in history {
                world.server.release(match)
            }
            try await self.scene.settle("the gap filled with the first missed message", untilAsync: {
                (try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                    if case .interned = try snapshot.lookup(first) { true } else { false }
                }.value) ?? false
            })
            self.manifest.expect(.event(last, in: room), for: .delays)
            self.manifest.expect(.event(first, in: room), for: .delays)
        }
    }

    /// The transfer progress the board published to a follower, in order.
    private final class TransferRecord: Sendable {
        /// The values.
        private let state = Mutex<[TransferProgress]>([])

        /// Records `value`.
        func append(_ value: TransferProgress) {
            state.withLock { $0.append(value) }
        }

        /// The values so far.
        var values: [TransferProgress] {
            state.withLock { $0 }
        }
    }

    /// How many syncs on `world` that `match` names failed in transport.
    private static func failedSyncs(on world: DesignWorld, matching match: RequestPattern) -> Int {
        world.server.exchanges(matching: match).count { exchange in
            if case .failed = exchange.disposition { true } else { false }
        }
    }
}
