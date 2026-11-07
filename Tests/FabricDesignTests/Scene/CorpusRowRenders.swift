import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The harness's self-test renders (DESIGN.md 4.3, W14.17's row): each corpus row the corpus builds with a room the
/// window can show, seeded alone (with the rows it builds on) in a scene of its own and shown in today's main window,
/// rendered in light and in dark (one case per row) into the run folder `scripts/design-renders.sh` names (the scratch
/// folder otherwise), for the critic and the cost report. Row 1 renders Design Review, whose members carry the cast's
/// names, beside the list's DM with Alice, whose row draws her photo (today's transcript draws no sender photos); row 14's room is only in the directory, so its render is the directory form (File › Join Room)
/// searched for it; row 24 signs in as the guest in its scene; the rows `DesignCorpus.owedRows` names wait for what it
/// says.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CorpusRowRenders {
    /// The rows with a conversation to show, each with the surface its renders belong to.
    nonisolated static let rows: [CorpusRowRender] = [
        CorpusRowRender(row: .cast, room: .designReview, surface: "s8", state: "row-1-cast"),
        CorpusRowRender(row: .aliceDirect, room: .aliceDirect, surface: "s8", state: "row-2-alice-direct"),
        CorpusRowRender(row: .bobDirect, room: .bobDirect, surface: "s8", state: "row-3-bob-direct"),
        CorpusRowRender(row: .designReview, room: .designReview, surface: "s3", state: "row-4-design-review"),
        CorpusRowRender(row: .polls, room: .designReview, surface: "s8", state: "row-5-polls"),
        CorpusRowRender(row: .glassExperiments, room: .glassExperiments, surface: "s8", state: "row-6-glass-experiments"),
        CorpusRowRender(row: .community, room: .community, surface: "s8", state: "row-7-community"),
        CorpusRowRender(row: .spaces, room: .researchRoom(0), surface: "s4", state: "row-8-spaces"),
        CorpusRowRender(row: .invites, room: .bookClub, surface: "s5", state: "row-9-invites"),
        CorpusRowRender(row: .accountData, room: .designReview, surface: "s8", state: "row-11-account-data"),
        CorpusRowRender(row: .upgrade, room: .oldProject, surface: "s8", state: "row-12-upgrade"),
        CorpusRowRender(row: .announcements, room: .announcements, surface: "s8", state: "row-13-announcements"),
        CorpusRowRender(row: .knock, room: .knockClub, surface: "s15", state: "row-14-knock"),
        CorpusRowRender(row: .undecryptable, room: .designReview, surface: "s8", state: "row-15-undecryptable"),
        CorpusRowRender(row: .heldRooms, room: .oldOffice, surface: "s15", state: "row-22-held-rooms"),
        CorpusRowRender(row: .guest, room: .openLounge, surface: "s8", state: "row-24-guest"),
    ]

    /// The row's conversation renders in light and in dark as sRGB pictures of real content (many colours, no flat
    /// fill), with the room's own name or its other member's among the text and accessibility labels the window draws.
    /// A row whose room the window opens has timeline rows inside the transcript's frame and, where the room has
    /// messages, that room's own words among them (the list pane and the shell alone pass the other checks, so only
    /// these fail when the room is not shown). Every photo, file, sticker and preview image the window read from the
    /// worlds was answered, and a row whose shown room holds media read some (row 1's photos, row 2's photo, row 4's
    /// photos and files, row 11's sticker), so a render can never pass with its media missing.
    @Test(arguments: CorpusRowRenders.rows)
    func corpusRowRendersInBothAppearances(_ render: CorpusRowRender) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-rows")

        // Act
        let run = try await DesignScene.run { scene in
            let manifest: CorpusManifest
            let session: AccountSession
            if render.row == .guest {
                session = try await scene.signInAsGuest(named: DesignCorpus.guestName)
                manifest = try await DesignCorpus(scene: scene, session: session).seedGuest()
            } else {
                session = try await scene.signIn()
                manifest = try await DesignCorpus(scene: scene, session: session).seed([render.row])
            }
            let room = try #require(manifest.rooms[render.room])
            var outputs: [RenderOutput] = []
            switch render.presentation {
            case .conversation:
                session.show(room, anchor: .liveEnd, thread: .main)
            case .listRow:
                break
            case .directory(let term):
                let directory = try await scene.presentDirectory(searching: term, until: room)
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: render.surface, state: render.state, appearance: appearance)
                    outputs.append(try await scene.render(RenderRequest(key: key), of: directory.window, into: folder))
                }
                return CorpusRowRun(outputs: outputs, mediaReads: scene.mediaReads(), directoryOffer: directory.offer)
            }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: render.surface, state: render.state, appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return CorpusRowRun(outputs: outputs, mediaReads: scene.mediaReads(), directoryOffer: nil)
        }

        // Assert
        #expect(run.value.outputs.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
        #expect(run.value.mediaReads.allSatisfy { $0 == 200 }, "\(run.value.mediaReads)")
        #expect(!render.drawsMedia || !run.value.mediaReads.isEmpty, "\(render.row) read no media")
        if case .directory = render.presentation {
            #expect(run.value.directoryOffer == .askToJoin)
        }
        for output in run.value.outputs {
            let picture = PixelSummary(output.criticPixels)
            #expect(PNGPixels.isSRGB(output.png))
            #expect(picture.distinctColours > 64, "\(output.sidecar.render): \(picture)")
            if case .directory = render.presentation {
                /* A form on its plain background: the directory's SwiftUI rows leave no text runs in the sidecar, so the
                   form's listing is checked through its model above, and the picture only has to hold drawing. */
                #expect(picture.shareOfMostCommonColour < 0.99, "\(output.sidecar.render): \(picture)")
                continue
            }
            #expect(picture.shareOfMostCommonColour < 0.95, "\(output.sidecar.render): \(picture)")
            let drawn = output.sidecar.views.flatMap { view in view.textRuns.map(\.text) + [view.accessibility?.label].compactMap(\.self) }
            #expect(drawn.contains { $0.contains(render.expectedName) }, "\(output.sidecar.render): \(drawn)")
            if case .conversation = render.presentation {
                let transcript = RenderedTranscript.texts(in: output.sidecar)
                #expect(RenderedTranscript.rows(in: output.sidecar) > 0, "\(output.sidecar.render)")
                if !render.roomWords.isEmpty {
                    #expect(transcript.contains { text in render.roomWords.contains { text.contains($0) } }, "\(output.sidecar.render): \(transcript)")
                }
            }
        }
    }
}

/// One corpus row's self-test render.
struct CorpusRowRender: Sendable, CustomTestStringConvertible {
    /// The row.
    let row: CorpusRow
    /// The room the window shows.
    let room: CorpusRoom
    /// The surface the render belongs to.
    let surface: String
    /// The render's state name.
    let state: String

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

    /// Whether the shown room holds media the window must read to draw it.
    var drawsMedia: Bool {
        [CorpusRow.cast, .aliceDirect, .designReview, .accountData].contains(row)
    }

    /// The name the window must draw for the room: its own name, or the other member's for a DM.
    var expectedName: String {
        switch room {
        case .aliceDirect: CorpusPerson.alice.displayName
        case .bobDirect: CorpusPerson.bob.displayName
        case .designReview: "Design Review"
        case .glassExperiments: "Glass Experiments"
        case .community: "Fabric Community"
        case .researchRoom: "Interviews"
        case .bookClub: "Book Club"
        case .oldProject: "Old Project"
        case .announcements: "Announcements"
        case .oldOffice: "Old Office"
        case .knockClub: "Knock Club"
        case .openLounge: "Open Lounge"
        default: "\(room)"
        }
    }

    /// Words only the shown room's transcript draws, its own messages, so a render that shows another room or none
    /// fails; none for a room whose timeline holds no message (row 8's Interviews, row 22's Old Office, whose rows are
    /// membership lines the sidecar records no text run for).
    var roomWords: [String] {
        switch room {
        case .aliceDirect: CorpusText.aliceConversation.map(\.text)
        case .bobDirect: ["Did you see the new filter menu?", "It is in this morning's build.", "Sounds good, talk soon"]
        case .designReview: CorpusText.designReview.map(\.text)
        case .glassExperiments: CorpusText.glassExperiments.map(\.text)
        case .community: ["Fabric 1.4 is out.", "Nightly build 2026-10-27 is ready.", "Release notes are on the wiki.", "Hi all, first time here"]
        case .researchRoom, .oldOffice: []
        case .oldProject: ["Moving to the new room."]
        case .announcements: ["The office is closed on Friday."]
        case .openLounge: ["Welcome! Guests can read and chat here."]
        default: [expectedName]
        }
    }

    /// The row, for the test report.
    var testDescription: String { row.description }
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

/// What a row render's scene produced: the renders, and the status of each media read the worlds answered.
struct CorpusRowRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The status of each media read.
    let mediaReads: [Int]
    /// What the directory form offered for the row's room, for a directory render.
    let directoryOffer: DirectoryOffer?
}

/// The text a render's transcript draws: every text run whose frame lies inside the timeline table's frame.
enum RenderedTranscript {
    /// The transcript's text runs in `sidecar`; none when the render has no timeline table.
    static func texts(in sidecar: RenderSidecar) -> [String] {
        guard let table = sidecar.views.first(where: { $0.className == "FabricUI.TimelineTableView" }) else {
            return []
        }
        return sidecar.views.flatMap { view in view.textRuns.filter { table.frame.contains($0.frame) }.map(\.text) }
    }

    /// The timeline's rows in `sidecar`: table rows inside the timeline table's frame.
    static func rows(in sidecar: RenderSidecar) -> Int {
        guard let table = sidecar.views.first(where: { $0.className == "FabricUI.TimelineTableView" }) else {
            return 0
        }
        return sidecar.views.filter { $0.region == .tableRow && $0.visibility == .shown && table.frame.contains($0.frame) }.count
    }
}
