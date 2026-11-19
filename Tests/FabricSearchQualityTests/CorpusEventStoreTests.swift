import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestSearchQuality
import Testing

/// The corpus written as an account store holds it after sync (`CorpusEventStore`), the store the search file's move
/// reads, holds exactly what this Mac holds of the corpus.
@Suite(.scratchDirectory)
struct CorpusEventStoreTests {
    /// Mistake: history not downloaded stored, an edit or a deletion lost, a message waiting for keys stored readable.
    /// The store holds one message event per held message plus one per edit, an `m.room.encrypted` event per message
    /// waiting for keys or never readable, nothing of history not downloaded, and every deleted message redacted.
    @Test func theStoreHoldsWhatThisMacHolds() async throws {
        // Arrange
        let corpus = try await SharedCorpus.corpus(.small)
        let held = corpus.messages.filter { $0.availability != .notDownloaded }
        let edits = held.filter { if case .edited = $0.history { $0.availability == .onThisMac } else { false } }.count
        let deleted = held.filter { if case .deleted = $0.history { $0.availability == .onThisMac } else { false } }.count
        let unreadable = held.filter { $0.availability == .waitingForKeys || $0.availability == .neverReadable }.count

        // Act
        let store = try await CorpusEventStore.make(corpus)
        let counts = try await store.readers.read { snapshot throws(StoreFailure) in
            (
                messages: try snapshot.query(CorpusEventCount.ofType, "m.room.message").first ?? 0,
                encrypted: try snapshot.query(CorpusEventCount.ofType, "m.room.encrypted").first ?? 0,
                redacted: try snapshot.query(CorpusEventCount.redacted, "").first ?? 0,
                edited: try snapshot.query(CorpusEventCount.edited, "").first ?? 0
            )
        }.value
        await store.writer.release()

        // Assert
        #expect(Int(counts.messages) == held.count - unreadable + edits)
        #expect(Int(counts.encrypted) == unreadable)
        #expect(Int(counts.redacted) == deleted)
        #expect(Int(counts.edited) == edits)
        #expect(store.messages.count == held.count)
        #expect(edits > 0 && deleted > 0 && unreadable > 0)
    }
}

/// The one command's summary names what an engine gets wrong and nothing more.
@Suite(.scratchDirectory)
struct YardstickReportFileTests {
    /// Mistake: a summary that hides a failing rule, or names one that holds. The truth's summary has a line for every
    /// kind of search and names no failing rule; a worse engine's names the rule it breaks.
    @Test func theSummaryNamesExactlyTheFailingRules() async throws {
        // Arrange
        let corpus = try await SharedCorpus.planted.value()
        let truth = try await SharedRuns.plantedTruth.value()
        let worse = try await YardstickRun.measure(WorseEngine(corpus: corpus, fault: .duplicateAcrossPages), on: corpus)

        // Act
        let truthLines = YardstickReportFile.summary(truth, title: "truth")
        let worseLines = YardstickReportFile.summary(worse, title: "worse")

        // Assert
        #expect(truthLines.filter { $0.contains(" fails: ") } == [])
        #expect(truthLines.filter { $0.hasPrefix("YARDSTICK kind ") }.count >= 10)
        #expect(worseLines.filter { $0.contains(" fails: ") }.map { $0.split(separator: " ")[2] } == ["pagingExactlyOnce"])
    }
}

/// Counts of the store's events.
enum CorpusEventCount: StoreQuery {
    /// Events of one type.
    case ofType
    /// Redacted events.
    case redacted
    /// Events whose effective content is an edit.
    case edited

    /// The type for `ofType`; nothing for the others (bound as unused text).
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .ofType: "SELECT count(*) FROM event WHERE type = ?1"
        case .redacted: "SELECT count(*) FROM event WHERE redaction = 2 AND ?1 IS NOT NULL"
        case .edited: "SELECT count(*) FROM event_effective WHERE edit_nid IS NOT NULL AND ?1 IS NOT NULL"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
