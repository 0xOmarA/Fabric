import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricSearch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The window's message search comes through the seam (`docs/research/search-spec-proposal.md#the-search-engine-contract`): the engines the
/// launch put in `AppSystem.search` reach `RuntimeEnvironment.search`, and an opened account's surface asks them for its
/// message search, so the switch read at launch decides which engine the window asks.
@MainActor
@Suite(.scratchDirectory)
struct SurfaceMessageSearchTests {
    /// With the search file chosen and its engine linked, the opened surface's message search is that engine's, built
    /// for the surface's account; with nothing chosen it is today's engine.
    @Test func surfaceAsksTheEnginesTheLaunchChose() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn()
        let maker = RecordingFileEngine()
        var chosen = scene.system
        chosen.search = MessageSearchEngines(choice: .searchFile, searchFile: maker)
        let process = try await AppProcess.open(chosen)
        let row = try #require(await process.listedAccounts().accounts?.first { $0.key == account.key })

        // Act
        let opening = await AccountSurface.open(row, process: process)

        // Assert
        guard case .opened(let surface) = opening else {
            Issue.record("the surface did not open: \(opening)")
            return
        }
        #expect(process.environment.search.choice == .searchFile)
        #expect(await surface.messageSearch.answering == .searchFile)
        #expect(maker.accounts == [account.key])
        #expect(scene.system.search.choice == SearchEngineChoice.shipped)
    }
}

/// A stand-in of the search file's engine that records the accounts it was asked for.
final class RecordingFileEngine: SearchFileEngineMaking {
    /// The accounts, in order.
    private let built = Mutex<[AccountKey]>([])

    /// Nothing built yet.
    init() {}

    /// The accounts, in order.
    var accounts: [AccountKey] { built.withLock { $0 } }

    /// Records the account; its search covers every scope and answers every query superseded.
    func account(_ parts: AccountSearchParts) -> any SearchFileSearch {
        built.withLock { $0.append(parts.account) }
        return SupersedingSearch()
    }
}

/// A search file engine's stand-in: every scope covered, every query superseded.
struct SupersedingSearch: SearchFileSearch, MessageSearchPaging {
    /// Every scope.
    func covers(_ scope: SearchScope, visible: SearchVisibility) async -> Bool { true }

    /// Itself.
    func pager() -> any MessageSearchPaging { self }

    /// Superseded.
    func page(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageOutcome { .superseded }

    /// None.
    func counts(_ request: MessagePageRequest) async throws(SearchFailure) -> MessagePageCounts? { nil }

    /// None.
    func corrections(of typed: UserText, visible: SearchVisibility) async throws(SearchFailure) -> [SearchSuggestedWord] { [] }
}
