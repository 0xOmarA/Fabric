import AppKit
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricUI
import Foundation
import Testing

/// What a render of the main window drew, read from its sidecar: the transcript's text and rows, everything drawn as
/// text or accessibility labels, and the list pane's rows. The render suites read a window through these, so each
/// check of a corpus render says the same thing the same way.
enum RenderedTranscript {
    /// The class of the transcript's table.
    static let tableClass = "FabricUI.TimelineTableView"
    /// The class of a list pane row.
    static let listRowClass = "FabricUI.RoomListRowView"
    /// The element inside a room row or a section header that VoiceOver reads and presses: the row view itself reads
    /// nothing (AppKit serves it as the row's cell, which a press would answer as failed).
    static let pressTargetClass = "FabricUI.RowPressTarget"

    /// What VoiceOver reads for `row`, a room row or a section header of `sidecar`: its press target's label. A row with
    /// no name fails the test that asked (`named`), so an empty reading never passes for a list that reads fine.
    static func spoken(_ row: SidecarView, in sidecar: RenderSidecar, sourceLocation: SourceLocation = #_sourceLocation) -> String {
        let label = sidecar.views.first { $0.parent == row.id && $0.className == pressTargetClass }?.accessibility?.label ?? ""
        return named([label], of: "\(row.className) #\(row.id)", sourceLocation: sourceLocation)[0]
    }

    /// `names`, the names read for the rows `what` describes, each of which must hold words: an empty one records an
    /// issue at `sourceLocation`, the caller's line, since a row VoiceOver reads as nothing is a failure, whatever the
    /// caller then checks (a list that is "not empty" of nameless rows tested nothing).
    static func named(_ names: [String], of what: String, sourceLocation: SourceLocation = #_sourceLocation) -> [String] {
        let nameless = names.indices.filter { names[$0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !nameless.isEmpty {
            Issue.record("\(what): \(nameless.count) of \(names.count) rows read no name (rows \(nameless))", sourceLocation: sourceLocation)
        }
        return names
    }

    /// The shown timeline table of `sidecar`, if the window has one.
    static func table(in sidecar: RenderSidecar) -> SidecarView? {
        sidecar.views.first { $0.className == tableClass && $0.visibility == .shown }
    }

    /// The transcript's text runs in `sidecar`; none when the render has no timeline table.
    static func texts(in sidecar: RenderSidecar) -> [String] {
        guard let table = table(in: sidecar) else {
            return []
        }
        return sidecar.views.flatMap { view in view.textRuns.filter { table.frame.contains($0.frame) }.map(\.text) }
    }

    /// The accessibility labels of the views inside the transcript's frame (each row's label sums up its message, its
    /// reactions and its thread); none when the render has no timeline table.
    static func labels(in sidecar: RenderSidecar) -> [String] {
        guard let table = table(in: sidecar) else {
            return []
        }
        return sidecar.views.filter { table.frame.contains($0.frame) }.compactMap { $0.accessibility?.label }
    }

    /// The timeline's rows in `sidecar`: table rows inside the timeline table's frame.
    static func rows(in sidecar: RenderSidecar) -> Int {
        guard let table = table(in: sidecar) else {
            return 0
        }
        return sidecar.views.filter { $0.region == .tableRow && $0.visibility == .shown && table.frame.contains($0.frame) }.count
    }

    /// Every text run and accessibility label the render drew.
    static func drawn(in sidecar: RenderSidecar) -> [String] {
        sidecar.views.flatMap { view in view.textRuns.map(\.text) + [view.accessibility?.label].compactMap(\.self) }
    }

    /// The short texts the timeline's row views of `window` draw themselves (sender and time headers, an echo's send
    /// state, reactions), which no text field holds, so a sidecar has no runs of them: read from each row as it drew.
    @MainActor
    static func rowLines(in window: NSWindow) -> [String] {
        var lines: [String] = []
        var pending: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = pending.popLast() {
            if let row = view as? TimelineRowView, !row.isHiddenOrHasHiddenAncestor {
                lines += row.drawnLines.map(\.text)
            }
            pending += view.subviews
        }
        return lines
    }

    /// The list pane's shown section headers' labels from the top down ("Low Priority, 1 conversation, collapsed").
    static func listHeadersInOrder(in sidecar: RenderSidecar, sourceLocation: SourceLocation = #_sourceLocation) -> [String] {
        sidecar.views.filter { $0.className == "FabricUI.SidebarSectionHeaderView" && $0.visibility == .shown }.sorted { $0.frame.y < $1.frame.y }
            .map { spoken($0, in: sidecar, sourceLocation: sourceLocation) }
    }

    /// The list pane's shown rows' labels from the top down.
    static func listRowsInOrder(in sidecar: RenderSidecar, sourceLocation: SourceLocation = #_sourceLocation) -> [String] {
        sidecar.views.filter { $0.className == listRowClass && $0.visibility == .shown }.sorted { $0.frame.y < $1.frame.y }
            .map { spoken($0, in: sidecar, sourceLocation: sourceLocation) }
    }

    /// The accessibility labels of the list pane's shown rows, one per conversation the list shows.
    static func listRows(in sidecar: RenderSidecar, sourceLocation: SourceLocation = #_sourceLocation) -> [String] {
        sidecar.views.filter { $0.className == listRowClass && $0.visibility == .shown }.map { spoken($0, in: sidecar, sourceLocation: sourceLocation) }
    }
}

/// The words of the corpus's rooms as the window draws them (DESIGN.md 5.2): each room's name, or the other member's
/// for a DM, and the messages only that room's transcript draws, so a render that shows another room or none fails.
/// The render suites share this one table.
enum CorpusRoomText {
    /// The name the window must draw for `room`: its own name, or the other member's for a DM.
    static func name(of room: CorpusRoom) -> String {
        switch room {
        case .aliceDirect: CorpusPerson.alice.displayName
        case .bobDirect: CorpusPerson.bob.displayName
        case .priyaDirect: CorpusPerson.priya.displayName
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
        case .favourite(let index): DesignCorpus.favouriteNames[index] ?? DesignCorpus.groupName
        case .releasePlanning: "Release Planning"
        case .project(let index): DesignCorpus.projectNames[index]
        default: "\(room)"
        }
    }

    /// The messages only `room`'s transcript draws; none for a room whose timeline holds no message (row 8's
    /// Interviews, row 22's Old Office, whose rows are membership lines).
    static func words(of room: CorpusRoom) -> [String] {
        switch room {
        case .aliceDirect: CorpusText.aliceConversation.map(\.text)
        case .bobDirect: ["Did you see the new filter menu?", "It is in this morning's build.", "Sounds good, talk soon"]
        case .priyaDirect: ["Can you look at the onboarding copy today?", "Yes, after lunch.", DesignCorpus.blockedText]
        case .designReview: CorpusText.designReview.map(\.text)
        case .glassExperiments: CorpusText.glassExperiments.map(\.text)
        case .community: ["Fabric 1.4 is out.", "Nightly build 2026-10-27 is ready.", "Release notes are on the wiki.", "Hi all, first time here"]
        case .researchRoom, .oldOffice, .favourite, .releasePlanning, .project: []
        case .oldProject: ["Moving to the new room."]
        case .announcements: ["The office is closed on Friday."]
        case .openLounge: ["Welcome! Guests can read and chat here."]
        default: [name(of: room)]
        }
    }
}

/// What a conversation render must show of its room, checked the same way by every render suite: rows in the
/// transcript, the room's own words among them, its name drawn, and each medium it holds read by its own ID and
/// answered 200.
enum ConversationChecks {
    /// What is wrong with `sidecar` as a render of `room` whose scene read `reads`, with `media` expected among them:
    /// empty when the render shows the room.
    static func problems(of sidecar: RenderSidecar, showing room: CorpusRoom, media: [CorpusMedia], manifest: CorpusManifest, reads: [MediaRead]) -> [String] {
        var problems: [String] = []
        let transcript = RenderedTranscript.texts(in: sidecar)
        if RenderedTranscript.rows(in: sidecar) == 0 {
            problems.append("no timeline rows")
        }
        let words = CorpusRoomText.words(of: room)
        if !words.isEmpty, !transcript.contains(where: { text in words.contains { text.contains($0) } }) {
            problems.append("none of \(room)'s words in \(transcript)")
        }
        let name = CorpusRoomText.name(of: room)
        if !RenderedTranscript.drawn(in: sidecar).contains(where: { $0.contains(name) }) {
            problems.append("\(name) not drawn")
        }
        let missing = MediaReads.missing(media, in: manifest, reads: reads)
        if !missing.isEmpty {
            problems.append("media not read: \(missing) of \(reads)")
        }
        return problems
    }
}

/// Where a render opens its room's transcript: at the live end, or around the event that carries a medium, so the
/// render draws (and the window reads) what that medium's rows hold.
enum CorpusAnchor: Sendable {
    /// The newest rows.
    case liveEnd
    /// The rows around the event carrying the medium.
    case around(CorpusMedia)
    /// The rows around design-review's thread root, with Ben's reactions above it (row 4).
    case threadRoot

    /// The timeline anchor in `manifest`'s corpus; a medium no event carried fails.
    func timeline(in manifest: CorpusManifest) throws(CorpusFailure) -> TimelineAnchor {
        switch self {
        case .liveEnd:
            return .liveEnd
        case .around(let media):
            guard let event = manifest.mediaEvents[media] else {
                throw .missingRoom("the event carrying \(media)")
            }
            return .around(event)
        case .threadRoot:
            for expectation in manifest.expectations[.designReview] ?? [] {
                if case .thread(let root, _) = expectation {
                    return .around(root)
                }
            }
            throw .missingRoom("design-review's thread root")
        }
    }
}
