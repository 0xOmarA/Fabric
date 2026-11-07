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

/// The self-test renders of the corpus's render-time states (DESIGN.md 4.3, W14.17's row; 5.2 rows 17 to 19, 21 and
/// 23): each state entered in a scene of its own over the parts it needs, rendered in light and in dark while it holds,
/// with every audit's findings written beside the renders, then left again. Each case asserts what only its state
/// draws.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CorpusStateRenders {
    /// The states the window draws, each with the parts its scene seeds and the surface its renders belong to.
    nonisolated static let states: [CorpusStateRender] = [
        CorpusStateRender(state: .heldSend, parts: [.row(.delays)], surface: "s8", name: "row-17-pending-send"),
        CorpusStateRender(state: .aclJoin, parts: [], surface: "s15", name: "row-18-join-refused"),
        CorpusStateRender(state: .remoteDirectory, parts: [], surface: "s15", name: "row-18-directory-failed"),
        CorpusStateRender(state: .serverNotice, parts: [.row(.health)], surface: "s3", name: "row-19-server-notice"),
        CorpusStateRender(state: .storageFull, parts: [.row(.health)], surface: "s3", name: "row-19-storage-full"),
        CorpusStateRender(state: .softLogout, parts: [.row(.health)], surface: "s3", name: "row-19-soft-logout"),
    ]

    /// The state's window renders in light and in dark as an sRGB picture of real drawing, and shows the state's own
    /// words in Fabric's own copy (`CorpusStateEntry.words`: what the window says only in that state) at each render:
    /// among its text runs, or, for a SwiftUI form, which leaves none, in the model the form draws.
    @Test(arguments: CorpusStateRenders.states)
    func corpusStateRendersInBothAppearances(_ render: CorpusStateRender) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-states")

        // Act
        let run = try await DesignScene.run(storage: .needed(by: render.parts + [.row(render.state.row)])) { scene in
            let session = try await scene.signIn()
            let corpus = DesignCorpus(scene: scene, session: session)
            _ = try await corpus.seed(parts: render.parts, entering: false)
            let entry = try await corpus.enter(render.state)
            var renders: [StateRender] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: render.surface, state: render.name, appearance: appearance)
                let output = try await scene.render(RenderRequest(key: key), of: entry.window, into: folder)
                renders.append(StateRender(output: output, words: RenderedTranscript.drawn(in: output.sidecar) + entry.shown()))
            }
            _ = try DesignAudits.write(renders.map(\.output), surface: "\(render.surface)-\(render.name)", context: .other, into: folder)
            try await entry.withdraw()
            return StateRun(renders: renders, expected: entry.words)
        }

        // Assert
        #expect(run.value.renders.map(\.output.sidecar.render.appearance) == RenderSet.a.appearances)
        #expect(!run.value.expected.isEmpty)
        for render in run.value.renders {
            let picture = PixelSummary(render.output.criticPixels)
            #expect(PNGPixels.isSRGB(render.output.png))
            #expect(picture.distinctColours > 16, "\(render.output.sidecar.render): \(picture)")
            let missing = run.value.expected.filter { word in !render.words.contains { $0.contains(word) } }
            #expect(missing.isEmpty, "\(render.output.sidecar.render): \(missing) not in \(render.words)")
        }
    }
}

/// One render-time state's self-test render.
struct CorpusStateRender: Sendable, CustomTestStringConvertible {
    /// The state.
    let state: CorpusState
    /// The parts its scene seeds before entering it.
    let parts: [CorpusPart]
    /// The surface its renders belong to.
    let surface: String
    /// The render's state name.
    let name: String

    /// The render, for the test report.
    var testDescription: String { name }
}

/// One render of a state: the output and the words the window showed at the render.
struct StateRender {
    /// The render.
    let output: RenderOutput
    /// The texts and accessibility words of the window at the render.
    let words: [String]
}

/// A state's renders and the words the state must show.
struct StateRun {
    /// The renders.
    let renders: [StateRender]
    /// The state's own words.
    let expected: [String]
}
