import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSQLite
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// Row 19 (DESIGN.md 5.2): the server-notices room, tagged `m.server_notice` through the tags API by Noor's corpus
/// device and holding a pinned notice; the catch-up of 3,204 messages Release Bot sends into "Status Feed" while the
/// world holds Fabric's syncs, raw sends in an unencrypted room so it stays fast; and the render-time states a render
/// makes (`CorpusState`): the full disk, armed on the test file system's world over the account store as
/// `HealthCompositionTests` arms it, and the soft logout, a 401 `M_UNKNOWN_TOKEN` with `soft_logout` on Fabric's sync.
/// "Notifications not authorized" is a scene of its own (`deniedPresenterSelectsTheNotificationsLine`); what the window
/// selects from the freshness board (the catch-up's progress) is `RowPart.healthFromFreshness`.
extension DesignCorpus {
    /// The server's notices account.
    static let noticesLocalpart = "notices"
    /// The pinned notice.
    static let noticeBody = "This server has hit its monthly active user limit. Contact your administrator to keep using it."
    /// How many messages the catch-up brings.
    static let catchUpCount = 3_204

    /// Row 19's steps: the notices room and Status Feed on Monday, the notice on Tuesday, the catch-up just before the
    /// renders' "now" unless the seeding skips it.
    func healthSteps() -> [CorpusStep] {
        let setUp = action(at: CorpusTime.monday(hour: 16, minute: 30)) { corpus in
            let world = corpus.scene.worlds.org
            let notices = try world.routes.register(Self.noticesLocalpart, password: "corpus-notices-password", displayName: "Server Notices")
            corpus.noticesAccount = notices
            let answer = try await corpus.request(
                notices, on: world, .post, "createRoom", body: ["name": "Server Notices", "invite": [.string(CorpusPerson.noor.userID)]])
            guard case .object(let object) = answer, case .string(let id) = object[JSONKey("room_id")] else {
                throw CorpusFailure.world("the notices room: \(answer)")
            }
            let room = try RoomId(id)
            corpus.manifest.rooms[.serverNotices] = room
            try await corpus.noorAccepts(room, named: false)
            try await corpus.noorDeviceTags(room, with: "m.server_notice", order: nil)
            corpus.manifest.expect(.tagged(room, tag: "m.server_notice", order: nil), for: .health)
            let feed = try await corpus.createRoom(by: .releaseBot, ["name": "Status Feed", "invite": [.string(CorpusPerson.noor.userID)]])
            corpus.manifest.rooms[.statusFeed] = feed
            try await corpus.noorAccepts(feed, named: false)
        }
        let notice = action(at: CorpusTime.tuesday(hour: 8, minute: 0)) { corpus in
            let room = try corpus.room(.serverNotices)
            guard let notices = corpus.noticesAccount else {
                throw CorpusFailure.world("no notices account")
            }
            let event = try await corpus.rawSend(as: notices, in: room, type: "m.room.message", content: [
                "msgtype": "m.server_notice", "body": .string(Self.noticeBody), "server_notice_type": "m.server_notice.usage_limit_reached",
                "admin_contact": "mailto:admin@example.org", "limit_type": "monthly_active_user",
            ])
            _ = try await corpus.request(
                notices, on: corpus.scene.worlds.org, .put, "rooms/\(Self.segment(room.rawValue))/state/m.room.pinned_events/",
                body: ["pinned": [.string(event.rawValue)]])
            corpus.manifest.expect(.event(event, in: room), for: .health)
            corpus.manifest.expect(.state(room, type: "m.room.pinned_events", stateKey: ""), for: .health)
        }
        let catchUp = action(at: CorpusTime.wednesday(hour: 9, minute: 55)) { corpus in
            try await corpus.catchUp()
        }
        return skipped.contains(.catchUp) ? [setUp, notice] : [setUp, notice, catchUp]
    }

    /// The catch-up: the world holds every sync of Fabric's devices, Release Bot sends `catchUpCount` messages into
    /// Status Feed, and the world lets the syncs go, so Fabric's next sync carries the room's last messages behind a gap
    /// (the world's timeline limit).
    func catchUp() async throws {
        let world = scene.worlds.org
        let room = try room(.statusFeed)
        let devices = world.routes.loggedInDevices(of: try user(.noor))
        guard !devices.isEmpty else {
            throw CorpusFailure.world("Noor signed in no device")
        }
        for device in devices {
            world.model.holdSyncs(of: device)
        }
        let bot = try account(.releaseBot)
        var last: EventId?
        for number in 1...Self.catchUpCount {
            last = try await rawSend(as: bot, in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": .string("Build \(number) passed.")])
        }
        for device in devices {
            world.model.releaseSyncs(of: device)
        }
        guard let last else {
            throw CorpusFailure.world("the catch-up sent nothing")
        }
        manifest.expect(.event(last, in: room), for: .health)
        manifest.made(.catchUp)
    }

    /// Row 19's catch-up as a Mac closed meanwhile meets it: the world holds every sync of Noor's devices from now on and
    /// Release Bot sends `catchUpCount` messages into Status Feed. The syncs stay held, so a template built with it
    /// (`DesignTemplateRecipe.catchUp`) keeps them held in every clone (`ServerModel.fork(onto:)` copies the model's held
    /// syncs), whose app launches over the store and reads its list as catching up until the clone lets them go
    /// (`releaseCatchUp()`). The manifest expects the last message in Fabric's store.
    func holdCatchUp() async throws {
        let world = scene.worlds.org
        let room = try room(.statusFeed)
        let devices = world.routes.loggedInDevices(of: try user(.noor))
        guard !devices.isEmpty else {
            throw CorpusFailure.world("Noor signed in no device")
        }
        for device in devices {
            world.model.holdSyncs(of: device)
        }
        let bot = try account(.releaseBot)
        var last: EventId?
        for number in 1...Self.catchUpCount {
            last = try await rawSend(as: bot, in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": .string("Build \(number) passed.")])
        }
        guard let last else {
            throw CorpusFailure.world("the catch-up sent nothing")
        }
        manifest.expect(.event(last, in: room), for: .health)
    }

    /// Lets the syncs `holdCatchUp()` held go: the held sync is answered with the catch-up.
    func releaseCatchUp() throws {
        let world = scene.worlds.org
        for device in world.routes.loggedInDevices(of: try user(.noor)) {
            world.model.releaseSyncs(of: device)
        }
    }

    // MARK: States

    /// The pinned notice shown: the window's server notices hold it.
    func enterServerNotice() async throws -> CorpusStateEntry {
        let notices = session.serverNotices
        try await scene.settle("the server notice in the window") { !notices.current.notices.isEmpty }
        return try mainWindowEntry(selection: .serverNoticeShown, drawn: .text([Self.noticeBody])) {}
    }

    /// The full disk: the next write of the account store fails with a full disk, Release Bot sends a message so
    /// Fabric's sync writes, and the window selects the storage banner; leaving it frees the disk and lets a later
    /// write commit.
    func enterStorageFull(before: StateBaseline) async throws -> CorpusStateEntry {
        guard let storage = scene.storage else {
            throw CorpusFailure.fabric("the scene's stores are not on the test file system")
        }
        let health = session.health
        let full = BannerSelection.banner(.storage(.unavailable(.full)))
        let room = try room(.statusFeed)
        let bot = try account(.releaseBot)
        guard let next = SQLiteIOOrdinal((storage.ledger.lastOrdinal?.value ?? 0) + 1) else {
            throw CorpusFailure.fabric("no next ordinal on the test file system")
        }
        try await before(try mainWindow())
        storage.arm([SQLiteFaultRule(at: next, .fullUntilReleased)])
        guard let board = scene.composition.process?.environment.board else {
            throw CorpusFailure.fabric("no process for the storage banner")
        }
        let key = session.surface.key
        _ = try await rawSend(as: bot, in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": "Disk check started."])
        try await scene.settle("the storage problem on the board", untilAsync: { await board.accountProblem(of: key) == .storageUnavailable(.full) })
        await scene.advanceFromRest(by: DeliveryNoticeHold.settle)
        try await scene.settle("the storage banner") { health.selection == full }
        return try mainWindowEntry(selection: .storageBanner, drawn: .banner) {
            storage.releaseFull()
            await self.scene.advance(by: .seconds(2))
            _ = try await self.rawSend(as: bot, in: room, type: "m.room.message", content: ["msgtype": "m.notice", "body": "Disk check finished."])
            // The engine retried while the banner was held on a full disk, so its next retry may be further than 2 s away.
            try await self.scene.settleOnClock("the storage problem cleared", within: .seconds(30), untilAsync: { await board.accountProblem(of: key) == nil })
            await self.scene.advance(by: DeliveryNoticeHold.minimumShown)
            try await self.scene.settle("the storage banner gone") { health.selection != full }
        }
    }

    /// The soft logout: the world answers Fabric's sync with 401 `M_UNKNOWN_TOKEN` and `soft_logout`, and the window
    /// selects the re-authentication tier. Leaving it stops the answer; the account stays signed out softly, so the
    /// state is entered last.
    func enterSoftLogout(before: StateBaseline) async throws -> CorpusStateEntry {
        let world = scene.worlds.org
        let health = session.health
        let devices = world.routes.loggedInDevices(of: try user(.noor))
        let matches = devices.map { RequestPattern(.get, "/_matrix/client/v3/sync", caller: .only(.bearer($0.accessToken))) }
        let refusal = ServerResponse(
            status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "Soft logged out (access token expired)", "soft_logout": true]))
        try await before(try mainWindow())
        for match in matches {
            world.server.answerAlways(match, with: .response(refusal))
        }
        let soft = BannerSelection.banner(.session(.softLoggedOut(.serverRequested)))
        try await scene.settle("the re-authentication tier") { health.selection == soft }
        return try mainWindowEntry(selection: .reauthentication, drawn: .banner) {
            for match in matches {
                world.server.stopAnswering(match)
            }
        }
    }

    /// The main window as a state's window.
    private func mainWindowEntry(selection: CorpusWindowState, drawn: StateDrawing, withdraw: @escaping @MainActor () async throws -> Void) throws
        -> CorpusStateEntry
    {
        CorpusStateEntry(window: try mainWindow(), selection: selection, drawn: drawn, withdraw: withdraw)
    }

    /// The main window.
    private func mainWindow() throws -> NSWindow {
        guard let window = scene.window else {
            throw CorpusFailure.fabric("no main window")
        }
        return window
    }
}
