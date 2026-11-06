import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Testing

/// The catalog summary in `agent.sqlite` (agent access 4.3, 4.2, 4.5; CR-W12-109): published in one transaction at
/// each agent start and read by the app; no summary reads as `notPublished`, and the generated sentence names exactly
/// the classes the catalog offers in the chosen scope.
@Suite(.scratchDirectory)
struct CatalogSummaryRecordTests {
    /// A summary of `tools` by the build `build`.
    private static func summary(_ tools: [CatalogSummaryTool], build: UInt8 = 1, digest: UInt8 = 1) -> CatalogSummary {
        CatalogSummary(digest: CatalogDigest(bytes: Array(repeating: digest, count: 32))!, build: BuildStamp(bytes: [build]), tools: tools)
    }

    /// Today's tools: reading, conversing with files, joining, renaming.
    private static let today = [
        CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read, .converse], files: .noFiles, kind: .query),
        CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .takesFiles, kind: .command),
        CatalogSummaryTool(name: "join_conversation", title: "Join Conversation", classes: [.membership], files: .noFiles, kind: .command),
        CatalogSummaryTool(name: "set_display_name", title: "Set Display Name", classes: [.profile], files: .noFiles, kind: .command),
        CatalogSummaryTool(name: "rename_conversation", title: "Rename Conversation", classes: [.roomSettings], files: .noFiles, kind: .command),
    ]

    /// A store with no summary answers `notPublished`.
    @Test func storeBeforeTheFirstStartHasNoSummary() async throws {
        // Arrange
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "unpublished")), profile: .host)

        // Act
        let read = try await store.catalogSummary()

        // Assert
        #expect(read == .notPublished)
    }

    /// A published summary reads back in listing order, and the next start's replaces it whole.
    @Test func publishedSummaryReadsBackAndTheNextReplacesIt() async throws {
        // Arrange
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "published")), profile: .host)
        let first = Self.summary(Self.today)
        let second = Self.summary(Array(Self.today.prefix(2)), build: 2, digest: 2)

        // Act
        try await store.publishCatalogSummary(first)
        let readFirst = try await store.catalogSummary()
        try await store.publishCatalogSummary(second)
        let readSecond = try await store.catalogSummary()

        // Assert
        #expect(readFirst == .published(first))
        #expect(readSecond == .published(second))
    }

    /// Read Only reads one sentence; Read and Send adds one clause per offered class in the sheet's order, as 4.5
    /// words them for today's catalog.
    @Test func sentenceOfTodaysCatalogMatchesTheSheet() {
        // Arrange
        let summary = Self.summary(Self.today)

        // Act
        let readOnly = summary.sentence(for: .read)
        let readAndSend = summary.sentence(for: .readAndSend)

        // Assert
        #expect(readOnly == "Can read your conversations and messages and wait for new ones.")
        #expect(
            readAndSend
                == "Can read your conversations and messages and wait for new ones. Can also send messages and files and start conversations, "
                + "join and leave conversations and answer invitations, change your name and picture, and rename conversations and change their "
                + "topic and picture.")
        #expect(summary.takesFiles(at: .readAndSend) == .takesFiles)
        #expect(summary.takesFiles(at: .read) == .noFiles)
    }

    /// A class with one tool reads as one clause, two as "a and b", and a catalog offering nothing at a scope has no
    /// sentence.
    @Test func clausesJoinAsAnEnglishList() {
        // Arrange
        let one = Self.summary([Self.today[1]])
        let two = Self.summary([Self.today[1], Self.today[2]])
        let none = Self.summary([])

        // Act
        let sentences = [one, two].map { $0.sentence(for: .readAndSend) }

        // Assert
        #expect(sentences[0] == "Can send messages and files and start conversations.")
        #expect(sentences[1] == "Can send messages and files and start conversations and join and leave conversations and answer invitations.")
        #expect(none.sentence(for: .readAndSend) == nil)
    }
}
