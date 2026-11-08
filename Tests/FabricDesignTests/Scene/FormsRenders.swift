import AppKit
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
/// and the words each render must show are read from its picture.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FormsRenders {
    /// The space in the list's scope for the renders that open in a space.
    static let scope = ScopeSpace(id: FormsRenderFixtures.room("!design:example.org"), name: "Fabric Design")

    /// New Group or Room: step 1 typed, step 2 in a space with the encryption and space switches, step 3 with chips,
    /// a refused create, and space mode's step 2, light and dark; each render reads its step and its buttons.
    @Test func newGroupSheetRendersEachStep() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        var draft = NewRoomDraft()
        draft.name = "Design Review"
        draft.topic = "Reviews of the window shell and its cards"
        draft.people = [
            PersonToken(user: try UserId("@alice:example.org"), name: "Alice Chen"), PersonToken(user: try UserId("@bob:example.org"), name: "Bob Ito"),
            PersonToken(unknown: "carol@"),
        ]
        let cases: [(state: String, step: Int, context: NewRoomContext, outcome: RoomCreationOutcome?, words: [String])] = [
            ("new-group-step1", 1, NewRoomContext(), nil, ["New Group or Room", "Step 1 of 3", "Next", "Name"]),
            ("new-group-step2-space", 2, NewRoomContext(space: Self.scope), nil, ["Who can join", "People in Fabric Design", "Step 2 of 3", "Add to Fabric Design"]),
            ("new-group-step3", 3, NewRoomContext(), nil, ["People", "Alice Chen", "Step 3 of 3", "Create"]),
            ("new-group-failed", 3, NewRoomContext(), .failed(.connection(.noAnswer)), ["Try Again", "Step 3 of 3"]),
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
            let lines = try await RenderedWords.lines(in: output.png)
            for word in words {
                #expect(RenderedWords.contains(word, in: lines), "\(word) not read in \(output.png.lastPathComponent): \(lines)")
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
                var words = ["Add People to", "design-review"]
                switch state {
                case "add-people-suggestions":
                    sheet.prefill([], typing: "a", suggestions: suggestions, searching: true)
                    words += ["Alice Chen", "@ava:matrix.org", "Searching example.org"]
                case "add-people-chips":
                    sheet.prefill([PersonToken(user: alice, name: "Alice Chen"), PersonToken(unknown: "bob")])
                    words += ["Alice Chen", "Cancel", "Add"]
                default:
                    sheet.prefill([PersonToken(user: alice, name: "Alice Chen"), PersonToken(user: ava, name: "Ava Stone")])
                    sheet.add()
                    await model.settled()
                    words += ["Invited", "Already a member", "Done"]
                }
                let key = try RenderKey(surface: "s17", state: state, appearance: appearance)
                outputs.append((try WindowRenderer.render(window, RenderRequest(key: key), into: folder), words))
            }
        }

        // Assert
        #expect(outputs.count == 6)
        for (output, words) in outputs {
            let lines = try await RenderedWords.lines(in: output.png)
            for word in words {
                #expect(RenderedWords.contains(word, in: lines), "\(word) not read in \(output.png.lastPathComponent): \(lines)")
            }
        }
    }

    /// Browse Public Rooms as a page in the conversation card of the main window (3.16.1): the listing with every kind
    /// of row, a search with no results, and a guest's page without the search field, light and dark; each render
    /// reads the page's title, chip and band and what its state shows.
    @Test func directoryPageRendersInTheConversationCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let rooms = FormsRenderFixtures.directoryRooms()
        let cases: [(state: String, guest: Bool, search: String, words: [String])] = [
            ("directory-list", false, "", ["Browse Public Rooms", "on example.org", "Climbing Club", "1,204 members", "Ask to Join", "View", "Have an address?"]),
            ("directory-no-results", false, "zzz", ["Browse Public Rooms", "No Results", "Check the spelling or try a new search."]),
            ("directory-guest", true, "", ["Browse Public Rooms", "on example.org", "Guest", "Have an address?"]),
        ]

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            _ = try await DesignCorpus(scene: scene, session: session).seed(parts: ShellRenders.parts)
            let window = try #require(scene.composition.window)
            var outputs: [(RenderOutput, [String])] = []
            for entry in cases {
                let access = AccountCapabilities(access: entry.guest ? .guest : .member, versions: .unknown(.notYetLoaded))
                let model = DirectoryModel(
                    directory: FormsRenderFixtures.Directory(rooms: entry.search.isEmpty ? rooms : []), capabilities: LiveCapabilities(access),
                    time: scene.time.timeSource)
                await scene.operate("scene.browse") {
                    let page = DirectoryPageController(model: model, server: "example.org")
                    page.openPreview = { _ in }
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

        // Assert
        #expect(run.value.count == cases.count * 2)
        for (output, words) in run.value {
            let lines = try await RenderedWords.lines(in: output.png)
            for word in words {
                #expect(RenderedWords.contains(word, in: lines), "\(word) not read in \(output.png.lastPathComponent): \(lines)")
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

    /// A directory listing `rooms` for an empty search and nothing for a search with terms; joins and knocks succeed.
    struct Directory: RoomDirectorySearching {
        /// The rooms listed.
        let rooms: [PublicRoomSummary]

        /// The rooms for an empty search, none otherwise.
        func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer {
            .page(DirectoryPage(rooms: query.text.isEmpty ? rooms : [], nextBatch: query.text.isEmpty ? "next" : nil))
        }

        /// Joined, or knocked for a knock room.
        func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer {
            action == .knock ? .knocked : .joined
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
