import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestViews
import FabricUI
import FabricWork
import Foundation
import Testing

/// New Room through the production composition (W12.1, W12.2; R023, R052, R058, R060, owner decisions 3 and 15): the
/// window's creator records the `createRoom` request it built for the server's room versions, refuses before queueing
/// what the server or the space does not allow, and hands a room created in a space to its creation intent, which lists
/// it in the space once it exists; the New Room form offers what the stored server facts allow.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomCreationCompositionTests {
    /// A space in which the account is an admin.
    static let team = try! RoomId("!team:fabric.test")
    /// A space in which the account is an ordinary member.
    static let club = try! RoomId("!club:fabric.test")
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
    /// Power levels in which only Alice is an admin, so the account is below the default state level of 50.
    static let alicePower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100}}"#)
    /// A server whose default version 6 has no `restricted` rule and whose newest stable version is 12.
    static let modern = #"{"capabilities":{"m.room_versions":{"default":"6","available":{"6":"stable","9":"stable","12":"stable","13":"unstable"}}}}"#
    /// A server that creates rooms in version 6 only.
    static let old = #"{"capabilities":{"m.room_versions":{"default":"6","available":{"6":"stable"}}}}"#

    /// Launches over one room, the spaces `team` (the account an admin) and `club` (an ordinary member), with the server
    /// facts' capabilities `capabilities`. The scene's wire answers no `createRoom`, so a queued creation stays queued.
    static func launch(capabilities: String) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 1) { scene, account in
            let room = try RoomId("!room0:fabric.test")
            try await scene.join(
                [
                    SceneRoom(room: Self.team, name: "Team", children: [room], state: [Self.ownPower]),
                    SceneRoom(room: Self.club, name: "Club", children: [room], state: [Self.alicePower]),
                ], in: account.key)
            try await scene.recordFacts(versions: ["v1.12"], capabilities: capabilities, of: account.key)
        }
    }

    /// Submits `spec` through the window's creator, run as an operation of the scene (`AppScene.begin(_:_:)`), and
    /// returns as soon as the creator answers (a refusal before queueing) or a new creation intent is in the store (the
    /// creation was queued; the creator would wait for a server the scene does not answer, so it is cancelled, and its
    /// end is awaited through the scene too). Both are read by the scene's wait, now, at every commit of the window's feed
    /// and at rest (`AppScene.committed(feed:_:)`), never from a clock; `nil` once the scene came to rest with neither,
    /// where the wait recorded its issue.
    static func submit(
        _ spec: CreateRoomSpec, through open: OpenWindow, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> CreatorAnswer? {
        let creator = open.session.surface.forms.creator
        let scene = open.scene
        let before = try await Self.creations(in: open)
        let creating = scene.begin("test.createRoom") { await creator.create(spec) }
        let answer = await scene.committed(feed: open.session.surface.feed, sourceLocation: sourceLocation) { () async -> CreatorAnswer? in
            if let outcome = creating.value {
                return .answered(outcome)
            }
            guard let now = try? await Self.creations(in: open), now > before else {
                return nil
            }
            return .queued
        }
        creating.cancel()
        _ = await scene.result(of: creating, sourceLocation: sourceLocation)
        return answer
    }

    /// How many creation intents the account's store holds, live or ended.
    static func creations(in open: OpenWindow) async throws -> Int {
        try await open.scene.intentKinds(of: open.account.key).filter { $0 == CreateRoomKind.id.rawValue }.count
    }

    /// A private encrypted room and a public space submitted through the window's creator record the request of their
    /// kind: visibility and preset, the address, the space type and `events_default` 100 only for the space, the
    /// encryption state only for the encrypted room, and no room version for rooms the server's default can hold.
    @Test func newRoomFormSendsTheRequestPerKind() async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        let room = CreateRoomSpec(name: "Plans", topic: "Weekly", visibility: .privateRoom, encrypted: true, addressLocalPart: nil, invitees: [], isSpace: false)
        let space = CreateRoomSpec(name: "Guild", topic: nil, visibility: .publicRoom, encrypted: false, addressLocalPart: "guild", invitees: [], isSpace: true)

        let answers = [try await Self.submit(room, through: open), try await Self.submit(space, through: open)]
        guard answers == [.queued, .queued] else {
            Issue.record("the creations were answered \(answers)")
            await open.close()
            return
        }
        let requests = try await open.payloads(of: CreateRoomKind.self, count: 2).map(\.request)
        await open.close()

        #expect(requests.map(\.visibility) == [.private, .public])
        #expect(requests.map(\.preset) == [.privateChat, .publicChat])
        #expect(requests.map(\.roomAliasName) == [nil, "guild"])
        #expect(requests.map(\.topic) == ["Weekly", nil])
        #expect(requests.map { $0.creationContent?["type"] } == [nil, "m.space"])
        #expect(requests.map { $0.initialState?.map(\.type) } == [["m.room.encryption"], []])
        #expect(requests.map(\.powerLevelContentOverride) == [nil, ["events_default": 100]])
        #expect(requests.map(\.roomVersion) == [nil, nil])
    }

    /// A room for the members of a space, created inside it, is recorded in the newest stable version the server lists
    /// with `restricted` (its default has none), with the `restricted` rule naming the space and the canonical parent in
    /// its initial state, and its creation names the space as its purpose, so the creation intent itself lists the room
    /// in the space once it exists (CR-W12-98), with no further step of the form.
    @Test func createRoomRestrictedToASpaceWritesTheAllowRuleAndHandsItsPlaceToTheCreation() async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        let spec = CreateRoomSpec(
            name: "Plans", topic: nil, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [], isSpace: false,
            joining: .spaceMembers(Self.team), place: .inSpace(Self.team))

        let answer = try await Self.submit(spec, through: open)
        guard answer == .queued else {
            Issue.record("the creation was answered \(String(describing: answer))")
            await open.close()
            return
        }
        let payloads = try await open.payloads(of: CreateRoomKind.self, count: 1)
        await open.close()

        #expect(payloads.map(\.purpose) == [.roomInSpace(Self.team)])
        #expect(payloads.map(\.request.roomVersion) == ["12"])
        #expect(payloads.map { $0.request.initialState?.map(\.type) } == [["m.room.join_rules", "m.space.parent"]])
        #expect(
            payloads.map { $0.request.initialState?.map(\.content) }
                == [
                    [
                        ["join_rule": "restricted", "allow": [["type": "m.room_membership", "room_id": "!team:fabric.test"]]],
                        ["via": ["fabric.test"], "canonical": true],
                    ]
                ])
    }

    /// What the server or the space does not allow is refused before anything is queued: a space-members room on a
    /// server with no version that has `restricted`, a room in a space where the account may not add rooms, and a topic
    /// over the limit handed to the backend directly.
    @Test func creationTheServerOrTheSpaceDoesNotAllowIsRefusedBeforeQueueing() async throws {
        let open = try await Self.launch(capabilities: Self.old)
        let spec = { (joining: CreationJoining, place: CreationPlace, topic: String?) in
            CreateRoomSpec(
                name: "Plans", topic: topic, visibility: .privateRoom, encrypted: false, addressLocalPart: nil, invitees: [], isSpace: false,
                joining: joining, place: place)
        }
        let long = String(repeating: "t", count: RoomTopicLimit.maximum + 1)

        let restricted = try await Self.submit(spec(.spaceMembers(Self.team), .standalone, nil), through: open)
        let club = try await Self.submit(spec(.byVisibility, .inSpace(Self.club), nil), through: open)
        let topic = try await Self.submit(spec(.byVisibility, .standalone, long), through: open)
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        #expect(restricted == .answered(.refused(.versionNotOffered)))
        guard case .answered(.refused(.placement(.belowChildLevel(.belowLevel(let required))))) = club else {
            Issue.record("the room in the club was \(String(describing: club))")
            return
        }
        #expect(required.level == 50)
        #expect(topic == .answered(.refused(.topicTooLong(maximum: 1_000))))
        #expect(!kinds.contains(CreateRoomKind.id.rawValue))
    }

    /// File › New Room uses the stored default version for access rules and an offered stable version for co-creators.
    @Test func newRoomFormOffersWhatTheStoredRoomVersionsAllow() async throws {
        let open = try await Self.launch(capabilities: Self.modern)

        open.window.perform(.newRoom)
        let form = open.window.form?.kind
        let offer = open.session.creationOffer
        await open.close()

        guard case .createRoom(let model) = form else {
            Issue.record("New Room did not show its form")
            return
        }
        #expect(offer == RoomCreationOffer(spaceMembers: .notOffered, coCreators: .offered))
        #expect(model.offer == offer)
    }

    /// Server facts the owning runtime records while the window is open move the session's offer with them: a server
    /// that creates rooms in version 6 only starts listing version 12, so the session and the next File › New Room
    /// form offer co-creators without the window being opened again. The scene's wait reads the
    /// session's capabilities, which the same read of the stored facts updates in the main-actor turn that updates the
    /// offer, and fails once the scene comes to rest without them.
    @Test func creationOfferFollowsServerFactsRecordedWhileTheWindowIsOpen() async throws {
        let open = try await Self.launch(capabilities: Self.old)
        await open.waitUntilOwned()
        let owner = try #require(await open.composition.process?.runtime.coordinator.runtime(of: open.account.key))
        let newer = try Self.facts(versions: ["v1.12", "v1.13"], capabilities: Self.modern)
        let before = open.session.creationOffer

        _ = try await owner.writer.write(.commandImport(TraceID.random()), context: AppScene.context) { txn throws(StoreFailure) in
            try ServerFactsRecord.record(newer, in: &txn)
        }
        await open.scene.settle { open.session.capabilities.current.versions == newer.versions }
        let after = open.session.creationOffer
        open.window.perform(.newRoom)
        let form = open.window.form?.kind
        await open.close()

        #expect(before == .plainRoomsOnly)
        #expect(after == RoomCreationOffer(spaceMembers: .notOffered, coCreators: .offered))
        guard case .createRoom(let model) = form else {
            Issue.record("New Room did not show its form")
            return
        }
        #expect(model.offer == after)
    }

    /// File › Create Space…, chosen in the menu bar, opens New Group or Room's sheet in space mode, and with a space as the list's scope New
    /// Group or Room opens in it, its Add to the space switch offered only where the account meets the space's
    /// `m.space.child` level: in the team (an admin) and not in the club (an ordinary member) (DESIGN.md 3.17.2). New
    /// Group or Room follows the space the window shows, which changes with its rows, so each step waits for them.
    @Test func createSpaceAndTheScopedSpaceOpenTheSheetInTheirMode() async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        let sheet = { open.window.form?.window.contentViewController as? CreateRoomSheetController }
        let item = try #require(Self.items(of: open.window.menuBar.menu).first { $0.action == FabricMenuAction.createSpace.selector })

        let enabled = open.window.router.validateMenuItem(item)
        open.window.router.perform(.createSpace, sender: item)
        let spaceMode = sheet()?.context
        open.session.rail.click(Self.team)
        await open.scene.settle { open.session.rail.chosen == Self.team }
        open.window.perform(.newRoom)
        await open.scene.settle { sheet()?.context.space?.id == Self.team }
        let team = sheet()?.context
        open.session.rail.click(Self.club)
        await open.scene.settle { open.session.rail.chosen == Self.club }
        open.window.perform(.newRoom)
        await open.scene.settle { sheet()?.context.space?.id == Self.club }
        let club = sheet()?.context
        await open.close()

        #expect(enabled)
        #expect(spaceMode?.isSpace == true && spaceMode?.space == nil)
        #expect(team?.isSpace == false && team?.space?.mayAddRooms == true)
        #expect(club?.space?.mayAddRooms == false)
    }

    /// A room created from New Group or Room's sheet, driven to the end through the window (DESIGN.md 3.17.2): the
    /// server answers `POST /createRoom` once, the creation intent records the room, and the window, the sheet's owner,
    /// closes the sheet and shows the new room.
    @Test(arguments: [false, true])
    func createdRoomClosesTheSheetAndShowsTheRoom(fromDirectory: Bool) async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        await open.waitUntilOwned()
        let made = try RoomId("!made:fabric.test")
        /* A command imported from the window's inbox is read back before its non-idempotent request (BB-A19): no joined
           room carries its key, so the request is sent. */
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)
        open.scene.transport.answer(.post, "/_matrix/client/v3/createRoom", status: 200, body: #"{"room_id":"!made:fabric.test"}"#)
        if fromDirectory {
            open.window.perform(.joinRoom)
            #expect(open.window.directoryPage != nil)
        }
        open.window.perform(.newRoom)
        let sheet = try #require(open.window.form?.window.contentViewController as? CreateRoomSheetController)
        var draft = sheet.draft
        draft.name = "Plans"
        open.scene.prompts.holds = true

        sheet.prefill(draft, step: 3)
        await open.scene.settled { sheet.createPressed() }
        let first = try #require(open.scene.prompts.held.last)
        let pendingRequests = open.scene.transport.count(.post, "/_matrix/client/v3/createRoom")
        first.answer(.cancelled)
        let editable = sheet.model.state == .editing([], nil)
        sheet.createPressed()
        let next = try #require(open.scene.prompts.held.last)
        next.answer(.confirmed)
        await open.scene.settle { open.window.form == nil }
        let state = sheet.model.state
        let shown = open.session.shownRoom
        let uncovered = open.window.directoryPage == nil
        let requests = open.scene.transport.count(.post, "/_matrix/client/v3/createRoom")
        let openingName = open.window.header.content?.name
        _ = await open.scene.rest()
        let waitingName = open.window.header.content?.name
        await open.close()

        #expect(pendingRequests == 0 && editable && first !== next)
        #expect(state == .created(made))
        #expect(open.window.form == nil)
        #expect(shown == made && uncovered)
        #expect(openingName == "Plans")
        #expect(waitingName == "Plans")
        #expect(requests == 1)
    }

    /// The directory still holds the old space membership when the server returns the new room ID.
    @Test(arguments: [true, false])
    func creatingFromASpaceKeepsTheChosenPlacementUntilSync(addToSpace: Bool) async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        await open.waitUntilOwned()
        let made = try RoomId("!made:fabric.test")
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)
        open.scene.transport.answer(.post, "/_matrix/client/v3/createRoom", status: 200, body: #"{"room_id":"!made:fabric.test"}"#)
        open.session.rail.click(Self.team)
        await open.scene.settle { open.session.rail.chosen == Self.team && open.session.shownRoom == open.rooms[0] }
        open.window.perform(.joinRoom)
        open.window.perform(.newRoom)
        await open.scene.settle { open.window.form != nil }
        let sheet = try #require(open.window.form?.window.contentViewController as? CreateRoomSheetController)
        var draft = sheet.draft
        draft.name = "Print proofs"
        draft.addToSpace = addToSpace
        sheet.prefill(draft, step: 3)
        open.scene.prompts.confirmation = .confirmed
        sheet.createPressed()
        await open.scene.settle { open.session.shownRoom == made }
        _ = await open.scene.rest()
        #expect(open.session.shownRoom == made)
        #expect(open.session.listModel.filter == (addToSpace ? .space(Self.team) : .all))
        #expect(open.session.rail.chosen == (addToSpace ? Self.team : nil))
        await open.close()
    }

    /// A creation the server refuses because the account reached a limit (`M_USER_LIMIT_EXCEEDED`) says so beside the
    /// control that failed, "You've reached a limit on fabric.test.", in place of the general refusal, and offers no Try
    /// Again, since the same request would be refused again (DESIGN 3.21.3; C-303: the form said only "The server refused
    /// the request."). Fails if the general sentence shows, the server is not named, or a Try Again is offered.
    @Test func creationRefusedForAnAccountLimitSaysSoWithoutTryAgain() async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/createRoom", status: 403,
            body: #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"You have created too many rooms.","can_upgrade":true}"#)
        open.window.perform(.newRoom)
        let sheet = try #require(open.window.form?.window.contentViewController as? CreateRoomSheetController)
        var draft = sheet.draft
        draft.name = "Plans"

        sheet.prefill(draft, step: 3)
        await open.scene.settled { sheet.createPressed() }
        await open.scene.settle {
            if case .editing(_, let failure) = sheet.model.state { return failure != nil }
            return false
        }
        sheet.view.layoutSubtreeIfNeeded()
        let texts = Self.texts(in: sheet.view)
        let retry = Self.buttonTitles(in: sheet.view).contains(FormsCopy.tryAgain)
        await open.close()

        #expect(texts.contains { $0.hasPrefix("You've reached a limit on fabric.test.") }, "\(texts)")
        #expect(!texts.contains("The server refused the request."), "\(texts)")
        #expect(!retry)
    }

    /// A creation refused for an account limit the server says can be raised (`can_upgrade: true`) says so after the line,
    /// "You've reached a limit on fabric.test. This limit can be raised.", and Learn More opens the limit's page: the
    /// queued creation keeps the limit's facts with its refusal, which kept only the error code before (DESIGN 3.21.3;
    /// C-303). Fails if the second sentence or Learn More is missing, or Learn More opens anything else.
    @Test func creationRefusedForARaisableLimitSaysItCanBeRaised() async throws {
        let open = try await Self.launch(capabilities: Self.modern)
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/createRoom", status: 403,
            body: Self.raisableLimitAnswer)
        open.window.perform(.newRoom)
        let sheet = try #require(open.window.form?.window.contentViewController as? CreateRoomSheetController)
        var opened: [URL] = []
        sheet.openPage = { opened.append($0) }
        var draft = sheet.draft
        draft.name = "Plans"

        sheet.prefill(draft, step: 3)
        await open.scene.settled { sheet.createPressed() }
        await open.scene.settle {
            if case .editing(_, let failure) = sheet.model.state { return failure != nil }
            return false
        }
        sheet.view.layoutSubtreeIfNeeded()
        let texts = Self.texts(in: sheet.view)
        let learnMore = TestViews.all(NSButton.self, in: sheet.view).first { $0.title == FormsCopy.learnMore }
        learnMore?.performClick(nil)
        await open.close()

        #expect(texts.contains("You've reached a limit on fabric.test. This limit can be raised."), "\(texts)")
        #expect(learnMore != nil && opened == [URL(string: "https://fabric.test/plans")!], "\(opened)")
    }

    /// A creation refused for an account limit that can be raised, with its page.
    static let raisableLimitAnswer =
        #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"You have created too many rooms.","can_upgrade":true,"info_uri":"https://fabric.test/plans"}"#

    /// The words of every text field under `view`.
    static func texts(in view: NSView) -> [String] {
        ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }

    /// The titles of every button under `view`.
    static func buttonTitles(in view: NSView) -> [String] {
        TestViews.all(NSButton.self, in: view).map(\.title)
    }

    /// Every item of `menu` and its submenus.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map { items(of: $0) } ?? []) }
    }

    /// Server facts whose server advertises `versions` and answered `/capabilities` with the JSON text `capabilities`.
    static func facts(versions: [String], capabilities: String) throws -> ServerFacts {
        ServerFacts(
            versions: .known(SupportedVersions(versions: versions)),
            capabilities: .known(try ServerCapabilities(json: try JSONDocument.parse(Array(capabilities.utf8)).root)),
            mediaConfig: .unknown(.notYetLoaded), authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(2))
    }
}

/// How one submission through the window's creator went, without a server to answer it.
enum CreatorAnswer: Equatable, Sendable {
    /// The creator answered at once: a refusal before anything was queued.
    case answered(RoomCreationOutcome)
    /// The creation was queued: its intent is in the store.
    case queued
}
