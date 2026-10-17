import FabricAPI
import FabricCore
import FabricCrypto
import FabricMedia
import FabricProtocol
import Foundation
import Testing

/// The media repository's fetch state machine (ES 1.5.2) over a scripted transfer sender and a manual clock.
struct MediaRepositoryTests {
    /// Two views of one resource share one fetch: one download, and both receive the same decoded image.
    @Test(.timeLimit(.minutes(1)))
    func twoViewsOfOneResourceShareOneDownloadAndOneDecode() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("shared")
            harness.transfers.answer(RepositoryHarness.downloadPath("shared"), with: .bytes(ImageFixtures.png(width: 64, height: 48)))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .image(try TargetPixels(64)),
                priority: .visible, demand: .automatic)

            // Act
            let first = await harness.repository.subscribe(request, for: MediaConsumer())
            let second = await harness.repository.subscribe(request, for: MediaConsumer())
            let firstReady = await firstState(of: first, where: isReady)
            let secondReady = await firstState(of: second, where: isReady)

            // Assert
            #expect(harness.transfers.requests == [RepositoryHarness.downloadPath("shared")])
            #expect(firstReady == secondReady)
            guard case .ready(.still(let image)) = firstReady else {
                Issue.record("expected a still image, got \(String(describing: firstReady))")
                return
            }
            #expect(image.pixelSize == (try PixelSize(width: 64, height: 48)))
        }
    }

    /// A download nobody wants any more is cancelled 2 s after the last view released it, and not before:
    /// a view that comes back within the delay keeps it running.
    @Test(.timeLimit(.minutes(1)))
    func scrolledAwayDownloadIsCancelledAfterTwoSecondsUnlessViewReturns() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("held")
            harness.transfers.answer(RepositoryHarness.downloadPath("held"), with: .hold)
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file,
                priority: .visible, demand: .automatic)
            let first = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.transfers.waitForRequests(1)
            await harness.repository.release(first)
            await harness.clock.waitForSleeper(dueWithin: .seconds(2))
            await harness.clock.advance(by: .milliseconds(1_500), step: .milliseconds(500))
            let returned = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.clock.advance(by: .seconds(5), step: .milliseconds(500))
            let cancellationsWhileWanted = harness.transfers.cancellations

            // Act
            await harness.repository.release(returned)
            await harness.clock.waitForSleeper(dueWithin: .seconds(2))
            await harness.clock.advance(by: .milliseconds(1_900), step: .milliseconds(100))
            let cancellationsBeforeDelay = harness.transfers.cancellations
            await harness.clock.advance(by: .milliseconds(200), step: .milliseconds(100))
            await settle()

            // Assert
            #expect(cancellationsWhileWanted == 0)
            #expect(cancellationsBeforeDelay == 0)
            #expect(harness.transfers.cancellations == 1)
            #expect(harness.transfers.requests.count == 1)
        }
    }

    /// A thumbnail that answers 500 is requested at most five times in an hour of awake time; a network epoch
    /// forgets the budget and requests it again at once (C75, MEDIA-03).
    @Test(.timeLimit(.minutes(1)))
    func thumbnailAnswering500IsRequestedAtMostFiveTimesPerHourAndAgainAfterEpoch() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("broken")
            let path = RepositoryHarness.thumbnailPath("broken", .scale320x240)
            harness.transfers.answer(path, with: .failure(.serverUnavailable(status: 500)))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.scale320x240, .still)), role: .content,
                target: .image(try TargetPixels(320)), priority: .visible, demand: .automatic)
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            await harness.transfers.waitForRequests(1)

            // Act
            for _ in 0..<59 {
                await harness.clock.advance(by: .seconds(60), step: .seconds(60))
                await settle()
            }
            let withinTheHour = harness.transfers.requests.count
            await harness.repository.networkChanged()
            await harness.transfers.waitForRequests(withinTheHour + 1)
            let state = await firstState(of: subscription, where: isFailed)

            // Assert
            #expect(withinTheHour == 5)
            #expect(harness.transfers.requests.count == 6)
            guard case .failed(.network(.serverUnavailable(status: 500)), .at) = state else {
                Issue.record("expected a network failure with a retry instant, got \(String(describing: state))")
                return
            }
        }
    }

    /// An encrypted attachment whose served bytes differ from the event's hash fails as a hash mismatch, is
    /// not cached, and leaves no plaintext anywhere (C61).
    @Test(.timeLimit(.minutes(1)))
    func corruptedEncryptedDownloadFailsAsHashMismatchWithoutCachingOrPlaintext() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let fixture = try encryptAttachment(ImageFixtures.png(width: 32, height: 32))
            var corrupted = fixture.ciphertext
            corrupted[corrupted.startIndex + 40] ^= 0x01
            let uri = try RepositoryHarness.uri("tampered")
            harness.transfers.answer(RepositoryHarness.downloadPath("tampered"), with: .bytes(corrupted))
            let key = try MediaResourceKey(source: .encrypted(EncryptedFileRef(uri: uri, encryption: fixture.encryption)), variant: .original)
            let request = MediaRequest(
                key: key, role: .content, target: .image(try TargetPixels(32)), priority: .visible, demand: .automatic)

            // Act
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let state = await firstState(of: subscription, where: isFailed)
            let cached = try await harness.cache.lookup(key.digest)

            // Assert
            #expect(state == .failed(.hashMismatch, .onUserAction))
            #expect(cached == nil)
            #expect(!FileManager.default.fileExists(atPath: harness.cache.file(for: key.digest).path(percentEncoded: false)))
            #expect(harness.plaintextLeftovers().isEmpty)
        }
    }

    /// An encrypted original above the automatic limit waits for the user without any request; asking for it
    /// downloads, verifies and decrypts it.
    @Test(.timeLimit(.minutes(1)))
    func largeEncryptedOriginalWaitsForUserThenDownloadsOnRequest() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let plaintext = ImageFixtures.png(width: 40, height: 30)
            let fixture = try encryptAttachment(plaintext)
            let uri = try RepositoryHarness.uri("large")
            harness.transfers.answer(RepositoryHarness.downloadPath("large"), with: .bytes(fixture.ciphertext))
            let key = try MediaResourceKey(source: .encrypted(EncryptedFileRef(uri: uri, encryption: fixture.encryption)), variant: .original)
            let declared = DeclaredByteCount.valid(try ByteCount(5 << 20))
            let request = MediaRequest(
                key: key, role: .content, target: .image(try TargetPixels(40)), priority: .visible,
                demand: .automaticUpTo(try ByteCount(1 << 20), declared: declared))
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let waiting = await firstState(of: subscription, where: isFailed)
            let requestsWhileWaiting = harness.transfers.requests.count

            // Act
            await harness.repository.requestDownload(key)
            let ready = await firstState(of: subscription, where: isReady)

            // Assert
            #expect(waiting == .failed(.awaitingUserAction(declared), .onUserAction))
            #expect(requestsWhileWaiting == 0)
            #expect(harness.transfers.requests == [RepositoryHarness.downloadPath("large")])
            guard case .ready(.still(let image)) = ready else {
                Issue.record("expected a decoded image, got \(String(describing: ready))")
                return
            }
            #expect(image.pixelSize == (try PixelSize(width: 40, height: 30)))
            #expect(try await harness.cache.lookup(key.digest)?.content == .ciphertext)
        }
    }

    /// Media this device sent is imported from its staged ciphertext instead of being downloaded again: the
    /// cache holds the ciphertext for an encrypted reference, and DC is told the import happened (MEDIA-10).
    @Test(.timeLimit(.minutes(1)))
    func sentImageIsImportedFromStagedCiphertextWithoutDownload() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let fixture = try encryptAttachment(ImageFixtures.png(width: 20, height: 10))
            let stagedURL = harness.root.appending(path: "staged.bin", directoryHint: .notDirectory)
            try fixture.ciphertext.write(to: stagedURL)
            let uri = try RepositoryHarness.uri("sent")
            harness.outgoing.stage(
                StagedCiphertext(file: StagedFile(url: stagedURL, byteCount: UInt64(fixture.ciphertext.count)), encryption: fixture.encryption),
                for: uri)
            let key = try MediaResourceKey(source: .encrypted(EncryptedFileRef(uri: uri, encryption: fixture.encryption)), variant: .original)
            let request = MediaRequest(
                key: key, role: .content, target: .image(try TargetPixels(20)), priority: .visible, demand: .automatic)

            // Act
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let ready = await firstState(of: subscription, where: isReady)
            let cached = try await harness.cache.lookup(key.digest)

            // Assert
            #expect(harness.transfers.requests.isEmpty)
            #expect(harness.outgoing.imported == [uri])
            #expect(cached?.content == .ciphertext)
            #expect(cached.map { (try? Data(contentsOf: $0.url)) == fixture.ciphertext } == true)
            guard case .ready(.still(let image)) = ready else {
                Issue.record("expected a decoded image, got \(String(describing: ready))")
                return
            }
            #expect(image.pixelSize == (try PixelSize(width: 20, height: 10)))
        }
    }

    /// `M_NOT_YET_UPLOADED` is shown as such with a retry instant, and the next attempt after that instant
    /// fetches the bytes once the uploader finished.
    @Test(.timeLimit(.minutes(1)))
    func notYetUploadedRetriesAndLoadsOnceUploaded() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("pending")
            let path = RepositoryHarness.downloadPath("pending")
            harness.transfers.answer(path, with: .failure(.rejected(.notYetUploaded, status: 504)))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file,
                priority: .visible, demand: .automatic)
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let pending = await firstState(of: subscription, where: isFailed)

            // Act
            harness.transfers.answer(path, with: .bytes(Data("finished".utf8)))
            await harness.clock.advance(by: .seconds(3), step: .seconds(1))
            let ready = await firstState(of: subscription, where: isReady)

            // Assert
            guard case .failed(.notYetUploaded, .at) = pending else {
                Issue.record("expected not yet uploaded with a retry instant, got \(String(describing: pending))")
                return
            }
            guard case .ready(.file(let media)) = ready else {
                Issue.record("expected a cached file, got \(String(describing: ready))")
                return
            }
            #expect(try Data(contentsOf: media.file.url) == Data("finished".utf8))
            #expect(harness.transfers.requests == [path, path])
        }
    }

    /// With the server's endpoint family unknown (never fetched `versions`), a download the authenticated
    /// endpoint answers `M_UNRECOGNIZED` is fetched again from the legacy endpoint and cached, and the
    /// repository keeps the legacy family: the next resource goes straight to the legacy endpoint (ES 1.2.5).
    @Test(.timeLimit(.minutes(1)))
    func unknownGenerationFallsBackToLegacyOnUnrecognizedAndCaches() async throws {
        try await RepositoryHarness.with(generation: .unknown) { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("old")
            let later = try RepositoryHarness.uri("later")
            harness.transfers.answer(RepositoryHarness.downloadPath("old"), with: .failure(.rejected(.unrecognized, status: 404)))
            harness.transfers.answer(RepositoryHarness.downloadPath("later"), with: .failure(.rejected(.unrecognized, status: 404)))
            harness.transfers.answer(RepositoryHarness.legacyDownloadPath("old"), with: .bytes(Data("legacy bytes".utf8)))
            harness.transfers.answer(RepositoryHarness.legacyDownloadPath("later"), with: .bytes(Data("later bytes".utf8)))
            let key = try MediaResourceKey(source: .plain(uri), variant: .original)
            let request = MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic)
            let laterRequest = MediaRequest(
                key: try MediaResourceKey(source: .plain(later), variant: .original), role: .content, target: .file,
                priority: .visible, demand: .automatic)

            // Act
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let ready = await firstState(of: subscription, where: isSettled)
            let cached = try await harness.cache.lookup(key.digest)
            let laterSubscription = await harness.repository.subscribe(laterRequest, for: MediaConsumer())
            let laterReady = await firstState(of: laterSubscription, where: isSettled)
            let generation = await harness.repository.endpointGeneration

            // Assert
            #expect(
                harness.transfers.requests == [
                    RepositoryHarness.downloadPath("old"), RepositoryHarness.legacyDownloadPath("old"),
                    RepositoryHarness.legacyDownloadPath("later"),
                ])
            guard case .ready(.file(let media)) = ready, case .ready(.file(let laterMedia)) = laterReady else {
                Issue.record("expected cached files, got \(String(describing: ready)) and \(String(describing: laterReady))")
                return
            }
            #expect(try Data(contentsOf: media.file.url) == Data("legacy bytes".utf8))
            #expect(try Data(contentsOf: laterMedia.file.url) == Data("later bytes".utf8))
            #expect(cached.map { (try? Data(contentsOf: $0.url)) == Data("legacy bytes".utf8) } == true)
            #expect(generation == .legacy)
        }
    }

    /// A server known to serve authenticated media that answers `M_UNRECOGNIZED` fails the download as that
    /// rejection, waiting for the user, and never falls back to the legacy endpoint (C92).
    @Test(.timeLimit(.minutes(1)))
    func authenticatedGenerationFailsOnUnrecognizedWithoutLegacyFallback() async throws {
        try await RepositoryHarness.with(generation: .authenticated) { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("strict")
            harness.transfers.answer(RepositoryHarness.downloadPath("strict"), with: .failure(.rejected(.unrecognized, status: 404)))
            harness.transfers.answer(RepositoryHarness.legacyDownloadPath("strict"), with: .bytes(Data("legacy bytes".utf8)))
            let key = try MediaResourceKey(source: .plain(uri), variant: .original)
            let request = MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic)

            // Act
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let state = await firstState(of: subscription, where: isSettled)
            let cached = try await harness.cache.lookup(key.digest)
            let generation = await harness.repository.endpointGeneration

            // Assert
            #expect(state == .failed(.network(.rejected(.unrecognized, status: 404)), .onUserAction))
            #expect(harness.transfers.requests == [RepositoryHarness.downloadPath("strict")])
            #expect(cached == nil)
            #expect(generation == .authenticated)
        }
    }

    /// A repository that started without known facts and is then told the stored facts name the authenticated family
    /// (a v1.11 server's `/versions` arrived) fails an unrecognised download as that rejection and never asks the legacy
    /// endpoint (C92, ES 1.2.5).
    @Test(.timeLimit(.minutes(1)))
    func authenticatedFactsArrivingLaterStopTheLegacyFallback() async throws {
        try await RepositoryHarness.with(generation: .unknown) { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("modern")
            harness.transfers.answer(RepositoryHarness.downloadPath("modern"), with: .failure(.rejected(.unrecognized, status: 404)))
            harness.transfers.answer(RepositoryHarness.legacyDownloadPath("modern"), with: .bytes(Data("legacy bytes".utf8)))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file, priority: .visible,
                demand: .automatic)

            // Act
            await harness.repository.useEndpointGeneration(.authenticated)
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let state = await firstState(of: subscription, where: isSettled)
            let generation = await harness.repository.endpointGeneration

            // Assert
            #expect(state == .failed(.network(.rejected(.unrecognized, status: 404)), .onUserAction))
            #expect(harness.transfers.requests == [RepositoryHarness.downloadPath("modern")])
            #expect(generation == .authenticated)
        }
    }

    /// Stored facts naming the legacy family (a server that advertises only versions before v1.11) send the first
    /// download straight to the legacy endpoint, without an authenticated request first (ES 1.2.5).
    @Test(.timeLimit(.minutes(1)))
    func legacyFactsSendTheFirstDownloadToTheLegacyEndpoint() async throws {
        try await RepositoryHarness.with(generation: .unknown) { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("vintage")
            harness.transfers.answer(RepositoryHarness.legacyDownloadPath("vintage"), with: .bytes(Data("vintage bytes".utf8)))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file, priority: .visible,
                demand: .automatic)

            // Act
            await harness.repository.useEndpointGeneration(.legacy)
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            let state = await firstState(of: subscription, where: isSettled)

            // Assert
            guard case .ready(.file(let media)) = state else {
                Issue.record("expected a cached file, got \(String(describing: state))")
                return
            }
            #expect(try Data(contentsOf: media.file.url) == Data("vintage bytes".utf8))
            #expect(harness.transfers.requests == [RepositoryHarness.legacyDownloadPath("vintage")])
        }
    }

    /// Facts that still say nothing about `/versions` keep the legacy family the server taught the repository through
    /// an unrecognised authenticated read, so the next download is not sent to the authenticated endpoint again.
    @Test(.timeLimit(.minutes(1)))
    func unknownFactsKeepTheLegacyFamilyTheServerTaught() async throws {
        try await RepositoryHarness.with(generation: .unknown) { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("taught")
            harness.transfers.answer(RepositoryHarness.downloadPath("taught"), with: .failure(.rejected(.unrecognized, status: 404)))
            harness.transfers.answer(RepositoryHarness.legacyDownloadPath("taught"), with: .bytes(Data("taught bytes".utf8)))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file, priority: .visible,
                demand: .automatic)
            let subscription = await harness.repository.subscribe(request, for: MediaConsumer())
            _ = await firstState(of: subscription, where: isSettled)

            // Act
            await harness.repository.useEndpointGeneration(.unknown)
            let generation = await harness.repository.endpointGeneration

            // Assert
            #expect(generation == .legacy)
        }
    }

    /// Bytes that are not an image fail the image view as an unsupported format named by sniffing, while a
    /// file view of the same resource gets the cached file.
    @Test(.timeLimit(.minutes(1)))
    func bytesImageIOCannotDecodeFailImageViewButServeFileView() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("notes")
            harness.transfers.answer(RepositoryHarness.downloadPath("notes"), with: .bytes(Data("plain text, not pixels".utf8)))
            let key = try MediaResourceKey(source: .plain(uri), variant: .original)
            let image = MediaRequest(key: key, role: .content, target: .image(try TargetPixels(100)), priority: .visible, demand: .automatic)
            let file = MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic)

            // Act
            let imageView = await harness.repository.subscribe(image, for: MediaConsumer())
            let fileView = await harness.repository.subscribe(file, for: MediaConsumer())
            let imageState = await firstState(of: imageView, where: isFailed)
            let fileState = await firstState(of: fileView, where: isReady)

            // Assert
            #expect(imageState == .failed(.unsupportedFormat(.unrecognized), .onUserAction))
            guard case .ready(.file(let media)) = fileState else {
                Issue.record("expected the file, got \(String(describing: fileState))")
                return
            }
            #expect(media.file.content == .plainBytes)
            #expect(harness.transfers.requests.count == 1)
        }
    }

    /// A redaction evicts every cached representation of the event's media from disk; a view that still shows
    /// it fetches it again.
    @Test(.timeLimit(.minutes(1)))
    func evictionRemovesCachedRepresentationsOfRedactedURIs() async throws {
        try await RepositoryHarness.with { harness in
            // Arrange
            let uri = try RepositoryHarness.uri("redacted")
            harness.transfers.answer(RepositoryHarness.downloadPath("redacted"), with: .bytes(Data("bytes".utf8)))
            harness.transfers.answer(RepositoryHarness.thumbnailPath("redacted", .crop96), with: .bytes(ImageFixtures.png(width: 96, height: 96)))
            let original = try MediaResourceKey(source: .plain(uri), variant: .original)
            let avatar = try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.crop96, .still))
            let first = await harness.repository.subscribe(
                MediaRequest(key: original, role: .content, target: .file, priority: .visible, demand: .automatic), for: MediaConsumer())
            let second = await harness.repository.subscribe(
                MediaRequest(key: avatar, role: .avatar, target: .image(try TargetPixels(96)), priority: .visible, demand: .automatic),
                for: MediaConsumer())
            _ = await firstState(of: first, where: isReady)
            _ = await firstState(of: second, where: isReady)
            await harness.repository.release(first)
            await harness.repository.release(second)

            // Act
            try await harness.repository.evict([uri])
            let originalAfter = try await harness.cache.lookup(original.digest)
            let avatarAfter = try await harness.cache.lookup(avatar.digest)

            // Assert
            #expect(originalAfter == nil)
            #expect(avatarAfter == nil)
            #expect(try await harness.cache.bytes(in: .originals) == 0)
            #expect(try await harness.cache.bytes(in: .avatars) == 0)
        }
    }
}
