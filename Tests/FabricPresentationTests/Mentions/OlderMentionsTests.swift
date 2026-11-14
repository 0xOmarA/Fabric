import FabricCore
import FabricNotify
import FabricPresentation
import FabricRuntime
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
        let (store, model) = try await Self.model(asking: server)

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
        let (store, model) = try await Self.model(asking: server)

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

    /// A server without `/notifications` ends the list's older mentions after one request.
    @Test func aServerWithoutTheListIsAskedOnce() async throws {
        // Arrange
        let server = ScriptedOlderMentions([.failed(.unsupported)])
        let (store, model) = try await Self.model(asking: server)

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
    static func model(asking server: ScriptedOlderMentions) async throws -> (PresentationStore, MentionsListModel) {
        let store = try await MentionsListTests.prepared()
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
        return (store, model)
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
