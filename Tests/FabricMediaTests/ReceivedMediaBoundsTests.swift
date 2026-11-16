import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestTime
import Foundation
import Testing

/// A download writes no more than its bound (`ReceivedMediaBounds`, hostile-input audit B4): a message that declares
/// 500,000 bytes and a server that serves 40 MB stop at the declared size and 64 KiB, nothing is cached and nothing is
/// left to resume, and the views are told the file is larger than allowed; the same holds for a download that publishes
/// no counts, by its finished size; a thumbnail nobody declared a size for stops at 8 MiB; a file the person asked for
/// that declares nothing is bounded by the request layer alone.
struct ReceivedMediaBoundsTests {
    /// The bytes of the oversized answer: 40 MB.
    static let served = 40_000_000
    /// The pieces the fake writes them in.
    static let chunk = 1 << 20

    /// A request for the original of `name` with `demand`.
    static func request(_ name: String, demand: MediaDemand, target: MediaTarget = .file) throws -> MediaRequest {
        MediaRequest(
            key: try MediaResourceKey(source: .plain(try RepositoryHarness.uri(name)), variant: .original), role: .content, target: target,
            priority: .visible, demand: demand)
    }

    /// The files of the cache folder other than its index: what a download left.
    static func leftovers(in harness: RepositoryHarness) -> [String] {
        let folder = harness.cache.directory.path(percentEncoded: false)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix("index") && $0 != "tmp" }
    }

    /// An encrypted image's automatic fetch declares 500,000 bytes and the server serves 40 MB: the download carries
    /// 565,536 bytes as its answer limit and is cut one byte past it (the request layer's cut), the views see it
    /// failed as larger than declared, retried only on user action, and the cache folder holds nothing of it, no partial
    /// file to resume either.
    @Test func aDownloadFarOverItsDeclaredSizeIsCutAtTheBoundAndNothingIsKept() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let gate = FakeGate()
            harness.transfers.answer(RepositoryHarness.downloadPath("liar"), with: .chunked(gate, chunk: Self.chunk))
            let declared = try ByteCount(500_000)
            let request = try Self.request("liar", demand: .automaticUpTo(try ByteCount(1 << 20), declared: .valid(declared)))
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.time.settle()

            // Act
            gate.open(with: Data(count: Self.served))
            let failed = await firstState(of: subscription, where: isSettled)
            await harness.time.settle()

            // Assert
            #expect(failed == .failed(.largerThanAllowed(.declared(declared, allowed: 565_536)), .onUserAction))
            #expect(harness.transfers.written(RepositoryHarness.downloadPath("liar")) == 565_536 + 1)
            #expect(harness.transfers.answerLimits == [.atMost(bytes: 565_536)])
            #expect(Self.leftovers(in: harness) == [])
        }
    }

    /// The person opens a file that declares 500,000 bytes and the server serves 40 MB at once, with no count on the way:
    /// the finished file is measured, deleted, and the open fails as larger than declared; nothing is cached.
    @Test func aFinishedDownloadOverItsBoundIsDeletedEvenWithoutCounts() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            harness.transfers.answer(RepositoryHarness.downloadPath("quiet-liar"), with: .bytes(Data(count: Self.served)))
            let declared = try ByteCount(500_000)
            let request = try Self.request("quiet-liar", demand: .userAction(declared: .valid(declared)))

            // Act
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            _ = await firstState(of: subscription, where: { if case .failed(.awaitingUserAction, _) = $0 { true } else { false } })
            await harness.repository.requestDownload(request.key)
            let failed = await firstState(of: subscription, where: { if case .failed(.awaitingUserAction, _) = $0 { false } else { isSettled($0) } })
            await harness.time.settle()

            // Assert
            #expect(failed == .failed(.largerThanAllowed(.declared(declared, allowed: 565_536)), .onUserAction))
            #expect(Self.leftovers(in: harness) == [])
        }
    }

    /// A picture fetched without asking that declares no size (a sender's thumbnail in the Files tab) stops at 8 MiB.
    @Test func anUndeclaredAutomaticDownloadStopsAtEightMebibytes() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let gate = FakeGate()
            harness.transfers.answer(RepositoryHarness.downloadPath("thumb"), with: .chunked(gate, chunk: Self.chunk))
            let request = try Self.request("thumb", demand: .automatic, target: .image(try TargetPixels(64)))
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.time.settle()

            // Act
            gate.open(with: Data(count: Self.served))
            let failed = await firstState(of: subscription, where: isSettled)
            await harness.time.settle()

            // Assert
            #expect(failed == .failed(.largerThanAllowed(.undeclared(allowed: 8 << 20)), .onUserAction))
            #expect(harness.transfers.written(RepositoryHarness.downloadPath("thumb")) == (8 << 20) + 1)
            #expect(harness.transfers.answerLimits == [.atMost(bytes: 8 << 20)])
            #expect(Self.leftovers(in: harness) == [])
        }
    }

    /// A file the person asked for that declares no size is not bounded here: 9 MiB arrive whole and are cached.
    @Test func anUndeclaredFileThePersonAskedForIsBoundedByTheRequestLayerAlone() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let gate = FakeGate()
            harness.transfers.answer(RepositoryHarness.downloadPath("asked"), with: .chunked(gate, chunk: Self.chunk))
            let request = try Self.request("asked", demand: .userAction(declared: .absent))
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            _ = await firstState(of: subscription, where: { if case .failed(.awaitingUserAction, _) = $0 { true } else { false } })
            await harness.repository.requestDownload(request.key)
            await harness.time.settle()

            // Act
            gate.open(with: Data(count: 9 << 20))
            let ready = await firstState(of: subscription, where: { if case .failed(.awaitingUserAction, _) = $0 { false } else { isSettled($0) } })

            // Assert
            guard case .ready(.file(let media)) = ready else {
                Issue.record("expected the file, got \(String(describing: ready))")
                return
            }
            #expect(media.file.bytes == 9 << 20)
        }
    }

    /// The table: a declared size gets an eighth more, at least 64 KiB; nothing declared gets 8 MiB when fetched without
    /// asking and the request layer's bound when the person asked; one download wanted by several views takes the widest.
    @Test func boundsFollowTheDeclaredSizeAndTheWidestDemand() throws {
        // Arrange
        let small = try ByteCount(1_000)
        let large = try ByteCount(80_000_000)
        let limit = try ByteCount(1 << 20)

        // Act
        let bounds = [
            ReceivedMediaBounds.download(for: .userAction(declared: .valid(small))),
            ReceivedMediaBounds.download(for: .automaticUpTo(limit, declared: .valid(large))),
            ReceivedMediaBounds.download(for: .automatic),
            ReceivedMediaBounds.download(for: .automaticUpTo(limit, declared: .invalid)),
            ReceivedMediaBounds.download(for: .userAction(declared: .absent)),
        ]
        let widest = ReceivedMediaBounds.download(for: [.automatic, .userAction(declared: .valid(small))])
        let unbounded = ReceivedMediaBounds.download(for: [.automatic, .userAction(declared: .absent)])

        // Assert
        #expect(
            bounds == [
                .declared(small, allowed: 1_000 + 65_536), .declared(large, allowed: 90_000_000), .undeclared(allowed: 8 << 20),
                .undeclared(allowed: 8 << 20), .requestLayer,
            ])
        #expect(widest == .undeclared(allowed: 8 << 20))
        #expect(unbounded == .requestLayer)
        #expect(bounds[0].isPassed(byWritten: 66_536) == false && bounds[0].isPassed(byWritten: 66_537))
    }
}
