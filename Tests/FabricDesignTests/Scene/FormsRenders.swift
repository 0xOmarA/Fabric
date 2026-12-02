import AppKit
import FabricComponents
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricSearch
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The room forms of DESIGN.md 3.17 rendered light and dark: New Group or Room's three steps and space mode, and Add
/// People with suggestions, chips and results. Each sheet is drawn in its own window the way the window presents it,
/// and the words each render must show are read from its sidecar: the text runs and the other text it drew.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FormsRenders {
    /// The space in the list's scope for the renders that open in a space.
    static let scope = ScopeSpace(id: FormsRenderFixtures.room("!design:example.org"), name: "Fabric Design", mayAddRooms: true)

    /// New Group or Room: step 1 typed, step 2 in a space with the encryption and space switches, step 2 with Anyone
    /// and its address field, step 3 with chips, a refused create, an address the server answers as taken, and space
    /// mode's step 2, light and dark; each render reads its step and its buttons.
    @Test func newGroupSheetRendersEachStep() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let people = [
            PersonToken(user: try UserId("@alice:example.org"), name: "Alice Chen"), PersonToken(user: try UserId("@bob:example.org"), name: "Bob Ito"),
            PersonToken(unknown: "carol@"),
        ]
        let cases: [(state: String, step: Int, context: NewRoomContext, outcome: RoomCreationOutcome?, words: [String])] = [
            ("new-group-step1", 1, NewRoomContext(), nil, ["New Group or Room", "Step 1 of 3", "Next", "Name"]),
            ("new-group-step2-space", 2, NewRoomContext(space: Self.scope), nil, ["Who can join", "People in Fabric Design", "Step 2 of 3", "Add to Fabric Design"]),
            ("new-group-step2-address", 2, NewRoomContext(server: "example.org"), nil, ["Who can join", "Anyone", "Address", "#design-review:example.org"]),
            ("new-group-step3", 3, NewRoomContext(), nil, ["People", "Alice Chen", "Step 3 of 3", "Create"]),
            ("new-group-failed", 3, NewRoomContext(), .failed(.connection(.noAnswer)), [RoomAdminCopy.failure(.connection(.noAnswer)), "Create", "Step 3 of 3"]),
            (
                "new-group-address-taken", 3, NewRoomContext(server: "example.org"), .failed(.connection(.refused(.roomInUse))),
                ["That address is already taken.", "Change Address", "Step 3 of 3"]
            ),
            ("create-space-step2", 2, NewRoomContext(isSpace: true), nil, ["Create Space", "Who can join", "Step 2 of 3"]),
        ]
        var outputs: [(RenderOutput, [String])] = []

        // Act
        for entry in cases {
            for appearance in RenderSet.a.appearances {
                let model = CreateRoomModel(
                    creator: FormsRenderFixtures.Creator(outcome: entry.outcome ?? .created(FormsRenderFixtures.room("!new:example.org"))),
                    offer: RoomCreationOffer(spaceMembers: .offered, coCreators: .notOffered), time: ManualTimeSource().timeSource)
                let sheet = CreateRoomSheetController(model: model, context: entry.context)
                let window = FormsRenderFixtures.sheetWindow(sheet)
                /* The sheet's own opening draft (People in Fabric Design preselected in the space), with what was typed. */
                var draft = sheet.draft
                draft.name = "Design Review"
                draft.topic = "Reviews of the window shell and its cards"
                draft.people = entry.outcome == nil ? people : Array(people.prefix(2))
                if entry.state.contains("address") {
                    draft.rule = .public
                }
                sheet.prefill(draft, step: entry.step, editing: entry.step == 1)
                if entry.outcome != nil {
                    sheet.createPressed()
                    await model.settled()
                }
                let key = try RenderKey(surface: "s17", state: entry.state, appearance: appearance)
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), entry.words))
            }
        }

        // Assert
        #expect(outputs.count == cases.count * 2)
        for (output, words) in outputs {
            #expect(output.sidecar.render.size.width == 520, "\(output.sidecar.render)")
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// Add People: suggestions open under the field, two chips with a grey one, and the results after Add, light and
    /// dark; each render reads its title and what the state shows.
    @Test func addPeopleSheetRendersSuggestionsChipsAndResults() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let alice = try UserId("@alice:example.org")
        let ava = try UserId("@ava:example.org")
        let avaElsewhere = try UserId("@ava:matrix.org")
        let suggestions = PersonSuggestion.list([(alice, "Alice Chen"), (ava, "Ava Stone"), (avaElsewhere, "Ava Stone")])
        let title = InviteTitle(name: "design-review", glyph: .lock)
        var outputs: [(RenderOutput, [String])] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for state in ["add-people-suggestions", "add-people-chips", "add-people-results"] {
                let model = InviteModel(
                    room: FormsRenderFixtures.room("!design:example.org"), inviter: FormsRenderFixtures.Inviter(), people: FormsRenderFixtures.People(),
                    time: ManualTimeSource().timeSource)
                let sheet = InviteSheetController(model: model, title: title, server: "example.org") {}
                let window = FormsRenderFixtures.sheetWindow(sheet)
                var words = ["Add people to", "design-review"]
                switch state {
                case "add-people-suggestions":
                    sheet.prefill([], typing: "a", suggestions: suggestions, searching: true)
                    words += ["Alice Chen", "@ava:matrix.org", "Searching example.org"]
                case "add-people-chips":
                    sheet.prefill([PersonToken(user: alice, name: "Alice Chen"), PersonToken(unknown: "bob")])
                    words += ["Alice Chen", "Remove", "Add"]
                default:
                    sheet.prefill([PersonToken(user: alice, name: "Alice Chen"), PersonToken(user: ava, name: "Ava Stone"),
                                   PersonToken(user: avaElsewhere, name: "Ava Stone")])
                    sheet.add()
                    await model.settled()
                    words += ["Invited", "Already a member", "@ava:example.org", "@ava:matrix.org", "Done"]
                }
                let key = try RenderKey(surface: "s17", state: state, appearance: appearance)
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), words))
            }
        }

        // Assert
        #expect(outputs.count == 6)
        for (output, words) in outputs {
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
            /* Slack's details cards have no headings over them (`channel-management/022`). */
            if output.png.lastPathComponent.hasPrefix("settings-") {
                for heading in ["General", "Access", "History", "Advanced"] {
                    #expect(!lines.contains(heading), "\(heading) drawn over a card in \(output.png.lastPathComponent)")
                }
            }
        }
    }

    /// A successful empty Add People lookup explains how to continue without enabling Add for a partial name.
    @Test func addPeopleRendersAnEmptyDirectoryResult() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let query = "unmatched"

        // Act
        var outputs: [RenderOutput] = []
        for set in [RenderSet.a, .c] {
            for appearance in set.appearances {
                let model = InviteModel(
                    room: FormsRenderFixtures.room("!design:example.org"), inviter: FormsRenderFixtures.Inviter(), people: FormsRenderFixtures.People(),
                    time: ManualTimeSource().timeSource)
                let sheet = InviteSheetController(model: model, title: nil, server: "example.org") {}
                let window = FormsRenderFixtures.sheetWindow(sheet)
                sheet.prefill([], typing: query)
                model.suggestions.search(query)
                await model.suggestions.settled()
                let key = try RenderKey(surface: "s17", state: "add-people-empty-search", appearance: appearance, contrast: set.contrast)
                let output = try WindowRenderer.render(window, RenderRequest(key: key, set: set), into: folder)
                outputs.append(output)
            }
        }

        // Assert
        #expect(outputs.count == 4)
        for output in outputs {
            let lines = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains("No one found.", in: lines))
            #expect(RenderedText.contains("@name:example.org", in: lines))
            let hint = try #require(output.sidecar.views.first { $0.textRuns.contains { $0.text.hasPrefix("No one found.") } })
            #expect(hint.frame.height <= 19 && hint.textRuns.first?.size == 13)
            let add = try #require(output.sidecar.views.first { view in
                view.control != .notAControl && (view.accessibility?.label == FormsCopy.add || view.textRuns.contains { $0.text == FormsCopy.add })
            })
            #expect(add.control == .disabled)
        }
    }

    /// Browse Public Rooms as a page in the conversation card of the main window (3.16.1): the listing with every kind
    /// of row, a search with no results, a guest's page without the search field, and the first read's failures no
    /// picture showed before (C-159: the server out of reach, a server error, a server that hides its directory from
    /// guests), light and dark; each render reads the page's title, chip and band and what its state shows.
    /// A guest's states are drawn in a guest account's own window: a full account's scene wore its recovery band, which a
    /// guest's window never shows (HealthBanner gives a guest no encryption reminder).
    @Test func directoryPageRendersInTheConversationCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let rooms = FormsRenderFixtures.directoryRooms()
        let server = try ServerName("example.org")
        let cases: [(state: String, guest: Bool, search: String, failure: DirectoryAnswer?, words: [String])] = [
            ("directory-list", false, "", nil, ["Browse Public Rooms", "on example.org", "Climbing Club", "1,204 members", "Ask to Join", "View", "Have an address?"]),
            ("directory-no-results", false, "zzz", nil, ["Browse Public Rooms", "No Results", "Check the spelling or try a new search."]),
            ("directory-guest", true, "", nil, ["Browse Public Rooms", "on example.org", "Guest", "Have an address?"]),
            ("directory-offline", false, "", .failed(.connection(.offline)), ["Browse Public Rooms", RoomAdminCopy.failure(.connection(.offline))]),
            ("directory-failed", false, "", .failed(.connection(.serverUnavailable)),
             ["Browse Public Rooms", RoomAdminCopy.failure(.connection(.serverUnavailable))]),
            ("directory-guest-hidden", true, "", .hiddenFromGuests(server), ["Browse Public Rooms", GuestCopy.directoryHidden(server), FormsCopy.createAccount]),
        ]

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, _ in
            try await Self.drawDirectory(cases.filter { !$0.guest }, rooms: rooms, in: scene, into: folder)
        }
        let guestRun = try await DesignScene.run(cloning: DesignTemplateRecipe.guest) { scene, _ in
            try await Self.drawDirectory(cases.filter(\.guest), rooms: rooms, in: scene, into: folder)
        }

        // Assert
        #expect(run.value.count + guestRun.value.count == cases.count * 2)
        for (output, words) in run.value + guestRun.value {
            #expect(PixelSummary(output.criticPixels).distinctColours > 64, "\(output.png.lastPathComponent)")
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// Draws each directory case in `scene`'s window, light and dark: the page over the conversation card with the case's
    /// directory, search and access; the renders with the words each must show.
    static func drawDirectory(
        _ cases: [(state: String, guest: Bool, search: String, failure: DirectoryAnswer?, words: [String])], rooms: [PublicRoomSummary],
        in scene: DesignScene, into folder: RenderRunFolder
    ) async throws -> [(RenderOutput, [String])] {
        let window = try #require(scene.composition.window)
        var outputs: [(RenderOutput, [String])] = []
        for entry in cases {
            let access = AccountCapabilities(access: entry.guest ? .guest : .member, versions: .unknown(.notYetLoaded))
            let model = DirectoryModel(
                directory: FormsRenderFixtures.Directory(rooms: entry.search.isEmpty ? rooms : [], failure: entry.failure), capabilities: LiveCapabilities(access),
                time: scene.time.timeSource)
            await scene.operate("scene.browse") {
                let page = DirectoryPageController(model: model, server: "example.org")
                page.openPreview = { _ in }
                page.createAccount = entry.guest ? {} : nil
                window.slots.fill(.overlay, with: page)
                if !entry.search.isEmpty {
                    model.search(text: entry.search, server: nil)
                }
            }
            await model.settled()
            if entry.state == "directory-list", let knock = model.state.rooms.first(where: { $0.joinRule == .knock }),
                let joined = model.state.rooms.first(where: { $0.name?.revealForDisplay() == "Announcements" })
            {
                await scene.operate("scene.join") {
                    model.join(joined)
                }
                await model.settled()
                await scene.operate("scene.knock") {
                    model.knock(knock, message: "")
                }
                await model.settled()
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s16", state: entry.state, appearance: appearance)
                outputs.append((try await scene.render(RenderRequest(key: key), into: folder), entry.words))
            }
            await scene.operate("scene.closeBrowse") {
                window.slots.clear(.overlay)
            }
        }
        return outputs
    }

    /// The Settings tab (3.18) for an admin of an encrypted knock room and for a member who can change nothing, and the
    /// stacked Name and Photo, Who Can Join and Who Can Read History sheets, light and dark; each render reads its
    /// groups, rows and buttons.
    @Test func roomSettingsTabAndItsSheetsRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let room = FormsRenderFixtures.room("!design:example.org")
        let settings = RoomSettings(
            name: "Design Review", topic: "Weekly critique of the window shell and its cards", joinRule: .knock, history: .shared, encrypted: true, guests: .notAllowed)
        let plain = RoomSettings(name: "Board", topic: "", joinRule: .invite, history: .joined, encrypted: false, guests: .notAllowed)
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)))
        let rules: [JoinRuleKind] = [.invite, .knock, .publicRoom]
        var outputs: [(RenderOutput, [String])] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, shown, capabilities) in [("settings-admin", settings, LiveCapabilities(.member)), ("settings-read-only", plain, guest)] {
                let model = RoomSettingsModel(
                    room: room, settings: shown, joinRules: rules, editor: FormsRenderFixtures.Editor(), capabilities: capabilities, time: ManualTimeSource().timeSource)
                let tab = RoomSettingsTabController(model: model)
                let window = FormsRenderFixtures.sheetWindow(tab)
                let words =
                    state == "settings-admin"
                    ? [
                        "Name", "A conversation's name, topic and picture are not encrypted.", "Topic", "Who can join", "Encryption", "Edit",
                        "People who ask to join", "Joined members, all history", "Internal ID",
                    ]
                    : ["Name", "Add a topic", "Only admins can change this.", "Not encrypted", "Members, from when they joined"]
                let key = try RenderKey(surface: "s18", state: state, appearance: appearance, size: DesignSize(width: 560, height: 820))
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), words))
            }
            let model = RoomSettingsModel(
                room: room, settings: settings, joinRules: rules, editor: FormsRenderFixtures.Editor(), time: ManualTimeSource().timeSource)
            let sheets: [(String, SettingsEditSheet.Kind, RoomSettings, [String])] = [
                ("name-and-photo", .name, settings, ["Name and photo", "Edit", "Save Changes", "Cancel"]),
                ("who-can-join", .joinRule, settings.with(joinRule: .publicRoom), ["Who can join", "Only invited people", "People who ask to join", "Anyone"]),
                ("who-can-read-history", .history, settings.with(history: .joined), ["Who can read history", "Members, from when they joined", "New members can't read"]),
            ]
            for (state, kind, draft, words) in sheets {
                let sheet = SettingsEditSheet(model: model, kind: kind)
                let window = FormsRenderFixtures.sheetWindow(sheet)
                sheet.prefill(draft)
                let key = try RenderKey(surface: "s18", state: state, appearance: appearance)
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), words))
            }
        }

        // Assert
        #expect(outputs.count == 10)
        for (output, words) in outputs {
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// The space browser as a page in the conversation card (3.16.3): Fabric Design's children with joined rows, rows
    /// that offer Join, Ask to Join or say an invitation is needed, each with its join rule's glyph, and the footer's
    /// Join All, an empty space, and a space whose conversations have no names or long linked descriptions (the owner's
    /// report of 2026-11-24: never an ID, one line under every name), light and dark.
    @Test func spaceBrowserRendersInTheConversationCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let children = FormsRenderFixtures.spaceChildren()
        let cases: [(state: String, children: [SpaceChild], words: [String])] = [
            (
                "space-browser", children,
                ["Conversations in Fabric Design", "Everything about Fabric's design", "Fabric Design", "Joined", "Ask to Join", "You need an invitation", "Join All"]
            ),
            ("space-browser-empty", [], ["No Conversations", "Conversations added to Fabric Design appear here."]),
            (
                "space-browser-names", FormsRenderFixtures.unnamedSpaceChildren(),
                ["Alice Liddell", "Planning", "lobby", "Unnamed conversation", "Joined"]
            ),
        ]
        let absent: [String: [String]] = ["space-browser-names": ["!", ":example.org"]]

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, _ in
            let window = try #require(scene.composition.window)
            var outputs: [(RenderOutput, [String], [String])] = []
            for entry in cases {
                let model = SpaceExplorerModel(
                    space: FormsRenderFixtures.room("!fabric:example.org"), browser: FormsRenderFixtures.Space(children: entry.children), time: scene.time.timeSource)
                await scene.operate("scene.browseSpace") {
                    let page = SpaceBrowserPageController(model: model, spaceName: "Fabric Design", topic: "Everything about Fabric's design")
                    window.slots.fill(.overlay, with: page)
                }
                await model.settled()
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s16", state: entry.state, appearance: appearance)
                    outputs.append((try await scene.render(RenderRequest(key: key), into: folder), entry.words, absent[entry.state] ?? []))
                }
                await scene.operate("scene.closeSpace") {
                    window.slots.clear(.overlay)
                }
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == cases.count * 2)
        for (output, words, missing) in run.value {
            #expect(PixelSummary(output.criticPixels).distinctColours > 64, "\(output.png.lastPathComponent)")
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
            for word in missing {
                #expect(!lines.contains { $0.contains(word) }, "\(word) drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// Join All's states in the space browser (C-159): finding the space's other page with Cancel and nothing joined,
    /// the question naming how many rooms it joins and the room that takes a request, the joining count, and the
    /// report once one of the joins failed; light and dark, each drawing its own words. The other page and each join
    /// take the scene's clock, so every state is drawn while it lasts.
    @Test func spaceBrowserJoinAllStatesRender() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, _ in
            let window = try #require(scene.composition.window)
            let lab = SpaceChild(
                id: FormsRenderFixtures.room("!glass:example.org"), name: UserText("Glass Lab"), topic: UserText("Experiments with Liquid Glass"),
                memberCount: 9, isSpace: false, joined: false)
            let browser = FormsRenderFixtures.SlowSpace(time: scene.time.timeSource, first: FormsRenderFixtures.spaceChildren(), second: [lab])
            let model = SpaceExplorerModel(space: FormsRenderFixtures.room("!fabric:example.org"), browser: browser, time: scene.time.timeSource)
            await scene.operate("scene.browseSpace") {
                window.slots.fill(.overlay, with: SpaceBrowserPageController(model: model, spaceName: "Fabric Design", topic: "Everything about Fabric's design"))
            }
            try await scene.settle("the space's first page") { model.state.activity == .idle && !model.state.children.isEmpty }
            var outputs: [(RenderOutput, [String])] = []
            func draw(_ state: String, _ words: [String]) async throws {
                for appearance in RenderSet.a.appearances {
                    try await ShellRenders.appear(appearance, in: scene)
                    let key = try RenderKey(surface: "s16", state: state, appearance: appearance)
                    outputs.append((try await scene.render(RenderRequest(key: key), into: folder), words))
                }
            }
            await scene.operate("scene.joinAll") { model.joinAll() }
            try await draw("space-browser-join-all-finding", [FormsCopy.findingEveryRoom("Fabric Design"), FormsCopy.findingJoinsNothing, FormsCopy.cancel])
            try await scene.settleOnClock("Join All's question", within: .seconds(30)) {
                if case .asking = model.state.activity { true } else { false }
            }
            try await draw(
                "space-browser-join-all-question",
                [FormsCopy.joinAllQuestion(count: 2, space: "Fabric Design"), FormsCopy.joinAllLeavesAsking(["Motion"]), "Glass Lab", FormsCopy.join])
            await scene.operate("scene.confirmJoinAll") { model.confirmJoinAll() }
            try await draw("space-browser-join-all-joining", [FormsCopy.joiningRooms(remaining: 2)])
            try await scene.settleOnClock("Join All's report", within: .seconds(30)) {
                if case .joinedAll = model.state.notice { true } else { false }
            }
            let report = try #require(model.state.notice.map(RoomCopy.notice))
            try await draw("space-browser-join-all-partial", [report])
            await scene.operate("scene.closeSpace") { window.slots.clear(.overlay) }
            return outputs
        }

        // Assert
        #expect(run.value.count == 8)
        for (output, words) in run.value {
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// A link's join sheets (3.15.5, `joinSheetQuotesTheRoom`): the Join sheet quotes the room in its card, the Ask to
    /// join sheet adds the account, its sentence and the request field, and a room with neither address nor member
    /// count has no card; light and dark.
    @Test func joinSheetQuotesTheRoom() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let climbing = JoinSheetRoom(id: "!climbing:example.org", name: "Climbing Club", address: "#climbing:example.org", memberCount: 212)
        let knock = JoinSheetRoom(id: "!knock:example.org", name: "Knock Club", address: "#knock:example.org", memberCount: 38, account: "@noor:example.org")
        let bare = JoinSheetRoom(id: "!bare:example.org", name: nil, address: nil, memberCount: nil)
        let bareElsewhere = JoinSheetRoom(id: "!bare:matrix.example.net", name: nil, address: nil, memberCount: nil)
        let cases: [(String, JoinSheetRoom, Bool, [String], [String])] = [
            ("join-sheet", climbing, false, ["Join \u{201C}Climbing Club\u{201D}?", "Climbing Club", "212 members", "Cancel", "Join"], []),
            ("ask-sheet", knock, true, ["Ask to join", "Knock Club", "38 members", "You're asking as @noor:example.org", "Add a message (optional)", "Ask to Join"], []),
            ("join-sheet-no-card", bare, false, ["Join \u{201C}Unnamed conversation\u{201D}?", "Cancel", "!bare:example.org"], ["members", "!bare:matrix.example.net"]),
            ("join-sheet-other-server", bareElsewhere, false, ["Join \u{201C}Unnamed conversation\u{201D}?", "Cancel", "!bare:matrix.example.net"], ["members", "!bare:example.org"]),
        ]
        var outputs: [(RenderOutput, [String], [String])] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, room, asking, words, absent) in cases {
                let sheet = JoinSheetController(room: room, asking: asking) { _ in }
                let window = FormsRenderFixtures.sheetWindow(sheet)
                let key = try RenderKey(surface: "s15", state: state, appearance: appearance)
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), words, absent))
            }
        }

        // Assert
        #expect(outputs.count == 8)
        for (output, words, absent) in outputs {
            #expect(output.sidecar.render.size.width == 440, "\(output.sidecar.render)")
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
            for word in absent {
                #expect(!RenderedText.contains(word, in: lines), "\(word) drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// Ask to Join's popover on a directory or space row (3.16.2): 300 pt, the request field and Send Request, empty and
    /// with a message typed, light and dark, drawn in its popover card (`CardPopover`: Slack's card with its corners, edge,
    /// fill and shadow, no arrow) in a window of its own, the card's shadow margin round it.
    @Test func askToJoinPopoverRenders() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        var outputs: [(RenderOutput, [String])] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, message) in [("ask-popover", ""), ("ask-popover-typed", "Hi, I climb on weekends")] {
                let ask = AskToJoinPopoverController { _ in }
                let popover = CardPopover(content: ask)
                let window = FormsRenderFixtures.cardWindow(popover)
                ask.messageBox.text = message
                ask.messageBox.showEditingLook(!message.isEmpty)
                let size = DesignSize(width: Int(popover.size.width), height: Int(popover.size.height))
                let key = try RenderKey(surface: "s16", state: state, appearance: appearance, size: size)
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), message.isEmpty ? ["Add a message", "Send Request"] : ["Hi, I climb", "Send Request"]))
            }
        }

        // Assert
        #expect(outputs.count == 4)
        for (output, words) in outputs {
            #expect(output.sidecar.render.size.width == 300 + 2 * Int(CardPopoverFrame.margin), "\(output.sidecar.render)")
            let lines = RenderedText.texts(in: output.sidecar)
            for word in words {
                #expect(RenderedText.contains(word, in: lines), "\(word) not drawn in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }
}

/// The doubles and the window the form renders use.
@MainActor
enum FormsRenderFixtures {
    /// The room ID `raw`.
    static func room(_ raw: String) -> RoomId {
        try! RoomId(raw)
    }

    /// A window holding `popover`'s card as the screen shows it over the page that opened it (the directory's
    /// `cardBackground`), its shadow's margin round it: no titlebar and no window controls.
    static func cardWindow(_ popover: CardPopover) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: popover.size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.removeFromSuperview()
        }
        let page = FixtureWindows.swatch(frame: CGRect(origin: .zero, size: popover.size), colour: FabricColor.color(.cardBackground))
        popover.frame.frame = page.bounds
        popover.frame.autoresizingMask = [.width, .height]
        page.addSubview(popover.frame)
        window.contentView = page
        return window
    }

    /// A window presenting `controller` as a sheet presents it: no titlebar and no window controls, the sheet's own
    /// close ×.
    static func sheetWindow(_ controller: NSViewController) -> NSWindow {
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.removeFromSuperview()
        }
        window.isReleasedWhenClosed = false
        return window
    }

    /// Creates nothing and answers `outcome`.
    struct Creator: RoomCreating {
        /// The answer.
        let outcome: RoomCreationOutcome

        /// Answers at once.
        func create(_ spec: CreateRoomSpec) async -> RoomCreationOutcome {
            outcome
        }
    }

    /// Invites Alice and finds Ava already a member.
    struct Inviter: RoomInviting {
        /// Answers by person.
        func invite(_ user: UserId, to room: RoomId) async -> InviteOutcome {
            user.rawValue.hasPrefix("@alice") ? .invited : .alreadyMember
        }
    }

    /// The rooms of the directory renders: one of each row Browse Public Rooms draws.
    static func directoryRooms() -> [PublicRoomSummary] {
        let room: (String, String, String?, Int, Bool, JoinRule?) -> PublicRoomSummary = { id, name, topic, count, readable, rule in
            PublicRoomSummary(
                id: Self.room("!\(id):example.org"), name: UserText(name), topic: topic.map(UserText.init), alias: nil, memberCount: count,
                worldReadable: readable, joinRule: rule)
        }
        return [
            room("climbing", "Climbing Club", "Routes, gear and weekend trips", 1204, true, .public),
            room("announcements", "Announcements", "News from the Fabric team", 812, false, nil),
            room("knock", "Knock Club", "Introduce yourself when you ask", 38, false, .knock),
            room("design", "Design Team", "Members of Fabric Design can join", 24, false, .restricted),
            room("board", "Board", "Quarterly planning", 7, false, .invite),
            room("garden", "Garden Notes", "Seeds, soil and what grew this year", 56, true, .knock),
        ]
    }

    /// A directory listing `rooms` for an empty search and nothing for a search with terms, or answering every search
    /// with `failure`; joins and knocks succeed.
    struct Directory: RoomDirectorySearching {
        /// The rooms listed.
        let rooms: [PublicRoomSummary]
        /// The answer to every search instead of a page, when given.
        var failure: DirectoryAnswer?

        /// The rooms for an empty search, none otherwise, or the failure.
        func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
            failure ?? .page(DirectoryPage(rooms: query.text.isEmpty ? rooms : [], nextBatch: query.text.isEmpty ? "next" : nil))
        }

        /// Joined, or knocked for a knock room.
        func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
            action == .knock ? .knocked : .joined
        }
    }

    /// Applies every change.
    struct Editor: RoomSettingsEditing {
        /// Applied.
        func apply(_ change: RoomSettingChange, in room: RoomId) async -> RoomSettingOutcome {
            .applied
        }
    }

    /// A space's children as the hierarchy names them for the owner's report of 2026-11-24: a direct conversation named
    /// after its person, a description of three lines with a long link, one named by its address only and one with no
    /// name at all.
    static func unnamedSpaceChildren() -> [SpaceChild] {
        let topic = "Agenda and notes for every week\nhttps://docs.example.net/planning/2026/agenda-and-minutes-for-the-whole-team\nThird line"
        return [
            SpaceChild(
                id: room("!dm:example.org"), name: UserText("Alice Liddell"), topic: nil, memberCount: 2, isSpace: false, joined: true,
                face: .person(try! UserId("@alice:example.org"))),
            SpaceChild(id: room("!long:example.org"), name: UserText("Planning"), topic: UserText(topic), memberCount: 45, isSpace: false, joined: true),
            SpaceChild(id: room("!aliased:example.org"), name: UserText("lobby"), topic: nil, memberCount: 3, isSpace: false, joined: false),
            SpaceChild(id: room("!bare:example.org"), name: nil, topic: nil, memberCount: 1, isSpace: false, joined: false),
        ]
    }

    /// The children of the space browser's render.
    static func spaceChildren() -> [SpaceChild] {
        [
            SpaceChild(id: room("!review:example.org"), name: UserText("Design Review"), topic: UserText("Weekly critique of the shell"), memberCount: 24, isSpace: false, joined: true),
            SpaceChild(id: room("!tokens:example.org"), name: UserText("Tokens"), topic: UserText("Colour, type and spacing roles"), memberCount: 11, isSpace: false, joined: false),
            SpaceChild(
                id: room("!motion:example.org"), name: UserText("Motion"), topic: UserText("Springs, fades and the slide"), memberCount: 8, isSpace: false, joined: false,
                joinRule: .knock),
            SpaceChild(
                id: room("!board:example.org"), name: UserText("Board"), topic: UserText("Quarterly planning"), memberCount: 7, isSpace: false, joined: false,
                joinRule: .invite),
            SpaceChild(id: room("!research:example.org"), name: UserText("Research"), topic: nil, memberCount: 132, isSpace: false, joined: true),
        ]
    }

    /// A space whose hierarchy is `children`, one page; joins succeed.
    struct Space: SpaceBrowsing {
        /// The children.
        let children: [SpaceChild]

        /// One page.
        func children(of space: RoomId, after: String?) async -> SpaceChildrenAnswer {
            .page(SpaceChildrenPage(children: children, nextBatch: nil))
        }

        /// Joined.
        func join(_ child: SpaceChild) async -> JoinAnswer {
            .joined
        }

        /// Asked.
        func knock(_ child: SpaceChild, reason: StatedReason) async -> JoinAnswer {
            .queued
        }
    }

    /// Fabric Design's children over two pages, the second and every join answered only after the scene's clock
    /// moves (3 s each), and the join of Tokens refused: Join All's finding, question, joining and partial report
    /// each last long enough to be drawn.
    struct SlowSpace: SpaceBrowsing {
        /// The scene's clock.
        let time: TimeSource
        /// The first page.
        let first: [SpaceChild]
        /// The second page.
        let second: [SpaceChild]

        /// The listed children with a further page, then Glass Lab.
        func children(of space: RoomId, after: String?) async -> SpaceChildrenAnswer {
            guard after != nil else {
                return .page(SpaceChildrenPage(children: first, nextBatch: "2"))
            }
            try? await time.continuous.sleep(for: .seconds(3))
            return .page(SpaceChildrenPage(children: second, nextBatch: nil))
        }

        /// Joined after 3 s; Tokens is refused.
        func join(_ child: SpaceChild) async -> JoinAnswer {
            try? await time.continuous.sleep(for: .seconds(3))
            return child.name?.revealForDisplay() == "Tokens" ? .failed(.connection(.noAnswer)) : .joined
        }

        /// Asked.
        func knock(_ child: SpaceChild, reason: StatedReason) async -> JoinAnswer {
            .queued
        }
    }

    /// Finds no one.
    struct People: PeopleFinding {
        /// An empty result.
        func people(matching text: UserText) async throws(StoreFailure) -> PeopleSearchResult {
            PeopleSearchResult(people: [], serverFailure: nil)
        }
    }
}
