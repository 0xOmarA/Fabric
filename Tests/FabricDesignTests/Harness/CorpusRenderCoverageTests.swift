import FabricTestHarness
import Foundation
import Testing

/// The coverage of DESIGN.md 5.2's 24 rows by the harness's self-test renders (W14.17 and W14.17b): a check of the
/// render suites' cases and source files, with no scene, apart from the render suites so it builds no template.
@Suite
struct CorpusRenderCoverageTests {
    /// Every one of DESIGN.md 5.2's 24 rows has a self-test render, and W14.17b owes none (CR-W14-63): the rows
    /// `CorpusRowRenders` and `CorpusStateRenders` render, with the rows the tests of `CorpusSceneRenders` and
    /// `CallCorpusRenders` render, are all 24, the owed list is empty, and each render PLAN row W14.17b names is a test
    /// those suites' source files declare or a case of `CorpusRowRenders` that reads its drawing. The scene suites' tests are read from their source files
    /// and must be exactly `CorpusRenderCoverage.sceneTests`' names, so a render test dropped from its suite, or one added
    /// without its rows, fails here.
    @Test
    func everyCorpusRowIsRenderedHereOrOwedToW1417b() throws {
        // Arrange
        let owed = CorpusRenderCoverage.owedToW1417b
        let declared = try CorpusRenderCoverage.declaredSceneTests()

        // Act
        let sceneRows = CorpusRenderCoverage.sceneTests.filter { declared.contains($0.key) }.flatMap(\.value)
        let rendered = Set(CorpusRowRenders.rows.map(\.row) + CorpusStateRenders.states.map(\.state.row) + sceneRows)

        // Assert
        #expect(declared == Set(CorpusRenderCoverage.sceneTests.keys), "declared \(declared.sorted())")
        #expect(Set(CorpusRow.allCases).subtracting(rendered).sorted() == [])
        #expect(owed.isEmpty, "\(owed)")
        for (render, site) in CorpusRenderCoverage.w1417bRenders {
            switch site {
            case .sceneTest(let name):
                #expect(declared.contains(name), "\(render): no test \(name)")
            case .rowCase(let state):
                #expect(CorpusRowRenders.rows.contains { $0.state == state && $0.own.readsDrawnText }, "\(render): no case \(state) reading its drawing")
            }
        }
    }
}
