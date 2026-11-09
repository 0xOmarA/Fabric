import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The harness's self-test renders (DESIGN.md 4.3, W14.17's row): each corpus row the corpus builds with a room the
/// window can show, seeded alone (with the parts it builds on) in a scene of its own and shown in today's main window,
/// rendered in light and in dark (one case per row, row 4 one per part) into the run folder `scripts/design-renders.sh`
/// names (the scratch folder otherwise), with every audit's findings written beside them (5.4 step 7) for the critic
/// and the cost report. Row 1 renders Design Review beside the list's DM with Alice, whose row draws her photo (today's
/// transcript draws no sender photos), without the two further accounts only W14.3's account tile shows; row 14's room is only in the directory, so its render is the directory form
/// (File › Join Room) searched for it, whose rows are read from the sidecar's text (`RenderedText`); row 24
/// signs in as the guest in its scene; what `RowPart.coverage` owes waits for its owner. Each case clones the template of
/// what it seeds, built before the suite's tests (`.designTemplates`), so a case's time is its clone's and its renders'.
@MainActor
@Suite(.serialized, .scratchDirectory, .designTemplates(CorpusRowRenders.rows.map(\.recipe)))
struct CorpusRowRenders {
    /// The rows with a conversation to show, each with the surface its renders belong to and what only it draws.
    nonisolated static let rows: [CorpusRowRender] = [
        CorpusRowRender(
            .cast, room: .designReview, surface: "s8", state: "row-1-cast", media: [.avatar(.alice)], own: .drawn(CorpusPerson.alice.displayName),
            skipping: [.furtherAccounts]),
        CorpusRowRender(.aliceDirect, room: .aliceDirect, surface: "s8", state: "row-2-alice-direct", media: [.avatar(.alice)]),
        CorpusRowRender(.bobDirect, room: .bobDirect, surface: "s8", state: "row-3-bob-direct"),
        CorpusRowRender(parts: [.designReview(.conversation)], room: .designReview, surface: "s3", state: "row-4-design-review"),
        CorpusRowRender(parts: [.designReview(.relations)], room: .designReview, surface: "s8", state: "row-4-relations", own: .reactionsAndReplies, at: .threadRoot),
        CorpusRowRender(
            parts: [.designReview(.files)], room: .designReview, surface: "s8", state: "row-4-files",
            media: (6..<10).map(CorpusMedia.designReviewPhoto) + [.benImage], own: .fileRows, at: .around(.designReviewAudio)),
        CorpusRowRender(.polls, room: .designReview, surface: "s8", state: "row-5-polls", own: .pollQuestion),
        CorpusRowRender(.glassExperiments, room: .glassExperiments, surface: "s8", state: "row-6-glass-experiments"),
        CorpusRowRender(.community, room: .community, surface: "s8", state: "row-7-community"),
        CorpusRowRender(.spaces, room: .researchRoom(0), surface: "s4", state: "row-8-spaces"),
        CorpusRowRender(.invites, room: .bookClub, surface: "s5", state: "row-9-invites"),
        CorpusRowRender(.tags, room: .favourite(0), surface: "s4", state: "row-10-tags", own: .listSections),
        CorpusRowRender(.accountData, room: .designReview, surface: "s8", state: "row-11-account-data", media: [.sentSticker]),
        CorpusRowRender(.upgrade, room: .oldProject, surface: "s8", state: "row-12-upgrade"),
        CorpusRowRender(.announcements, room: .announcements, surface: "s8", state: "row-13-announcements"),
        CorpusRowRender(.knock, room: .knockClub, surface: "s15", state: "row-14-knock"),
        CorpusRowRender(.undecryptable, room: .designReview, surface: "s8", state: "row-15-undecryptable", own: .undecryptablePlaceholder),
        CorpusRowRender(.priyaDirect, room: .priyaDirect, surface: "s8", state: "row-16-blocked-send", own: .blockedSend),
        CorpusRowRender(.heldRooms, room: .oldOffice, surface: "s15", state: "row-22-held-rooms"),
        CorpusRowRender(.guest, room: .openLounge, surface: "s8", state: "row-24-guest"),
    ]

    /// Every one of DESIGN.md 5.2's 24 rows has a self-test render, and W14.17b owes none (CR-W14-63): the rows this
    /// suite and `CorpusStateRenders` render, with the rows the tests of `CorpusSceneRenders` and `CallCorpusRenders`
    /// render, are all 24, the owed list is empty, and each render PLAN row W14.17b names is a test those suites' source
    /// files declare or a case of this suite drawing its state. The scene suites' tests are read from their source files
    /// and must be exactly `CorpusRenderCoverage.sceneTests`' names, so a render test dropped from its suite, or one added
    /// without its rows, fails here.
    @Test
    func everyCorpusRowIsRenderedHereOrOwedToW1417b() throws {
        // Arrange
        let owed = CorpusRenderCoverage.owedToW1417b
        let declared = try CorpusRenderCoverage.declaredSceneTests()

        // Act
        let sceneRows = CorpusRenderCoverage.sceneTests.filter { declared.contains($0.key) }.flatMap(\.value)
        let rendered = Set(Self.rows.map(\.row) + CorpusStateRenders.states.map(\.state.row) + sceneRows)

        // Assert
        #expect(declared == Set(CorpusRenderCoverage.sceneTests.keys), "declared \(declared.sorted())")
        #expect(Set(CorpusRow.allCases).subtracting(rendered).sorted() == [])
        #expect(owed.isEmpty, "\(owed)")
        for (render, site) in CorpusRenderCoverage.w1417bRenders {
            switch site {
            case .sceneTest(let name):
                #expect(declared.contains(name), "\(render): no test \(name)")
            case .rowCase(let state):
                #expect(Self.rows.contains { $0.state == state && $0.own.readsDrawnText }, "\(render): no case \(state) reading its drawing")
            }
        }
    }

    /// The row's conversation renders in light and in dark as sRGB pictures of real content (many colours, no flat
    /// fill), with the room's own name or its other member's among the text and accessibility labels the window draws.
    /// A row whose room the window opens has timeline rows inside the transcript's frame and, where the room has
    /// messages, that room's own words among them (the list pane and the shell alone pass the other checks, so only
    /// these fail when the room is not shown). Every media read was answered 200, each medium the row's room shows was
    /// read by its own ID, and the row's own content is drawn: what only that row seeds, so a case passes only on its
    /// own row's data. Row 14's directory form is read from its sidecar: the room's name is drawn outside the search field,
    /// and one button titled Ask to Join (Knock Club's topic is "Ask to join" too, so the button is told apart as a
    /// control), each with ink in its frame, so a form drawn empty, stale or offering Join fails. Each render's audits are written to
    /// `findings/<surface>-<state>.json`.
    @Test(arguments: CorpusRowRenders.rows)
    func corpusRowRendersInBothAppearances(_ render: CorpusRowRender) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-rows")

        // Act
        let run = try await render.scene { scene, corpus in
            let manifest = corpus.manifest
            let session = corpus.session
            let room = try #require(manifest.rooms[render.room])
            var outputs: [RenderOutput] = []
            var offer: DirectoryOffer?
            switch render.presentation {
            case .conversation:
                await scene.show(room, at: try render.anchor.timeline(in: manifest), in: session)
            case .listRow:
                break
            case .directory(let term):
                let directory = try await scene.presentDirectory(searching: term, until: room)
                offer = directory.offer
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: render.surface, state: render.state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), of: directory.window, into: folder))
                }
            }
            if outputs.isEmpty {
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: render.surface, state: render.state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                }
            }
            _ = try DesignAudits.write(outputs, surface: "\(render.surface)-\(render.state)", context: .other, into: folder)
            return CorpusRowRun(
                outputs: outputs, manifest: manifest, mediaReads: scene.mediaReads(), directoryOffer: offer,
                findings: folder.url.appending(path: "findings/\(render.surface)-\(render.state).json"))
        }

        // Assert
        #expect(run.value.outputs.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        #expect(run.value.mediaReads.allSatisfy { $0.answer == .answered(200) }, "\(run.value.mediaReads)")
        #expect(FileManager.default.fileExists(atPath: run.value.findings.path), "\(run.value.findings)")
        if case .directory = render.presentation {
            #expect(run.value.directoryOffer == .askToJoin)
        }
        for output in run.value.outputs {
            let picture = PixelSummary(output.criticPixels)
            #expect(PNGPixels.isSRGB(output.png))
            #expect(picture.distinctColours > 64, "\(output.sidecar.render): \(picture)")
            switch render.presentation {
            case .directory:
                /* A form on its plain background: its listing and its offer are read from the sidecar's text; the search
                   field holds the term the form was searched for, so the name is looked for outside it. */
                #expect(picture.shareOfMostCommonColour < 0.99, "\(output.sidecar.render): \(picture)")
                let name = CorpusRoomText.name(of: render.room)
                let listed = RenderedText.frames(of: name, in: output.sidecar).filter { !Self.isSearchField($0, in: output.sidecar) }
                #expect(!listed.isEmpty, "\(output.sidecar.render): \(name) not drawn in \(RenderedText.texts(in: output.sidecar))")
                let buttons = RenderedText.buttons(titled: RoomCopy.askToJoinButton, in: output.sidecar)
                #expect(buttons.count == 1, "\(output.sidecar.render): no Ask to Join button in \(RenderedText.texts(in: output.sidecar))")
                for frame in listed + buttons {
                    #expect(InkMeasure.colours(in: frame, of: output.criticPixels) > 2, "\(output.sidecar.render): the text at \(frame) is blank")
                }
            case .listRow:
                #expect(picture.shareOfMostCommonColour < 0.95, "\(output.sidecar.render): \(picture)")
                let name = CorpusRoomText.name(of: render.room)
                #expect(RenderedTranscript.drawn(in: output.sidecar).contains { $0.contains(name) }, "\(output.sidecar.render)")
            case .conversation:
                #expect(picture.shareOfMostCommonColour < 0.95, "\(output.sidecar.render): \(picture)")
                let problems = ConversationChecks.problems(
                    of: output.sidecar, showing: render.room, media: render.media, manifest: run.value.manifest, reads: run.value.mediaReads)
                #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
            }
            let own = render.own.problems(in: output)
            #expect(own.isEmpty, "\(output.sidecar.render): \(own)")
        }
    }
}

extension CorpusRowRenders {
    /// Whether `frame` is the frame of an editable text field's text in `sidecar`: the directory's search field.
    static func isSearchField(_ frame: DesignRect, in sidecar: RenderSidecar) -> Bool {
        sidecar.views.contains { view in
            view.control != .notAControl && view.className.contains("Field") && view.textRuns.contains { $0.frame == frame }
        }
    }
}

/// One corpus row's self-test render.
struct CorpusRowRender: Sendable, CustomTestStringConvertible {
    /// The row.
    let row: CorpusRow
    /// The parts its scene seeds.
    let parts: [CorpusPart]
    /// The room the window shows.
    let room: CorpusRoom
    /// The surface the render belongs to.
    let surface: String
    /// The render's state name.
    let state: String
    /// The media of the shown room the window must read, each by its own ID.
    let media: [CorpusMedia]
    /// What only this row draws.
    let own: RowContent
    /// Where the transcript opens.
    let anchor: CorpusAnchor
    /// The parts of its rows the render draws nothing of, left out of its scene (row 1's further accounts, which only
    /// W14.3's account tile shows).
    let skipping: Set<RowPart>

    /// The render of the whole `row`, less `skipping`.
    init(
        _ row: CorpusRow, room: CorpusRoom, surface: String, state: String, media: [CorpusMedia] = [], own: RowContent = .roomWords,
        at anchor: CorpusAnchor = .liveEnd, skipping: Set<RowPart> = []
    ) {
        self.init(parts: [.row(row)], room: room, surface: surface, state: state, media: media, own: own, at: anchor, skipping: skipping)
    }

    /// The render of `parts`, less `skipping`; its row is the first part's.
    init(
        parts: [CorpusPart], room: CorpusRoom, surface: String, state: String, media: [CorpusMedia] = [], own: RowContent = .roomWords,
        at anchor: CorpusAnchor = .liveEnd, skipping: Set<RowPart> = []
    ) {
        self.skipping = skipping
        switch parts.first {
        case .row(let row): self.row = row
        case .designReview, .none: row = .designReview
        }
        self.parts = parts
        self.room = room
        self.surface = surface
        self.state = state
        self.media = media
        self.own = own
        self.anchor = anchor
    }


    /// The template the row's scene clones: row 24's guest, or the row's parts less `skipping`.
    var recipe: DesignTemplateRecipe {
        row == .guest ? .guest : .seeded(CorpusRecipe(parts: parts, skipping: skipping))
    }

    /// A scene cloned from the row's template (`recipe`), with `body` run on it and the clone's corpus.
    @MainActor
    func scene<Value>(_ body: (DesignScene, DesignCorpus) async throws -> Value) async throws -> DesignRun<Value> {
        try await DesignScene.run(cloning: recipe, body)
    }

    /// How the window shows the row's room: an invitation as its row in the list, since opening it shows the
    /// invitation's preview, which is not a conversation (row 9); a room only the directory lists in the directory form
    /// searched for its name (row 14); any other as the open conversation.
    var presentation: CorpusRowPresentation {
        switch room {
        case .bookClub: .listRow
        case .knockClub: .directory("Knock")
        default: .conversation
        }
    }

    /// The render, for the test report.
    var testDescription: String { state }
}

/// What only one row's render draws, beyond the room's own words that `ConversationChecks` reads.
enum RowContent: Sendable {
    /// Nothing beyond the room's words, its name and its media.
    case roomWords
    /// `text` among the texts and labels the window draws (row 1: a cast member whose name only the row's DM draws).
    case drawn(String)
    /// One of row 5's poll questions among the transcript's texts or labels.
    case pollQuestion
    /// The placeholder the production timeline picks for row 15's message, whose session no one shared.
    case undecryptablePlaceholder
    /// Row 16's send the trust policy blocked after Priya reset her identity: Noor's words with the failure line under
    /// them ("Not sent · …"), both drawn: each among the text the render draws (the views' text runs and other drawn
    /// text, never an accessibility label, `RenderedText`) with ink in its frame.
    case blockedSend
    /// Row 4's reactions on Ben's toolbar message (twelve, of five kinds) and its thread's four replies, in the rows'
    /// labels.
    case reactionsAndReplies
    /// Row 4's file rows, Chloé's PDF under its name and Bob's audio note, in the rows' labels: files load on the
    /// user's action (ES 1.8.5), so their rows, not reads, show them.
    case fileRows
    /// Row 10's list pane: the six favourites first, in `m.favourite` order, the group conversation under its members'
    /// names among them; the user tag's two rooms and Fabric Community after them; Low Priority the last section,
    /// collapsed by default, Release Planning in it, last once it is expanded.
    case listSections

    /// The questions of row 5's polls.
    static let pollQuestions = ["Which toolbar layout do we ship?", "Lunch after the review?", "Ship the sidebar this week?"]

    /// Ben's toolbar message's reactions, by key: Ava's, Maya's, Priya's, Alice's and Noor's thumbs, three hearts, two
    /// party poppers, eyes and a laugh.
    static let toolbarReactions = [
        ReactionCount(key: "👍", count: 5), ReactionCount(key: "❤️", count: 3), ReactionCount(key: "🎉", count: 2), ReactionCount(key: "👀", count: 1),
        ReactionCount(key: "😂", count: 1),
    ]

    /// Whether the check reads the render's drawn text with ink in its frame, never a label: row 16's blocked send.
    var readsDrawnText: Bool {
        if case .blockedSend = self { true } else { false }
    }

    /// What is missing from `output`: empty when the row's own content is drawn.
    @MainActor
    func problems(in output: RenderOutput) -> [String] {
        let sidecar = output.sidecar
        let transcript = RenderedTranscript.texts(in: sidecar) + RenderedTranscript.labels(in: sidecar)
        switch self {
        case .roomWords:
            return []
        case .drawn(let text):
            return RenderedTranscript.drawn(in: sidecar).contains { $0.contains(text) } ? [] : ["\(text) not drawn"]
        case .pollQuestion:
            return transcript.contains { text in Self.pollQuestions.contains { text.contains($0) } } ? [] : ["no poll question in \(transcript)"]
        case .undecryptablePlaceholder:
            let placeholder = L10n.timelineUndecryptable()
            return transcript.contains { $0.contains(placeholder) } ? [] : ["\(placeholder) not in \(transcript)"]
        case .blockedSend:
            return CorpusSceneRenders.drawn([DesignCorpus.blockedText, L10n.timelineNotSent()], in: output)
        case .reactionsAndReplies:
            let labels = RenderedTranscript.labels(in: sidecar)
            let reactions = Self.toolbarReactions.map { L10n.a11yReaction(key: $0.key, count: $0.count) }
            let replies = L10n.a11yThreadReplies(count: 4)
            var problems: [String] = []
            if !labels.contains(where: { label in reactions.allSatisfy(label.contains) }) {
                problems.append("no row carries \(reactions) in \(labels)")
            }
            if !labels.contains(where: { $0.contains(replies) }) {
                problems.append("no row carries \(replies)")
            }
            return problems
        case .listSections:
            let rows = RenderedTranscript.listRowsInOrder(in: sidecar)
            let headers = RenderedTranscript.listHeadersInOrder(in: sidecar)
            let favourites = DesignCorpus.favouriteNames.map { $0 ?? DesignCorpus.groupName }
            let others = DesignCorpus.projectNames + ["Fabric Community"]
            var problems: [String] = []
            let positions = (favourites + others).map { name in rows.firstIndex { $0.contains(name) } }
            if positions.contains(nil) {
                problems.append("a row is missing from \(rows)")
            }
            let found = positions.compactMap(\.self)
            if Array(found.prefix(favourites.count)) != Array(0..<favourites.count) {
                problems.append("the favourites are not first in m.favourite order: \(rows)")
            }
            /* Low Priority is the list's last section and starts collapsed (DESIGN.md 3.4.3), so Release Planning, read,
               is listed only once it is expanded, and then last. */
            if headers.last?.contains(L10n.listSectionLowPriority()) != true {
                problems.append("Low Priority is not the last section: \(headers)")
            }
            if rows.contains(where: { $0.contains("Release Planning") }), rows.last?.contains("Release Planning") != true {
                problems.append("Release Planning is not last, in Low Priority: \(rows)")
            }
            return problems
        case .fileRows:
            let labels = RenderedTranscript.labels(in: sidecar)
            return [L10n.previewFile(fileName: "header-spec.pdf"), L10n.previewAudio()].filter { row in !labels.contains { $0.contains(row) } }.map {
                "no row carries \($0) in \(labels)"
            }
        }
    }
}

/// How a row render shows its room.
enum CorpusRowPresentation: Sendable {
    /// The room opened as the conversation.
    case conversation
    /// The room's row in the list, nothing opened.
    case listRow
    /// The directory form searched for this term.
    case directory(String)
}

/// What a row render's scene produced: the renders, the manifest, each media read the worlds received, and what the
/// directory form offered.
struct CorpusRowRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// What the corpus seeded.
    let manifest: CorpusManifest
    /// The media reads.
    let mediaReads: [MediaRead]
    /// What the directory form offered for the row's room, for a directory render.
    let directoryOffer: DirectoryOffer?
    /// The findings file the renders' audits were written to.
    let findings: URL
}

/// One reaction key of a message and how many people reacted with it.
struct ReactionCount: Sendable {
    /// The key.
    let key: String
    /// How many reacted with it.
    let count: Int
}
