import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The self-test renders of the corpus's render-time states (DESIGN.md 4.3, W14.17's row; 5.2 rows 17 to 19): each
/// state entered in a scene of its own over the parts it needs, rendered in light and in dark while it holds, with every
/// audit's findings written beside the renders, then left again. Each case asserts what only its state draws, read from
/// the render: its words among the text runs, a banner's drawing against a render of the same window taken just before
/// the state, or a form's notice drawn as text in the sidecar (a text run or other drawn text) with ink in its frame
/// (`RenderedText`), which the render just before the state does not draw; row 17's transport failure also draws its
/// fact as the one footer line "Can't reach example.org · Fabric will keep trying" with the outline triangle, never the
/// no-path offline line, no status line of the pane's own, and the card's empty state (`SidebarLook.unreachableProblems`). Each case clones the template of the parts it seeds, built before the suite's tests
/// (`.designTemplates`).
@MainActor
@Suite(.serialized, .scratchDirectory, .designTemplates(SuiteTemplates.corpusStates))
struct CorpusStateRenders {
    /// The states the window draws, each with the parts its scene seeds and the surface its renders belong to.
    nonisolated static let states: [CorpusStateRender] = [
        CorpusStateRender(state: .heldSend, parts: [.row(.delays)], skipping: [], surface: "s8", name: "row-17-pending-send"),
        CorpusStateRender(state: .pacedUpload, parts: [.row(.delays)], skipping: [], surface: "s8", name: "row-17-upload-held"),
        CorpusStateRender(state: .transportFailure, parts: [.row(.delays)], skipping: [], surface: "s4", name: "row-17-offline"),
        CorpusStateRender(state: .aclJoin, parts: [], skipping: [], surface: "s15", name: "row-18-join-refused"),
        CorpusStateRender(state: .remoteDirectory, parts: [], skipping: [], surface: "s15", name: "row-18-directory-failed"),
        CorpusStateRender(state: .serverNotice, parts: [.row(.health)], skipping: [.catchUp], surface: "s3", name: "row-19-server-notice"),
        CorpusStateRender(state: .storageFull, parts: [.row(.health)], skipping: [.catchUp], surface: "s3", name: "row-19-storage-full"),
        CorpusStateRender(state: .softLogout, parts: [.row(.health)], skipping: [.catchUp], surface: "s3", name: "row-19-soft-logout"),
    ]

    /// The fewest pixels (at scale 2) a banner changes: a line of text is thousands.
    static let drawnPixels = 400

    /// What `output`, the render of appearance `index`, fails to draw of the state, against the other renders of `run`.
    static func problems(of output: RenderOutput, at index: Int, in run: StateRun) -> [String] {
        let before = run.before.indices.contains(index) ? run.before[index] : nil
        switch run.drawn {
        case .text(let expected):
            let texts = RenderedTranscript.drawn(in: output.sidecar) + (run.rowLines.indices.contains(index) ? run.rowLines[index] : [])
            let missing = expected.filter { word in !texts.contains { $0.contains(word) } }
            return (expected.isEmpty ? ["the state names no words"] : []) + missing.map { "\($0) not drawn in \(texts)" }
        case .banner:
            guard let before else {
                return ["no render before the state"]
            }
            let hosts = output.sidecar.views.filter { $0.className.contains("HealthBannerView") && $0.visibility == .shown && $0.frame.width > 0 && $0.frame.height > 0 }
            guard let host = hosts.first else {
                return ["no banner host shown in \(output.sidecar.views.map(\.className))"]
            }
            let changed = PixelChange.changed(from: before.criticPixels, to: output.criticPixels, in: host.frame)
            return changed >= drawnPixels ? [] : ["the banner's region \(host.frame) changed \(changed) pixels"]
        case .formNotice(let notice):
            guard !notice.isEmpty, let before else {
                return ["no render of the form before its notice \(notice)"]
            }
            var problems: [String] = []
            let drawn = RenderedText.frames(of: notice, in: output.sidecar)
            if drawn.isEmpty {
                problems.append("the notice \(notice) is not drawn in the form \(RenderedText.texts(in: output.sidecar))")
            }
            for frame in drawn where InkMeasure.colours(in: frame, of: output.criticPixels) <= 2 {
                problems.append("the notice \(notice) at \(frame) is blank")
            }
            if !RenderedText.frames(of: notice, in: before.sidecar).isEmpty {
                problems.append("the notice \(notice) is drawn in the form before the state \(RenderedText.texts(in: before.sidecar))")
            }
            return problems
        case .prompt(let expected):
            return ["a prompt is not drawn in a render: \(expected)"]
        }
    }
}

/// One render-time state's self-test render.
struct CorpusStateRender: Sendable, CustomTestStringConvertible {
    /// The state.
    let state: CorpusState
    /// The parts its scene seeds before entering it.
    let parts: [CorpusPart]
    /// The parts of those rows the render reads nothing of, left out so its scene seeds only what it draws: row 19's
    /// banners and notice need neither the catch-up's 3,204 messages nor its gap.
    let skipping: Set<RowPart>
    /// The surface its renders belong to.
    let surface: String
    /// The render's state name.
    let name: String

    /// The template the state's scene clones: its parts seeded without entering any state, on the storage the state
    /// needs.
    var recipe: CorpusRecipe {
        CorpusRecipe(parts: parts, entering: false, skipping: skipping, storage: .needed(by: parts + [.row(state.row)]))
    }

    /// The render, for the test report.
    var testDescription: String { name }
}

/// A state's renders: the window just before a banner or a form's notice, the window in the state, the timeline rows'
/// drawn lines at each render, and how the state is drawn; one of each per appearance.
struct StateRun {
    /// The renders before the state.
    let before: [RenderOutput]
    /// The renders in the state.
    let after: [RenderOutput]
    /// The texts the shown timeline rows drew at each render.
    let rowLines: [[String]]
    /// How the window draws the state.
    let drawn: StateDrawing
}
