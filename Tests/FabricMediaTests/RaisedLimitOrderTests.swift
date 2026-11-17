import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// Several views of one original decide together whatever order the repository keeps them in: one view whose demand
/// allows the download by itself is enough, and the size the views know is the one shown while they wait. Raising the
/// automatic download limit follows every picture again, the view under the new limit subscribing before the view
/// under the old one is released (`RepositoryMediaInterest.limitChanged`); on 2026-11-17 the repository took one of two
/// limited demands by the order of its table, and a picture that showed Load stayed on it (FabricUI's
/// `ImageLoadingCauseTests.raisingTheLimitLoadsAPictureWaitingForLoad(room:)` failed 3 runs in 50, and these rounds 10
/// in 16). Each round is a new picture whose views get new identifiers, so their order in the repository's table differs
/// from round to round within one run.
@Suite
struct RaisedLimitOrderTests {
    /// Sixteen rounds of `body`, each on a new encrypted 8 × 6 picture named for its round and served by the harness;
    /// returns the rounds whose original was never asked for.
    static func rounds(
        in harness: RepositoryHarness, _ body: (MediaResourceKey) async throws -> [MediaSubscription]
    ) async throws -> [Int] {
        var stuck: [Int] = []
        var kept: [MediaSubscription] = []
        for round in 0..<16 {
            let fixture = try encryptAttachment(ImageFixtures.png(width: 8, height: 6))
            let name = "raised-\(round)"
            harness.transfers.answer(RepositoryHarness.downloadPath(name), with: .bytes(fixture.ciphertext))
            let key = try MediaResourceKey(
                source: .encrypted(EncryptedFileRef(uri: try RepositoryHarness.uri(name), encryption: fixture.encryption)), variant: .original)
            kept += try await body(key)
            await harness.time.settle()
            if !harness.transfers.requests.contains(RepositoryHarness.downloadPath(name)) {
                stuck.append(round)
            }
        }
        for subscription in kept {
            await harness.repository.release(subscription)
        }
        return stuck
    }

    /// A content request for `key` with `demand`.
    static func request(_ key: MediaResourceKey, _ demand: MediaDemand) -> MediaRequest {
        MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: demand)
    }

    /// The limit raised: the view under the new limit subscribes, then the view under the old one is released.
    @Test func aRaisedLimitStartsAWaitingOriginalWhileTheOldLimitsViewIsStillThere() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let declared = DeclaredByteCount.valid(try ByteCount(3 << 20))

            // Act
            let stuck = try await Self.rounds(in: harness) { key in
                let old = await harness.repository.subscribe(Self.request(key, .automaticUpTo(try ByteCount(1 << 20), declared: declared)), for: MediaConsumer())
                await harness.time.settle()
                let new = await harness.repository.subscribe(Self.request(key, .automaticUpTo(try ByteCount(20 << 20), declared: declared)), for: MediaConsumer())
                await harness.repository.release(old)
                return [new]
            }

            // Assert
            #expect(stuck.isEmpty, "rounds whose original was never asked for although the raised limit allows it: \(stuck)")
        }
    }

    /// Two views of one picture under two limits, both kept: the higher limit, which allows it, starts the download.
    @Test func theHigherOfTwoLimitsStartsTheDownloadWhileBothViewsHoldIt() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let declared = DeclaredByteCount.valid(try ByteCount(3 << 20))

            // Act
            let stuck = try await Self.rounds(in: harness) { key in
                let low = await harness.repository.subscribe(Self.request(key, .automaticUpTo(try ByteCount(1 << 20), declared: declared)), for: MediaConsumer())
                await harness.time.settle()
                let high = await harness.repository.subscribe(Self.request(key, .automaticUpTo(try ByteCount(20 << 20), declared: declared)), for: MediaConsumer())
                return [low, high]
            }

            // Assert
            #expect(stuck.isEmpty, "rounds whose original was never asked for although one view's limit allows it: \(stuck)")
        }
    }

    /// A view that knows the size, within its limit, starts the download beside a view with a higher limit that knows no
    /// size.
    @Test func aViewThatKnowsTheSizeStartsTheDownloadBesideOneThatDoesNot() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let known = DeclaredByteCount.valid(try ByteCount(500_000))

            // Act
            let stuck = try await Self.rounds(in: harness) { key in
                let blind = await harness.repository.subscribe(Self.request(key, .automaticUpTo(try ByteCount(20 << 20), declared: .absent)), for: MediaConsumer())
                await harness.time.settle()
                let knowing = await harness.repository.subscribe(
                    Self.request(key, .automaticUpTo(try ByteCount(1 << 20), declared: known)), for: MediaConsumer())
                return [blind, knowing]
            }

            // Assert
            #expect(stuck.isEmpty, "rounds whose original was never asked for although one view knows it is within its limit: \(stuck)")
        }
    }

    /// Two views that wait for the person show the size the one that knows it declares, also when the one that knows no
    /// size came first and the resource already waited.
    @Test func viewsThatWaitShowTheSizeOneOfThemKnows() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let size = DeclaredByteCount.valid(try ByteCount(3 << 20))
            var shown: [MediaFetchState?] = []

            // Act
            _ = try await Self.rounds(in: harness) { key in
                let blind = await harness.repository.subscribe(Self.request(key, .userAction(declared: .absent)), for: MediaConsumer())
                await harness.time.settle()
                let knowing = await harness.repository.subscribe(Self.request(key, .userAction(declared: size)), for: MediaConsumer())
                shown.append(await firstState(of: blind, where: isFailed))
                return [blind, knowing]
            }

            // Assert
            #expect(shown.allSatisfy { $0 == .failed(.awaitingUserAction(size), .onUserAction) }, "\(shown)")
        }
    }
}
