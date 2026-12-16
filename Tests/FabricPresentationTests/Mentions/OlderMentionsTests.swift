import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import Testing

/// Activity may receive pages of highlights this Mac already holds.
struct OlderMentionsTests {
    /// An ask stops on the first addition and carries its commit, even when the server has more.
    @Test func theEndAsksTheServerPageByPageUntilAMentionIsAdded() async throws {
        // Arrange
        let version = StoreVersion(generation: try OwnershipGeneration(1), commitSeq: try CommitSeq(12))
        let server = ScriptedOlderMentions([
            .stored(OlderMentionsPage(reported: 20, added: 0, next: .more("t2"))),
            .stored(OlderMentionsPage(reported: 20, added: 4, next: .more("t3"), version: version)),
        ])

        // Act
        let first = await server.fetchOlder(from: nil)

        // Assert
        #expect(first.older == .more("t3"))
        #expect(first.shownAt == version)
        #expect(await server.requests == [nil, "t2"])
    }

    /// The ten-page cap is per press. Failure after another duplicate page resumes at its next token.
    @Test func aFailedRequestResumesFromWhereItStopped() async {
        // Arrange
        let pages = (1...11).map { OlderMentionsResult.stored(OlderMentionsPage(reported: 20, added: 0, next: .more("t\($0)"))) }
        let server = ScriptedOlderMentions(pages + [.notOwned, .stored(OlderMentionsPage(reported: 0, added: 0, next: .end))])

        // Act
        let first = await server.fetchOlder(from: nil)
        let failed = await server.fetchOlder(from: "t10")
        let last = await server.fetchOlder(from: "t11")

        // Assert
        #expect(first.older == .more("t10"))
        #expect(first.shownAt == nil)
        #expect(failed.older == .failed(resumeFrom: "t11"))
        #expect(failed.older.mayHaveMore)
        #expect(last.older == .none)
        #expect(!last.older.mayHaveMore)
        #expect(await server.requests == [nil] + (1...11).map { "t\($0)" } + ["t11"])
    }

    /// Unsupported history is final and distinct from a transient failure.
    @Test func aServerWithoutTheListIsAskedOnce() async {
        // Arrange
        let server = ScriptedOlderMentions([.failed(.unsupported)])

        // Act
        let result = await server.fetchOlder(from: nil)

        // Assert
        #expect(result.older == .unsupported)
        #expect(!result.older.mayHaveMore)
        #expect(await server.requests == [nil])
    }
}

private actor ScriptedOlderMentions: OlderMentionsRequesting {
    private let results: [OlderMentionsResult]
    private(set) var requests: [String?] = []

    init(_ results: [OlderMentionsResult]) { self.results = results }

    func olderMentions(from token: String?) -> OlderMentionsResult {
        let index = requests.count
        requests.append(token)
        return index < results.count ? results[index] : .notOwned
    }
}
