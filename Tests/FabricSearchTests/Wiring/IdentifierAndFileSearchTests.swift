import FabricCore
import FabricJSON
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearchEngine
@testable import FabricSearchWiring

/// Query rules over the real writer and the reader of the same sealed file.
@Suite(.scratchDirectory)
struct IdentifierAndFileSearchTests {
    /// A typed identifier matches complete spellings, including the same words with spaces under M9.
    /// Leading and trailing extensions do not consume page slots or count as matches.
    @Test func identifiersRequireBothBoundariesAcrossPages() async throws {
        // Arrange
        let newer = TestEvent.text("leading-extension", "use old_retry_backoff_ms", at: 105)
        let suffix = TestEvent.text("trailing-extension", "use retry_backoff_ms.bak", at: 104)
        let complete = TestEvent.text("complete-identifier", "set retry_backoff_ms", at: 103)
        let spaces = TestEvent.text("complete-words", "set retry backoff ms", at: 102)
        let older = TestEvent.text("older-extension", "use new_retry_backoff_ms", at: 101)
        let file = try await Self.open([newer, suffix, complete, spaces, older])
        let pager = Self.pager(file)
        let query = Q.words("retry_backoff_ms")

        // Act
        let first = try await Self.page(pager, query: query, sort: .newest)
        let next = try #require(first.next)
        let last = try await Self.page(pager, query: query, sort: .newest, after: next)
        let oldest = try await Self.page(pager, query: query, sort: .oldest)
        let relevant = try await Self.page(pager, query: query, sort: .relevance)
        let counts = try await pager.counts(Self.request(query, sort: .newest))

        // Assert
        #expect(first.hits.map(\.event) == [complete.id])
        #expect(last.hits.map(\.event) == [spaces.id])
        #expect(last.next == nil)
        #expect(oldest.hits.map(\.event) == [spaces.id])
        #expect(relevant.hits.map(\.event) == [complete.id])
        #expect(counts?.total == 2)
        await file.close()
    }

    /// A complete identifier can share an OR group with a regular word.
    @Test func anotherAlternativeCanMatchWithoutAnIdentifier() async throws {
        // Arrange
        let longer = TestEvent.text("contains-identifier", "old_retry_backoff_ms is obsolete", at: 103)
        let alternative = TestEvent.text("alternative-word", "the fallback is enabled", at: 102)
        let file = try await Self.open([longer, alternative])
        let term = QueryCondition(excluded: false, test: .term("retry_backoff_ms", beginning: false))
        let word = QueryCondition(excluded: false, test: .term("fallback", beginning: false))
        let query = Q.all(QueryRequirement(anyOf: [term, word]))

        // Act
        let answer = try await Self.page(Self.pager(file), query: query, sort: .relevance)

        // Assert
        #expect(answer.hits.map(\.event) == [alternative.id])
        #expect(answer.next == nil)
        await file.close()
    }

    /// has:file includes both file and image events and leaves plain text out.
    @Test func filesIncludeDocumentsAndImages() async throws {
        // Arrange
        let image = TestEvent(
            id: TestIDs.event("file-filter-image"), type: "m.room.message", timestamp: 103,
            content: ["msgtype": "m.image", "body": "lapwing.png", "url": "mxc://example.org/lapwingPNG"])
        let document = TestEvent(
            id: TestIDs.event("file-filter-document"), type: "m.room.message", timestamp: 102,
            content: ["msgtype": "m.file", "body": "lapwing.pdf", "url": "mxc://example.org/lapwingPDF"])
        let plain = TestEvent.text("file-filter-plain", "lapwing", at: 104)
        let file = try await Self.open([image, document, plain])
        let pager = Self.pager(file)
        let query = Q.all(Q.require(.has(.file)))

        // Act
        let first = try await Self.page(pager, query: query, sort: .newest)
        let next = try #require(first.next)
        let last = try await Self.page(pager, query: query, sort: .newest, after: next)
        let counts = try await pager.counts(Self.request(query, sort: .newest))

        // Assert
        #expect(first.hits.map(\.event) == [image.id])
        #expect(last.hits.map(\.event) == [document.id])
        #expect(last.next == nil)
        #expect(counts?.total == 2)
        await file.close()
    }

    /// Writes the messages with the move that populates the shipped search file.
    private static func open(_ events: [TestEvent]) async throws -> OpenedSearchFile {
        let room = try RoomId("!query-rule-fixture:example.org")
        let file = try await OpenedSearchFile.make()
        try await file.store.setRoom(room, own: .joined)
        try await file.store.store(events, in: room)
        let live = SearchFileWriterParts().liveIndex(
            readers: file.store.readers, file: try file.handle.writerConnection(), ownUser: SearchStore.alice, plaintext: file.store.plaintext,
            analyzer: SearchAnalyzer(forms: SystemWordForms()), clock: FixedSearchReceiveClock(SearchStore.receiveLimit))
        _ = try await live.recover()
        let move = SearchMove(
            readers: file.store.readers,
            writer: SearchFileMoveWriter(live: live, readers: file.handle.file.readers, salt: file.salt, store: SearchStoreState(file.store)),
            me: SearchStore.alice)
        for _ in 0..<10 {
            if try await move.step(first: [room]) == .finished {
                return file
            }
        }
        await file.close()
        throw SearchStoreError.superseded
    }

    /// The shipped pager over the fixture's file.
    private static func pager(_ file: OpenedSearchFile) -> any MessageSearchPaging {
        SearchFileEngines(now: { SearchStore.receiveLimit.milliseconds }).account(file.parts).pager()
    }

    /// A single-hit request so every accepted candidate must advance the cursor exactly once.
    private static func request(_ query: StructuredQuery, sort: SearchSort, after: MessagePageCursor? = nil) -> MessagePageRequest {
        MessagePageRequest(typed: UserText("fixture"), query: query, sort: sort, scope: .account, visible: .everything, after: after, pageSize: 1, sequence: 1)
    }

    /// The pager's answer on the selected order.
    private static func page(
        _ pager: any MessageSearchPaging, query: StructuredQuery, sort: SearchSort, after: MessagePageCursor? = nil
    ) async throws -> MessagePageAnswer {
        let outcome = try await pager.page(Self.request(query, sort: sort, after: after))
        guard case .page(let answer) = outcome else {
            throw SearchStoreError.superseded
        }
        return answer
    }
}
