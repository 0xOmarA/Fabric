import AppKit
import CoreImage
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

/// Fabric's window replaying three Slack captures with their own people, rooms, messages, times and reactions, for a
/// side-by-side comparison (the owner's bar: "identical with the exception of the liquid glass and the modern look").
///
/// 1. The owner's light capture: the direct conversation with Arcadio Buendia, the account being Zoe Maxwell, with
///    Arcadio's and Zoe's messages, the two reactions and the "Yesterday" divider (Fabric has no huddles, so that row
///    is left out); the sidebar holds the direct conversations with Arcadio, Matt Brewer and Shruti Vasa and the rooms
///    general, newsletter, proj-beta-corp-launch (private), team-check-in (private) and wins.
/// 2. The owner's dark capture: the direct conversation with "The colleague", the account being "The admin", its two
///    days, and the message box focused.
/// 3. The 2026 gallery's channel with its thread open: the room social, the account being "Research", its join, its two
///    messages and the thread of the last one open beside it.
///
/// People have no photos, so they show Slack's default avatar (C28). Each window is sized so its rail and list together (72 pt and
/// 260 pt) take the share of the window the capture's sidebar takes of the capture: Fabric's window is the capture's
/// pixel size times 332 pt over the capture's sidebar width. Each render is written with a side-by-side PNG beside it,
/// the capture on the left and Fabric on the right at the same height, when the capture is on this Mac (the captures
/// live outside git, DESIGN.md 5.6; a Mac without them gets the renders alone).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SlackReplicaRenders {
    /// Fabric's rail and list together, in points: the width every capture's sidebar is scaled to.
    nonisolated static let fabricSidebarWidth = 332.0

    /// The owner's light capture of a direct conversation, replayed with its people, messages and reactions; Slack shows
    /// the three people active, so the server reports them online and each row and the header show the green dot.
    @Test func ownerDirectMessagesLight() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "replica")
        let capture = ReplicaCapture.ownerDirectMessages

        // Act
        let run = try await DesignScene.run(cloning: .replica("Zoe Maxwell")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "Zoe Maxwell")
            try await world.at(CorpusTime.monday(hour: 9, minute: 30))
            let arcadio = try await world.person("arcadio", "Arcadio Buendia")
            let matt = try await world.person("matt", "Matt Brewer")
            let shruti = try await world.person("shruti", "Shruti Vasa")
            world.present([(arcadio, "online"), (matt, "online"), (shruti, "online")])
            let direct = try await world.directRoom(with: arcadio)
            _ = try await world.directRoom(with: matt)
            _ = try await world.directRoom(with: shruti)
            for (name, open) in [("general", true), ("newsletter", true), ("proj-beta-corp-launch", false), ("team-check-in", false), ("wins", true)] {
                _ = try await world.room(name, by: arcadio, public: open)
            }
            try await world.at(CorpusTime.monday(hour: 10, minute: 2))
            _ = try await world.says(arcadio, "The awareness campaign slide deck looks solid. Great design, Zoe!", in: direct)
            try await world.at(CorpusTime.monday(hour: 10, minute: 11))
            _ = try await world.ownSays("Thanks! The Simply Studios brand kit made it easy.", in: direct)
            try await world.at(CorpusTime.monday(hour: 10, minute: 12))
            let deck = try await world.ownSays("Let's run through the deck today.", in: direct)
            try await world.at(CorpusTime.monday(hour: 10, minute: 14))
            try await world.reacts(arcadio, "\u{1F44D}", to: deck, in: direct)
            try await world.at(CorpusTime.monday(hour: 10, minute: 50))
            _ = try await world.says(arcadio, "Sounds good! I'm free this afternoon.", in: direct)
            try await world.at(CorpusTime.monday(hour: 16, minute: 2))
            let thanks = try await world.ownSays("Thanks for the run through earlier, feeling solid!", in: direct)
            try await world.at(CorpusTime.monday(hour: 16, minute: 5))
            try await world.reacts(arcadio, "\u{1F973}", to: thanks, in: direct)
            try await world.at(CorpusTime.tuesday(hour: 10, minute: 0))
            try await world.settle()
            return (try await world.render(capture, showing: direct, appearance: .light, formatting: false, into: folder), arcadio.account.userId)
        }

        // Assert
        let (render, arcadio) = run.value
        let problems = render.problems(expecting: capture.words)
        #expect(problems.isEmpty, "\(problems)")
        #expect(render.directRowAvatar == .defaultAvatar(userID: arcadio.rawValue), "the list row shows \(String(describing: render.directRowAvatar))")
        #expect(render.introPerson == arcadio)
    }

    /// The owner's dark capture of a direct conversation with its message box at rest, as the capture shows it (its
    /// formatting glyphs dim and its placeholder showing: the field doesn't have the focus); the list row and the intro show
    /// the person's default avatar though they have sent nothing, and the row and the header ring them, as Slack rings
    /// someone who is not active (the server reports them away). Slack drew The colleague's default avatar in its
    /// purple pair (ava_0019); the user ID `colleague8` picks the same pair.
    @Test func ownerComposerDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "replica")
        let capture = ReplicaCapture.ownerComposer

        // Act
        let run = try await DesignScene.run(cloning: .replica("The admin")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "The admin")
            try await world.at(CorpusTime.monday(hour: 10, minute: 59))
            let colleague = try await world.person("colleague8", "The colleague")
            world.present([(colleague, "unavailable")])
            let direct = try await world.ownDirectRoom(with: colleague)
            try await world.at(CorpusTime.monday(hour: 11, minute: 2))
            try await world.joins(colleague, direct)
            try await world.at(CorpusTime.tuesday(hour: 10, minute: 12))
            _ = try await world.ownSays("hey, i'm testing the trello app for slack", in: direct)
            try await world.at(CorpusTime.wednesday(hour: 10, minute: 0) + .seconds(86_400))
            try await world.settle()
            return (try await world.render(capture, showing: direct, appearance: .dark, focusing: false, into: folder), colleague.account.userId)
        }

        // Assert
        let (render, colleague) = run.value
        let problems = render.problems(expecting: capture.words)
        #expect(problems.isEmpty, "\(problems)")
        #expect(!render.composerFocused, "the first responder is \(render.firstResponder), the message box, which the capture shows at rest")
        #expect(render.directRowAvatar == .defaultAvatar(userID: colleague.rawValue), "the list row shows \(String(describing: render.directRowAvatar))")
        #expect(render.introPerson == colleague)
    }

    /// The 2026 gallery's channel with the thread of its last message open.
    @Test func galleryChannelThread() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "replica")
        let capture = ReplicaCapture.galleryChannelThread

        // Act
        let run = try await DesignScene.run(cloning: .replica("Research")) { scene, corpus in
            let world = ReplicaWorld(cloned: corpus, ownName: "Research")
            try await world.at(CorpusTime.monday(hour: 20, minute: 10))
            _ = try await world.ownRoom("all-screenrove-research")
            _ = try await world.ownRoom("new-channel")
            try await world.at(CorpusTime.monday(hour: 20, minute: 29))
            let social = try await world.ownRoom("social")
            try await world.at(CorpusTime.monday(hour: 20, minute: 38))
            _ = try await world.ownSays("A quick social thread for the ScreenRove sample workspace.", in: social)
            try await world.at(CorpusTime.monday(hour: 20, minute: 59))
            let notes = try await world.ownSays(
                "Sharing a few field notes from our launch research \u{2014} the strongest signal is keeping the first week simple, visible, and fun.", in: social)
            try await world.at(CorpusTime.monday(hour: 21, minute: 0))
            try await world.settle()
            return try await world.render(capture, showing: social, thread: notes, appearance: .light, into: folder)
        }

        // Assert
        let problems = run.value.problems(expecting: capture.words)
        #expect(problems.isEmpty, "\(problems)")
        #expect(run.value.threadRows >= 1, "the thread card shows \(run.value.threadRows) rows")
    }
}

/// A Slack capture a replica scene replays: where it is, its sidebar's width in its own pixels, and the words the
/// render must show.
struct ReplicaCapture {
    /// The render's state name.
    let state: String
    /// The capture's path under `.build/design-refs/slack/` of the main checkout.
    let reference: String
    /// The capture's size in pixels.
    let pixels: (width: Double, height: Double)
    /// The capture's rail and sidebar together, in its pixels.
    let sidebarPixels: Double
    /// Words the render must show: the conversation's messages, the sidebar's rooms and the day divider Slack shows, which
    /// the scene's clock (the corpus's days, never the Mac's date) names.
    let words: [String]

    /// Fabric's window for the capture: its pixel size times Fabric's sidebar width over the capture's.
    var windowSize: DesignSize {
        let scale = SlackReplicaRenders.fabricSidebarWidth / sidebarPixels
        return DesignSize(width: Int((pixels.width * scale).rounded()), height: Int((pixels.height * scale).rounded()))
    }

    /// The owner's light capture (sidebar edge at 465 of 1500 pixels).
    static let ownerDirectMessages = ReplicaCapture(
        state: "owner-01-dm-messages", reference: "owner/01-dm-messages-light.jpg", pixels: (1500, 1000), sidebarPixels: 465,
        words: [
            "The awareness campaign slide deck looks solid. Great design, Zoe!", "Thanks! The Simply Studios brand kit made it easy.",
            "Let's run through the deck today.", "Sounds good! I'm free this afternoon.", "Thanks for the run through earlier, feeling solid!",
            "general", "newsletter", "proj-beta-corp-launch", "team-check-in", "wins", "Matt Brewer", "Shruti Vasa", "Yesterday",
        ])

    /// The owner's dark capture (sidebar edge at 322 of 1126 pixels).
    static let ownerComposer = ReplicaCapture(
        state: "owner-02-dm-composer", reference: "owner/02-dm-composer-dark.png", pixels: (1126, 706), sidebarPixels: 322,
        words: ["hey, i'm testing the trello app for slack", "The colleague"])

    /// The gallery's channel and thread capture (sidebar edge at 287 of 1024 pixels).
    static let galleryChannelThread = ReplicaCapture(
        state: "gallery-channel-thread", reference: "gallery-2026-11/01-desktop-app/slack-product-channel-thread.jpg", pixels: (1024, 640),
        sidebarPixels: 287,
        words: [
            "A quick social thread for the ScreenRove sample workspace.", "all-screenrove-research", "new-channel", "social", "Today",
        ])
}

/// The worlds of one replica scene: Fabric's account under the capture's own name, the capture's people as peers on
/// `example.org`, their rooms, and what Fabric's store must hold before the render.
@MainActor
final class ReplicaWorld {
    /// The scene.
    let scene: DesignScene
    /// The name Fabric's account goes by.
    let ownName: String
    /// The corpus, for its clock moves and Fabric's own actions.
    private var corpus: DesignCorpus?
    /// What Fabric's store must hold before the render.
    private var manifest = CorpusManifest()

    /// A world over `scene` whose account is named `ownName` from the start.
    init(scene: DesignScene, ownName: String) {
        self.scene = scene
        self.ownName = ownName
    }

    /// The world of a scene cloned from the replica template of `ownName` (`DesignTemplateRecipe.replica`): signed in,
    /// acting through `corpus`, the clone's corpus.
    init(cloned corpus: DesignCorpus, ownName: String) {
        scene = corpus.scene
        self.ownName = ownName
        self.corpus = corpus
    }

    /// The corpus's state once signed in, for the replica template.
    func corpusSnapshot() throws -> CorpusSnapshot {
        try signedIn().snapshot()
    }

    /// Fabric's user.
    var own: UserId {
        get throws { try UserId(DesignScene.noor.userID) }
    }

    /// Renames the account, signs it in through the window and lets it share keys with people without cross-signing,
    /// as the corpus does.
    func signIn() async throws {
        scene.worlds.org.routes.rename(try own, to: ownName)
        let session = try await scene.signIn()
        let corpus = DesignCorpus(scene: scene, session: session)
        try await corpus.shareKeysWithPeopleWithoutCrossSigning()
        self.corpus = corpus
    }

    /// The corpus, once signed in.
    private func signedIn() throws -> DesignCorpus {
        guard let corpus else {
            throw CorpusFailure.world("the replica scene has not signed in")
        }
        return corpus
    }

    /// Moves the clock to `instant`. A clone's launch settles its app for a few tenths of a second past where its
    /// template's sign-in left the clock, so an instant the clock passed by less than `launchSlack` is taken as reached.
    func at(_ instant: Duration) async throws {
        let now = scene.time.continuous.now.offset
        if instant < now, now - instant < Self.launchSlack {
            return
        }
        try await signedIn().at(instant)
    }

    /// The most a clone's launch moves the clock past its template's.
    static let launchSlack = Duration.seconds(1)

    /// Every `/sync` of the world from now on reports each person's presence (`online`, `unavailable`), as Slack's
    /// capture shows them: the header's avatar and the list's rows draw the mark Fabric gives that presence.
    func present(_ people: [(ReplicaPerson, String)]) {
        Self.present(people.map { ($0.0.account.userId.rawValue, $0.1) }, on: scene.worlds.org.server)
    }

    /// Every `/sync` of `server` from now on reports each user's presence, as a homeserver's top-level `presence`.
    static func present(_ users: [(String, String)], on server: MemoryHomeserver) {
        let events: [JSONValue] = users.map { user, state in
            ["type": "m.presence", "sender": .string(user), "content": ["presence": .string(state), "currently_active": .bool(state == "online"), "last_active_ago": 0]]
        }
        server.shape(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/sync"), .setting(JSONPath(.key("presence")), ["events": .array(events)]))
    }

    /// Registers `localpart` named `name` with a peer whose keys are on the world, under a cross-signing identity that
    /// signs its device, so their messages carry no authenticity warning, as Slack's carry none.
    func person(_ localpart: String, _ name: String) async throws -> ReplicaPerson {
        let world = scene.worlds.org
        let account = try world.routes.register(localpart, password: "replica-\(localpart)", displayName: name)
        let peer = try InProcessPeer(connection: world.server, account: account)
        try await peer.uploadKeys(oneTimeKeys: DesignCorpus.oneTimeKeys)
        try await peer.publishCrossSigning()
        return ReplicaPerson(name: name, account: account, peer: peer)
    }

    /// An encrypted direct conversation `person` starts with Fabric's account, accepted through the window and listed in
    /// `m.direct`.
    func directRoom(with person: ReplicaPerson) async throws -> RoomId {
        let corpus = try signedIn()
        let room = try await person.peer.createRoom(inviting: [try own], encrypted: true)
        try await name(person.account, person.name, in: room)
        try await corpus.noorAccepts(room, named: false)
        try await name(scene.noorAccount, ownName, in: room)
        try await corpus.markDirect(room, withUser: person.account.userId)
        manifest.expect(.direct(room), for: .cast)
        manifest.expect(.member(person.account.userId, named: person.name, in: room), for: .cast)
        return room
    }

    /// An encrypted direct conversation Fabric's account starts with `person`, who has not joined yet.
    func ownDirectRoom(with person: ReplicaPerson) async throws -> RoomId {
        let corpus = try signedIn()
        let body: JSONValue = [
            "preset": "trusted_private_chat", "is_direct": true, "invite": [.string(person.account.userId.rawValue)],
            "initial_state": [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]],
        ]
        let room = try await create(body)
        try await name(scene.noorAccount, ownName, in: room)
        try await corpus.markDirect(room, withUser: person.account.userId)
        manifest.expect(.direct(room), for: .cast)
        manifest.expect(.encrypted(room), for: .cast)
        return room
    }

    /// `person` joins `room` and takes their name in it.
    func joins(_ person: ReplicaPerson, _ room: RoomId) async throws {
        _ = try await person.peer.sync()
        try await person.peer.join(room)
        try await name(person.account, person.name, in: room)
        manifest.expect(.member(person.account.userId, named: person.name, in: room), for: .cast)
    }

    /// A room `person` makes, public (#) or invite-only (the padlock), unencrypted, that Fabric's account joins.
    func room(_ title: String, by person: ReplicaPerson, public open: Bool) async throws -> RoomId {
        let corpus = try signedIn()
        let room = try await person.peer.createRoom(inviting: [try own], encrypted: false)
        try await state(person.account, in: room, type: "m.room.name", content: ["name": .string(title)])
        if open {
            try await state(person.account, in: room, type: "m.room.join_rules", content: ["join_rule": "public"])
        }
        try await name(person.account, person.name, in: room)
        try await corpus.noorAccepts(room, named: false)
        try await name(scene.noorAccount, ownName, in: room)
        manifest.expect(.room(room, named: title), for: .cast)
        return room
    }

    /// A public room Fabric's account makes alone, as a Slack workspace's first person makes its channels.
    func ownRoom(_ title: String) async throws -> RoomId {
        let room = try await create(["name": .string(title), "preset": "public_chat"])
        try await name(scene.noorAccount, ownName, in: room)
        manifest.expect(.room(room, named: title), for: .cast)
        return room
    }

    /// `person` sends `text` into `room`.
    func says(_ person: ReplicaPerson, _ text: String, in room: RoomId) async throws -> EventId {
        _ = try await person.peer.sync()
        let event = try await person.peer.send(text: text, in: room)
        manifest.expect(.decrypted(event, in: room), for: .cast)
        return event
    }

    /// Fabric's account sends `text` into `room` through its send path, as the message box submits it.
    func ownSays(_ text: String, in room: RoomId) async throws -> EventId {
        let event = try await signedIn().noorSends(text, in: room)
        manifest.expect(.event(event, in: room), for: .cast)
        return event
    }

    /// `person` reacts to `event` with `key`.
    func reacts(_ person: ReplicaPerson, _ key: String, to event: EventId, in room: RoomId) async throws {
        _ = try await person.peer.sync()
        let content: JSONValue = ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(event.rawValue), "key": .string(key)]]
        _ = try await person.peer.send(content, type: "m.reaction", in: room)
        manifest.expect(.reactions(on: event, count: 1), for: .cast)
    }

    /// Settles until Fabric's store holds every room, member, message and reaction the scene made.
    func settle() async throws {
        let corpus = try signedIn()
        let manifest = manifest
        let scene = scene
        let session = corpus.session
        do {
            try await scene.settle("every replica room and message in Fabric's store") {
                (try? await CorpusPresence.unmet(manifest, in: session, scene: scene).isEmpty) ?? false
            }
        } catch DesignSceneFailure.rested {
            throw CorpusFailure.unmet("\(try await CorpusPresence.unmet(manifest, in: session, scene: scene))")
        }
    }

    /// Shows `room` (with `thread` open beside it, the message box focused when `focusing`, and its formatting bar hidden
    /// unless `formatting`, as the capture shows it), renders the window in `appearance` at the capture's size into
    /// `folder`, and writes the side-by-side PNG beside the render.
    func render(
        _ capture: ReplicaCapture, showing room: RoomId, thread: EventId? = nil, appearance: FabricTestHarness.DesignAppearance, focusing: Bool = false,
        formatting: Bool = true, into folder: RenderRunFolder
    ) async throws -> ReplicaRender {
        let session = try signedIn().session
        guard let window = scene.composition.window else {
            throw DesignSceneFailure.noWindow
        }
        await scene.show(room, in: session)
        try await scene.settle("the shown room's message box") { window.pane.composer != nil }
        if let thread {
            guard let key = window.timeline.model?.key else {
                throw CorpusFailure.world("the shown room has no timeline to open the thread from")
            }
            await scene.operate("scene.openThread") { window.openThread(thread, in: key) }
            try await scene.settle("the thread card's root") { window.threadCard.timeline.displayed.contains { $0.id == .item(.event(thread)) } }
        }
        try await ShellRenders.appear(appearance, in: scene)
        let key = try RenderKey(surface: "replica", state: capture.state, appearance: appearance, size: capture.windowSize)
        let size = NSSize(width: key.size.width, height: key.size.height)
        await scene.operate("scene.replicaSize") {
            guard let shown = window.window else {
                return
            }
            shown.setFrame(NSRect(origin: shown.frame.origin, size: size), display: false)
            shown.layoutIfNeeded()
        }
        try await scene.waitForRenderable()
        var trace: [String] = []
        if focusing {
            let made = Mutex(false)
            await scene.operate("scene.focusComposer") {
                guard let text = window.pane.composer?.textView else {
                    return
                }
                let result = window.window?.makeFirstResponder(text) ?? false
                made.withLock { $0 = result }
            }
            trace.append("made \(made.withLock { $0 }), then \(Self.responder(of: window))")
            try await scene.waitForRenderable()
            trace.append("at rest \(Self.responder(of: window))")
        }
        await scene.operate("scene.formatting") { window.pane.composerSurface.setFormattingShown(formatting) }
        let output = try await scene.render(RenderRequest(key: key, set: .r), into: folder)
        _ = try DesignAudits.write([output], surface: "replica-\(capture.state)", context: .other, into: folder)
        let reference = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(capture.reference)")
        let sideBySide = output.png.deletingLastPathComponent().appending(path: "\(capture.state).side-by-side.png")
        let wrote = FileManager.default.fileExists(atPath: reference.path(percentEncoded: false))
        if wrote {
            try SideBySide.write(reference: reference, render: output.png, to: sideBySide)
        }
        trace.append("after the render \(Self.responder(of: window))")
        let responder = window.window?.firstResponder
        let focused = responder.map { responder in window.pane.composer.map { responder === $0.textView } ?? false } ?? false
        var rowAvatar: AvatarContent?
        if let index = session.list.row(of: room), index < session.list.table.numberOfRows {
            rowAvatar = (session.list.table.rowView(atRow: index, makeIfNecessary: false) as? RoomListRowView)?.avatarContent
        }
        var introPerson: UserId?
        if case .known(let intro)? = window.timeline.model?.intro?.state {
            introPerson = intro.person
        }
        return ReplicaRender(
            output: output, sideBySide: wrote ? sideBySide : nil, threadRows: window.threadCard.timeline.displayed.count, composerFocused: focused,
            firstResponder: trace.joined(separator: "; "), fontFindings: FontAudit.findings(in: output.sidecar), directRowAvatar: rowAvatar,
            introPerson: introPerson)
    }

    /// The class of `window`'s first responder.
    private static func responder(of window: MainWindowController) -> String {
        window.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
    }

    /// Writes `type` with `content` into `room` as `account`.
    private func state(_ account: ModelAccount, in room: RoomId, type: String, content: JSONValue) async throws {
        _ = try await signedIn().request(
            account, on: scene.worlds.org, .put, "rooms/\(DesignCorpus.segment(room.rawValue))/state/\(type)/", body: content)
    }

    /// Gives `account` the display name `name` in `room`, as a client's profile change writes it into each room.
    private func name(_ account: ModelAccount, _ name: String, in room: RoomId) async throws {
        _ = try await signedIn().request(
            account, on: scene.worlds.org, .put,
            "rooms/\(DesignCorpus.segment(room.rawValue))/state/m.room.member/\(DesignCorpus.segment(account.userId.rawValue))",
            body: ["membership": "join", "displayname": .string(name)])
    }

    /// A room Fabric's account creates with `body` through its first device; the room's ID.
    private func create(_ body: JSONValue) async throws -> RoomId {
        let answer = try await signedIn().request(scene.noorAccount, on: scene.worlds.org, .post, "createRoom", body: body)
        guard case .object(let object) = answer, case .string(let id) = object[JSONKey("room_id")], let room = try? RoomId(id) else {
            throw CorpusFailure.world("createRoom answered \(answer)")
        }
        return room
    }
}

/// One of the capture's people.
struct ReplicaPerson {
    /// Their display name.
    let name: String
    /// Their first device.
    let account: ModelAccount
    /// Their peer.
    let peer: InProcessPeer
}

/// What a replica scene rendered.
struct ReplicaRender {
    /// The render.
    let output: RenderOutput
    /// The side-by-side PNG, when the capture is on this Mac.
    let sideBySide: URL?
    /// The rows the thread card showed.
    let threadRows: Int
    /// Whether the message box was the first responder.
    let composerFocused: Bool
    /// The first responder's class at the render.
    let firstResponder: String
    /// The text runs drawn outside Lato and Monaco (`fontsAreLatoOrMonaco`), reported for the area builders.
    let fontFindings: [DesignFinding]
    /// What the shown conversation's list row draws as its avatar.
    let directRowAvatar: AvatarContent?
    /// The person the conversation intro's facts name, as read from the store.
    let introPerson: UserId?

    /// What the render fails to show: the list's rows, the conversation table, the message box and each of `words`.
    func problems(expecting words: [String]) -> [String] {
        let sidecar = output.sidecar
        var problems: [String] = []
        if RenderedTranscript.listRows(in: sidecar).isEmpty {
            problems.append("the list pane shows no rows")
        }
        if RenderedTranscript.table(in: sidecar) == nil {
            problems.append("no conversation table is shown")
        }
        if !sidecar.views.contains(where: { $0.part == .composer && $0.visibility == .shown }) {
            problems.append("no message box is shown")
        }
        let drawn = RenderedTranscript.drawn(in: sidecar).joined(separator: "\n")
        for word in words where !drawn.contains(word) {
            problems.append("\(word.debugDescription) is not drawn")
        }
        return problems
    }
}

/// The side-by-side comparison image: the capture on the left at its own size, Fabric's render on the right scaled to the
/// capture's height, 16 pixels apart on white.
enum SideBySide {
    /// Writes the comparison of `reference` and `render` to `output` as a PNG.
    static func write(reference: URL, render: URL, to output: URL) throws {
        let capture = try image(at: reference)
        let fabric = try image(at: render)
        let height = capture.height
        let fabricWidth = Int((Double(fabric.width) * Double(height) / Double(fabric.height)).rounded())
        let gap = 16
        let width = capture.width + gap + fabricWidth
        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let scale = CGFloat(height) / CGFloat(fabric.height)
        let right = CIImage(cgImage: fabric).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: CGFloat(capture.width + gap), y: 0))
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: canvas)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let composed = CIContext().createCGImage(
                right.composited(over: CIImage(cgImage: capture).composited(over: white)), from: canvas, format: .RGBA8, colorSpace: space),
            let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)
        else {
            throw RenderFailure.encoding
        }
        CGImageDestinationAddImage(destination, composed, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw RenderFailure.write(output.path(percentEncoded: false), "the side-by-side PNG")
        }
    }

    /// The first image of the file at `url`.
    private static func image(at url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw RenderFailure.unreadable(url.path(percentEncoded: false))
        }
        return image
    }
}
