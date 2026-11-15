import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The Mentions list's older mentions from the server (DESIGN.md 3.5.6): at the list's end the model asks the server for
/// its next page, page after page until one adds a mention the list lacked, and says what the server may still hold; a
/// failed request resumes from where it stopped, and a server without the list, or at its last page, is asked no more.
@MainActor
@Suite(.scratchDirectory)
struct OlderMentionsTests {
    /// Pages that add nothing are passed through until one adds a mention, which ends the ask with the next token; the
    /// next ask reaches the server's last page, and after it nothing more is asked.
    @Test func theEndAsksTheServerPageByPageUntilAMentionIsAdded() async throws {
        // Arrange
        let server = ScriptedOlderMentions([
            .stored(OlderMentionsPage(reported: 50, added: 0, next: .more("t2"))), .stored(OlderMentionsPage(reported: 50, added: 4, next: .more("t3"))),
            .stored(OlderMentionsPage(reported: 7, added: 7, next: .end)),
        ])
        let (store, model, _) = try await Self.model(asking: server)

        // Act
        let before = model.olderMentions
        model.loadMore()
        await untilChanged({ model.olderMentions }, from: .loading)
        let first = (model.olderMentions, server.requests)
        model.loadMore()
        await untilChanged({ model.olderMentions }, from: .loading)
        let last = model.olderMentions
        model.loadMore()
        let afterEnd = (model.olderMentions, server.requests)

        // Assert
        #expect(before == .notAsked && before.mayHaveMore)
        #expect(first.0 == .more("t3") && first.1 == [nil, "t2"])
        #expect(last == .none && !last.mayHaveMore)
        #expect(afterEnd.0 == .none && afterEnd.1 == [nil, "t2", "t3"])
        await store.release()
    }

    /// A request another process's ownership stopped leaves the list failed at its token, which it may still have more
    /// after; asking again resumes from that token.
    @Test func aFailedRequestResumesFromWhereItStopped() async throws {
        // Arrange
        let server = ScriptedOlderMentions([
            .stored(OlderMentionsPage(reported: 50, added: 50, next: .more("t2"))), .notOwned, .stored(OlderMentionsPage(reported: 3, added: 3, next: .end)),
        ])
        let (store, model, _) = try await Self.model(asking: server)

        // Act
        model.loadMore()
        await untilChanged({ model.olderMentions }, from: .loading)
        model.loadMore()
        await untilChanged({ model.olderMentions }, from: .loading)
        let failed = model.olderMentions
        model.loadMore()
        await untilChanged({ model.olderMentions }, from: .loading)

        // Assert
        #expect(failed == .failed(resumeFrom: "t2") && failed.mayHaveMore && failed.isFailed)
        #expect(model.olderMentions == .none)
        #expect(server.requests == [nil, "t2", "t2"])
        await store.release()
    }

    /// The page's mention reaches the rows a frame after its commit: until the rows show that commit the list still says
    /// it is loading, so its end line, on screen above rows that have not come in, cannot ask for the next page; once
    /// they do, more may follow from the page's token.
    @Test func theNextPageWaitsUntilTheRowsShowThePage() async throws {
        // Arrange
        let store = try await MentionsListTests.prepared()
        let server = CommittingOlderMentions(store)
        let (_, model, frames) = try await Self.model(asking: server, store: store)

        // Act
        model.loadMore()
        await model.olderFetchesSettled()
        let whileRowsLag = (older: model.olderMentions, rows: Self.rows(of: model))
        await frames.run { model.olderMentions != .loading }
        let shown = (older: model.olderMentions, rows: Self.rows(of: model))

        // Assert
        #expect(whileRowsLag.older == .loading && whileRowsLag.rows == 3)
        #expect(shown.older == .more("t2") && shown.rows == 4)
        await store.release()
    }

    /// The rows the model shows.
    static func rows(of model: MentionsListModel) -> Int {
        guard case .loaded(let output) = model.content else {
            return 0
        }
        return output.items.count
    }

    /// A server without `/notifications` ends the list's older mentions after one request.
    @Test func aServerWithoutTheListIsAskedOnce() async throws {
        // Arrange
        let server = ScriptedOlderMentions([.failed(.unsupported)])
        let (store, model, _) = try await Self.model(asking: server)

        // Act
        model.loadMore()
        await untilChanged({ model.olderMentions }, from: .loading)
        model.loadMore()

        // Assert
        #expect(model.olderMentions == .unsupported && !model.olderMentions.mayHaveMore)
        #expect(server.requests == [nil])
        await store.release()
    }

    /// The Mentions list of the three recorded mentions, read once, asking `server` for older ones.
    static func model(asking server: any OlderMentionsRequesting, store prepared: PresentationStore? = nil) async throws
        -> (PresentationStore, MentionsListModel, TestFrames)
    {
        let store = if let prepared { prepared } else { try await MentionsListTests.prepared() }
        let frames = TestFrames()
        let model = MentionsListModel(
            own: PresentationStore.own, rooms: .every, reader: store.readers, feed: store.feed, scheduler: frames,
            formatter: TimeFormatter(calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en_US_POSIX")), older: server)
        await frames.run {
            if case .loaded(let output) = model.content {
                return output.items.count == 3
            }
            return false
        }
        return (store, model, frames)
    }
}

/// A server whose one page records a new mention of the Garden in the store and reports that commit's version, as the
/// loader's page does; `notOwned` after it.
final class CommittingOlderMentions: OlderMentionsRequesting {
    /// The store the page commits to.
    private let store: PresentationStore
    /// Whether the page was answered.
    private let answered = Mutex(false)

    /// A server committing to `store`.
    init(_ store: PresentationStore) {
        self.store = store
    }

    /// Commits the mention and answers its page, more following from `t2`.
    func olderMentions(from token: String?) async -> OlderMentionsResult {
        guard !answered.withLock({ answered in defer { answered = true }; return answered }),
            let record = try? await store.sync([MentionsListTests.mention("$older", in: MentionsListTests.garden, from: PresentationStore.bob, at: 1_699_000_000_000)])
        else {
            return .notOwned
        }
        return .stored(OlderMentionsPage(reported: 1, added: 1, next: .more("t2"), version: record.version))
    }
}

/// A server's mentions answering scripted results in order (`notOwned` once they run out), recording the tokens asked.
final class ScriptedOlderMentions: OlderMentionsRequesting {
    /// The scripted results, in order.
    private let results: [OlderMentionsResult]
    /// The tokens asked for so far.
    private let asked = Mutex<[String?]>([])

    /// A server answering `results` in order.
    init(_ results: [OlderMentionsResult]) {
        self.results = results
    }

    /// The tokens asked for so far, in order.
    var requests: [String?] {
        asked.withLock { $0 }
    }

    /// Records `token` and answers the next scripted result.
    func olderMentions(from token: String?) async -> OlderMentionsResult {
        let index = asked.withLock { asked in
            asked.append(token)
            return asked.count - 1
        }
        return index < results.count ? results[index] : .notOwned
    }
}
