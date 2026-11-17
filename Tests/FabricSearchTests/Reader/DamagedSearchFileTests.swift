import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// A page of the sealed search file that fails its seal (`StoreFailure.io(code: 8202)`, the sealed page layer's
/// `SQLITE_IOERR_DATA`): the reader says the search file is damaged, asks nothing more, and returns no partial list.
@Suite(.scratchDirectory)
struct DamagedSearchFileTests {
    /// The walk's second batch meets a damaged page: the page fails as `searchFileDamaged` after exactly that read,
    /// with nothing of the first batch returned, and the counts and the total fail the same way. Mistake caught: a
    /// damaged page reported as a passing failure, retried, or answered with the matches read before it.
    @Test func aDamagedPageEndsThePageAsDamaged() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.file.transaction {
            for index in 0..<300 {
                try fixture.add("budget \(index)", daysAgo: Double(index) * 0.01, room: index.isMultiple(of: 2) ? ReaderFixture.daily : ReaderFixture.quiet)
            }
        }
        let query = try fixture.engine(Q.words("budget"))
        let store = FailingStore(file: fixture.file, failure: .io(code: 8202), afterReads: 1)
        let reader = SearchFileReader(store: store, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let page = Result { () throws(SearchReaderFailure) in try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: ReaderFixture.someUse) }
        let readsOfThePage = store.reads
        let counts = Result { () throws(SearchReaderFailure) in try reader.counts(query) }
        let total = Result { () throws(SearchReaderFailure) in try reader.total(query, upTo: 1_000) }

        // Assert
        #expect(throws: SearchReaderFailure.searchFileDamaged) { try page.get() }
        #expect(readsOfThePage == 2)
        #expect(throws: SearchReaderFailure.searchFileDamaged) { try counts.get() }
        #expect(throws: SearchReaderFailure.searchFileDamaged) { try total.get() }
    }

    /// Any other failure of the search file stays a failure worth another try. Mistake caught: every failure read as
    /// damage, which would rebuild the file on a busy moment.
    @Test func anotherFailureIsNotDamage() throws {
        // Arrange
        let fixture = try ReaderFixture()
        try fixture.add("budget", daysAgo: 1)
        let query = try fixture.engine(Q.words("budget"))
        let store = FailingStore(file: fixture.file, failure: .busy, afterReads: 0)
        let reader = SearchFileReader(store: store, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())

        // Act
        let page = Result { () throws(SearchReaderFailure) in try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: ReaderFixture.noUse) }

        // Assert
        #expect(throws: SearchReaderFailure.store(.busy)) { try page.get() }
    }
}

/// The plain search file whose reads fail with `failure` once `afterReads` of them have answered.
final class FailingStore: SearchMatchStore {
    /// The file read.
    let file: PlainSearchFile
    /// The failure.
    let failure: StoreFailure
    /// How many reads answer before the failure.
    let afterReads: Int
    /// Reads asked so far.
    private(set) var reads = 0

    /// A failing view of `file`.
    init(file: PlainSearchFile, failure: StoreFailure, afterReads: Int) {
        self.file = file
        self.failure = failure
        self.afterReads = afterReads
    }

    /// Counts one read and fails it once the answering ones are used up.
    private func read() throws(StoreFailure) {
        reads += 1
        if reads > afterReads {
            throw failure
        }
    }

    func matches(_ probe: MatchProbe) throws(StoreFailure) -> MatchBatch {
        try read()
        return try file.matches(probe)
    }

    func facets(_ probe: MatchProbe) throws(StoreFailure) -> [FacetCount] {
        try read()
        return try file.facets(probe)
    }

    func count(_ probe: MatchProbe) throws(StoreFailure) -> Int {
        try read()
        return try file.count(probe)
    }

    func threadRoots(writtenBy sender: UserId) throws(StoreFailure) -> Set<EventId> {
        try read()
        return try file.threadRoots(writtenBy: sender)
    }

    func records(_ keys: [SearchDocKey]) throws(StoreFailure) -> [SearchRecord] {
        try read()
        return try file.records(keys)
    }

    var work: SearchFileWork { file.work }
}
