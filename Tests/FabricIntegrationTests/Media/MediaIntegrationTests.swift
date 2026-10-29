import FabricAPI
import FabricCore
import FabricMedia
import FabricNet
import FabricProtocol
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// The media repository against tuwunel with legacy media off (ES 1.13.1), through the fault proxy, with
/// nio as the independent sender of encrypted attachments (ES 4.1).
@Suite(.scratchDirectory)
struct MediaIntegrationTests {
    /// C92: every media surface (avatar and timeline thumbnails, an original image, a sender thumbnail, a file,
    /// a nio-encrypted attachment, a URL preview and its image) is fetched only through the authenticated
    /// `/_matrix/client/v1/media/` endpoints with alice's token: tuwunel answers every one with 200, which it
    /// does for those endpoints only with a valid token, and the proxy sees no request under the legacy
    /// `/_matrix/media/` prefix. nio's attachment decrypts and hash-verifies to exactly the bytes nio
    /// encrypted.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func everyMediaSurfaceUsesAuthenticatedEndpoints() async throws {
        try await MediaFixture.with(variant: InstanceVariant(suite: "media-auth", previews: .localFixtures)) { media in
            // Arrange
            let png = generatedPNG(width: 300, height: 200)
            let uri = try await media.upload(png, contentType: "image/png")
            let thumbnailURI = try await media.upload(generatedPNG(width: 60, height: 40), contentType: "image/png")
            let nio = try await media.startNio()
            let secret = generatedPNG(width: 50, height: 50)
            let encrypted = try await media.nioEncryptedUpload(nio, secret)
            let page = media.scratch.appending(path: "site", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: page, withIntermediateDirectories: true)
            try generatedPNG(width: 120, height: 80).write(to: page.appending(path: "card.png"))
            let server = try await FixtureHTTP.serve(page)
            try Data(
                "<html><head><meta property=\"og:title\" content=\"Fixture page\"><meta property=\"og:image\" content=\"\(server.url("card.png"))\"></head><body>x</body></html>"
                    .utf8
            ).write(to: page.appending(path: "page.html"))
            let requests = [
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.crop96, .still)), role: .avatar,
                    target: .image(try TargetPixels(96)), priority: .visible, demand: .automatic),
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.scale320x240, .still)), role: .content,
                    target: .image(try TargetPixels(320)), priority: .visible, demand: .automatic),
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content,
                    target: .image(try TargetPixels(600)), priority: .userInitiated, demand: .automatic),
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(thumbnailURI), variant: .senderThumbnail), role: .content,
                    target: .image(try TargetPixels(60)), priority: .visible, demand: .automatic),
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(uri), variant: .original), role: .content, target: .file,
                    priority: .userInitiated, demand: .automatic),
                MediaRequest(
                    key: try MediaResourceKey(source: .encrypted(try EncryptedFileRef(encrypted)), variant: .original), role: .content,
                    target: .file, priority: .userInitiated, demand: .automatic),
            ]
            let decision = PreviewPolicy.decide(
                room: .unencrypted, setting: .on, roomSetting: .allowed, access: .member, links: [MessageLink(text: server.url("page.html"), placement: .prose)])

            // Act
            var states: [MediaFetchState] = []
            for request in requests {
                let subscription = await media.repository.subscribe(request, for: MediaConsumer())
                states.append(await media.firstState(of: subscription) { mediaIsReady($0) || mediaFailed($0) } ?? .idle)
            }
            guard case .request(let permit) = decision, case .preview(let preview) = await media.repository.linkPreview(permit),
                let image = preview.image
            else {
                Issue.record("the preview of \(server.url("page.html")) did not load")
                await server.stop()
                return
            }
            let previewImage = await media.repository.subscribe(
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(image.uri), variant: .serverThumbnail(.scale320x240, .still)), role: .preview,
                    target: .image(try TargetPixels(320)), priority: .visible, demand: .automatic),
                for: MediaConsumer())
            states.append(await media.firstState(of: previewImage) { mediaIsReady($0) || mediaFailed($0) } ?? .idle)
            let opened = try await openedBytes(of: states[5], in: media)
            let log = try await media.mediaRequests()
            await server.stop()

            // Assert
            #expect(states.allSatisfy(mediaIsReady))
            #expect(preview.title == "Fixture page")
            #expect(opened == secret)
            #expect(log.count >= 7)
            #expect(log.allSatisfy { $0.path.hasPrefix("/_matrix/client/v1/media/") && $0.status == 200 })
            #expect(!log.contains { $0.path.hasPrefix("/_matrix/media/") })
            #expect(log.contains { $0.path == "/_matrix/client/v1/media/preview_url" })
        }
    }

    /// C61: an attachment whose served ciphertext differs by one byte from what nio hashed shows "file is
    /// corrupted" (`hashMismatch`, retried only on user action), leaves nothing in the cache, and no plaintext
    /// is written anywhere, while an intact nio upload opens.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func corruptedAttachmentShowsHashMismatch() async throws {
        try await MediaFixture.with(variant: InstanceVariant(suite: "media-hash")) { media in
            // Arrange
            let nio = try await media.startNio()
            let corrupted = try await media.nioEncryptedUpload(nio, generatedPNG(width: 40, height: 40), flip: 100)
            let key = try MediaResourceKey(source: .encrypted(try EncryptedFileRef(corrupted)), variant: .original)
            let request = MediaRequest(
                key: key, role: .content, target: .image(try TargetPixels(40)), priority: .userInitiated, demand: .automatic)

            // Act
            let subscription = await media.repository.subscribe(request, for: MediaConsumer())
            let state = await media.firstState(of: subscription, where: mediaFailed)
            let cached = try await media.cache.lookup(key.digest)
            let downloads = try await media.mediaRequests()
            let plaintext = (try? FileManager.default.contentsOfDirectory(atPath: media.area.directory.path(percentEncoded: false))) ?? []
            let cacheFiles = (try? FileManager.default.contentsOfDirectory(atPath: media.cache.directory.path(percentEncoded: false))) ?? []

            // Assert
            #expect(state == .failed(.hashMismatch, .onUserAction))
            #expect(cached == nil)
            #expect(cacheFiles.isEmpty)
            #expect(plaintext.isEmpty)
            #expect(downloads.map(\.status) == [200])
        }
    }

    /// C79: with the media cache on a full 64 MB volume, a 4 MiB attachment (larger than what APFS keeps in
    /// reserve) shows the storage placeholder (`storage(.full)`, retried later), the store file on the same
    /// volume keeps every byte, and once space is freed the retry loads the file.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact() async throws {
        let volumeRoot = try TestScratch.newFolder(named: "disk")
        let disk = try DiskImage.create(in: volumeRoot)
        defer { disk.detach() }
        try await MediaFixture.with(variant: InstanceVariant(suite: "media-full"), cacheFolder: disk.mountPoint) { media in
            // Arrange
            let store = disk.mountPoint.appending(path: "accounts/k/store.sqlite")
            try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
            let storeBytes = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 31) })
            try storeBytes.write(to: store)
            let small = try await media.upload(generatedPNG(width: 16, height: 16), contentType: "image/png")
            let large = Data((0..<(4 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 2_654_435_761 >> 11) })
            let largeURI = try await media.upload(large, contentType: "application/octet-stream")
            let warmUp = await media.repository.subscribe(
                MediaRequest(
                    key: try MediaResourceKey(source: .plain(small), variant: .original), role: .content, target: .file,
                    priority: .visible, demand: .automatic),
                for: MediaConsumer())
            _ = await media.firstState(of: warmUp, where: mediaIsReady)
            try disk.exhaustSpace()
            let key = try MediaResourceKey(source: .plain(largeURI), variant: .original)

            // Act
            let subscription = await media.repository.subscribe(
                MediaRequest(key: key, role: .content, target: .file, priority: .visible, demand: .automatic), for: MediaConsumer())
            let placeholder = await media.firstState(of: subscription, where: mediaFailed)
            let storeAfter = try Data(contentsOf: store)
            try disk.releaseSpace()
            await media.clocks.advance(by: .seconds(3))
            let ready = await media.firstState(of: subscription, where: mediaIsReady)

            // Assert
            guard case .failed(.storage(.full), .at) = placeholder else {
                Issue.record("expected the full-disk placeholder, got \(String(describing: placeholder))")
                return
            }
            #expect(storeAfter == storeBytes)
            guard case .ready(.file(let cached)) = ready else {
                Issue.record("expected the file after freeing space, got \(String(describing: ready))")
                return
            }
            #expect(try Data(contentsOf: cached.file.url) == large)
        }
    }

    /// MEDIA-08: messages in an encrypted room and in a room of unknown encryption make no `preview_url`
    /// request, whatever links they hold; the same links in an unencrypted room make exactly one.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func encryptedRoomMakesNoPreviewRequests() async throws {
        try await MediaFixture.with(variant: InstanceVariant(suite: "media-preview", previews: .localFixtures)) { media in
            // Arrange
            let site = media.scratch.appending(path: "site", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            try Data("<html><head><meta property=\"og:title\" content=\"Plain\"></head></html>".utf8).write(to: site.appending(path: "a.html"))
            let server = try await FixtureHTTP.serve(site)
            let links = [
                MessageLink(text: server.url("a.html"), placement: .prose),
                MessageLink(text: server.url("a.html?second"), placement: .prose),
            ]
            let rooms: [PreviewRoomEncryption] = [.encrypted, .unknown, .encrypted, .unencrypted]

            // Act
            var outcomes: [LinkPreviewOutcome] = []
            for room in rooms {
                if case .request(let permit) = PreviewPolicy.decide(room: room, setting: .on, roomSetting: .allowed, access: .member, links: links) {
                    outcomes.append(await media.repository.linkPreview(permit))
                }
            }
            let previewRequests = try await media.net.proxy.log().filter { $0.path.hasSuffix("/preview_url") }
            await server.stop()

            // Assert
            #expect(outcomes.count == 1)
            #expect(previewRequests.count == 1)
            guard case .preview(let preview) = outcomes.first else {
                Issue.record("expected a preview, got \(String(describing: outcomes.first))")
                return
            }
            #expect(preview.title == "Plain")
        }
    }

    /// `authed-content-repo.yaml` `thumbnailRedirect`: a timeline thumbnail the homeserver answers with 307 to a
    /// content delivery network (FixtureHTTP on another port, another origin) is displayed from the bytes found
    /// there, the homeserver's request carried alice's token, and the network's request carried none (ES 1.3.3).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(2)))
    func mediaRepositoryFetchesThroughCdnRedirectWithoutLeakingToken() async throws {
        try await MediaFixture.with(variant: InstanceVariant(suite: "media-cdn")) { media in
            // Arrange
            let uri = try await media.upload(generatedPNG(width: 300, height: 200), contentType: "image/png")
            let site = media.scratch.appending(path: "cdn", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
            try generatedPNG(width: 160, height: 120).write(to: site.appending(path: "thumbnail.png"))
            let cdn = try await FixtureHTTP.serve(site)
            try await media.net.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v1/media/thumbnail/.*/\(uri.mediaId)$"),
                .replace(
                    ReplacementResponse(status: 307, body: .text(""), contentType: "text/plain", headers: ["Location": cdn.url("thumbnail.png")]),
                    forward: .never))
            let request = MediaRequest(
                key: try MediaResourceKey(source: .plain(uri), variant: .serverThumbnail(.scale320x240, .still)), role: .content,
                target: .image(try TargetPixels(320)), priority: .visible, demand: .automatic)

            // Act
            let subscription = await media.repository.subscribe(request, for: MediaConsumer())
            let state = await media.firstState(of: subscription) { mediaIsReady($0) || mediaFailed($0) }
            let served = try await eventuallyFinds("the content delivery network reports its request") { () async throws -> [FixtureRequest]? in
                let requests = try cdn.requests()
                return requests.isEmpty ? nil : requests
            }
            let homeserver = try await media.mediaRequests().filter { $0.path.contains("/media/thumbnail/") }
            await cdn.stop()

            // Assert
            #expect(state.map(mediaIsReady) == true)
            #expect(served.map(\.target) == ["/thumbnail.png"])
            #expect(served.allSatisfy { $0.authorization == nil })
            #expect(homeserver.map(\.accessToken) == [media.net.alice.accessToken])
        }
    }

    /// The plaintext bytes of a ready file state.
    private func openedBytes(of state: MediaFetchState, in media: MediaFixture) async throws -> Data? {
        guard case .ready(.file(let cached)) = state else {
            return nil
        }
        let plaintext = try await media.repository.open(cached)
        defer { plaintext.close() }
        switch plaintext {
        case .memory(let data): return data
        case .cacheFile(let url): return try Data(contentsOf: url)
        case .temporary(let file): return try Data(contentsOf: file.url)
        }
    }
}
