import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// Media sends against tuwunel through the fault proxy, with nio downloading and decrypting what Fabric uploaded
/// (DC 12.5, ES 1.5.7; C33, C91, C94, attack R2-NOTIFICATIONS-17): uploads are steps of the item in the room's
/// queue, the staged ciphertext goes up as-is for an encrypted room and decrypted into a temporary file for one
/// confirmed unencrypted, and no plaintext copy ever lands under the account directory.
@Suite(.scratchDirectory)
struct MediaSendTests {
    /// C33: a photo, then a text; the photo's upload is held by the proxy and the process killed while it is in
    /// flight; after the restart the photo lands exactly once, before the text, and the server serves its bytes.
    ///
    /// The proxy swallows the first upload without forwarding it (a black hole, so its bytes never reach the server),
    /// and the owner is killed once the proxy counts it swallowed: a count only that request moves, whatever the join
    /// sync's abandoned long poll does. The proxy's count has no end of its own, so the wait for it also reads the
    /// photo's send for a stop (`SendOwner.until(_:sending:_:reached:)`): an upload that fails or backs off before it
    /// reaches the proxy fails the test at once. Both owners run without sync, so a wait for a phase fails at once when
    /// the work goes idle first; the proxy runs on its virtual clock, so no long poll of the join sync ends on this
    /// Mac's time.
    @Test
    func throttledUploadKilledHalfwayLandsOnceBeforeFollowingText() async throws {
        try await EngineFixture.with(proxyClock: .virtual) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Photo")
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.awaitJoin(room)
            let photo = MediaCases.file(size: 600_000, marker: "C33-PHOTO")
            let staged = try MediaCases.stage(photo, mimeType: "image/png", into: first.staging, scratch: scratch)
            let photoSend = try MediaCases.send(staged, msgtype: "m.image", name: "photo.png", in: room)
            let text = try SendRoomEventCommand.text("after the photo", in: room)
            _ = try await fixture.net.proxy.addRule(
                ProxyMatch(method: .put, path: "^/_matrix/media/v3/upload/"), .blackHole, times: 1)

            // Act
            let proxy = fixture.net.proxy
            let swallowed = try await first.running(sync: .off) { _ in
                try await first.submit(photoSend)
                try await first.submit(text)
                return try await first.until("the photo's upload is swallowed", sending: photoSend.transaction) {
                    try await proxy.awaitPending(.blackHoles, .atLeast(1))
                } reached: {
                    let pending = try await proxy.pending()
                    return pending.blackHoles >= 1 ? pending : nil
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running(sync: .off) { _ in
                try await second.waitForSent(text.transaction, "the text is recorded")
            }
            await second.release()
            let history = try await fixture.sent("m.room.message", in: room)
            let served = try await fixture.download(try MxcUri(Self.string("url", of: history.first?.content) ?? ""))

            // Assert
            #expect(swallowed.blackHoles == 1)
            #expect(history.map(\.body) == ["photo.png", "after the photo"])
            #expect(history.map(\.transaction) == [photoSend.transaction.rawValue, text.transaction.rawValue])
            #expect(served == photo)
        }
    }

    /// C91 (scaled: 2 MB, one dropped response, a kill during the upload): an encrypted video is killed while its
    /// upload's response is lost; the next owner repeats the upload to the same media ID (the server keeps the first
    /// copy) and sends the event exactly once; nio decrypts the event and the file. The proxy forwards the first upload
    /// and holds its answer, and the owner is killed once the hold is there: the upload went up exactly twice. The wait
    /// for the hold has no end of its own, and sync runs, so it also reads the video's send for a stop
    /// (`SendOwner.until(_:sending:_:reached:)`): an upload that fails or backs off before the proxy holds it fails the
    /// test at once. The next owner runs without sync, so its wait for the send fails at once when the work goes idle
    /// first.
    @Test
    func killDuringEncryptedVideoUploadSendsExactlyOnce() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.mediaPeer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let first = try await SendOwner.acquire(fixture, setup: setup)
            try await first.settle(prefix: "e2ee.uploadKeys")
            try await first.awaitJoin(room)
            let video = MediaCases.file(size: 2_000_000, marker: "C91-VIDEO")
            let staged = try MediaCases.stage(video, mimeType: "video/mp4", into: first.staging, scratch: scratch)
            let send = try MediaCases.send(staged, msgtype: "m.video", name: "clip.mp4", in: room)
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "^/_matrix/media/v3/upload/"), .hold(name: "upload", until: .release), times: 1)

            // Act
            let proxy = fixture.net.proxy
            try await first.running { _ in
                try await first.submit(send)
                try await first.until("the video's upload is held", sending: send.transaction) {
                    try await proxy.awaitPending(.holdsNamed("upload"), .atLeast(1))
                } reached: {
                    let pending = try await proxy.pending()
                    return pending.holds.contains("upload") ? pending : nil
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running(sync: .off) { _ in
                try await second.waitForSent(send.transaction, "the video is recorded")
            }
            await second.release()
            let events = try await fixture.sent("m.room.encrypted", in: room)
            try await bob.syncOnce()
            let video_ = try #require(try await bob.contents(in: room).first { Self.string("msgtype", of: $0) == "m.video" })
            let file = Self.member("file", of: video_)
            let fetched = try await bob.fetch(Self.string("url", of: file) ?? "", file: file)
            let uploads = try await fixture.net.proxy.log().filter { $0.path.hasPrefix("/_matrix/media/v3/upload/") }.map(\.path)
            await bob.stop()

            // Assert
            #expect(events.count == 1)
            #expect(Set(uploads).count == 1)
            #expect(uploads.count == 2)
            #expect(Self.string("url", of: video_) == nil)
            #expect(fetched == MediaCases.digest(video))
        }
    }

    /// C91: a file larger than the server's `m.upload.size` is refused before any byte moves: no media is created and
    /// nothing is uploaded, and the item shows the limit. The engine runs without sync, so the read of the item's first
    /// terminal phase fails at once if the work goes idle before one is committed.
    @Test
    func fileAboveUploadLimitFailsBeforeAnyTransfer() async throws {
        try await EngineFixture.with(configuration: ServerConfiguration(media: .uploadLimit(bytes: 10_485_760))) { fixture in
            // Arrange
            let room = try await fixture.createRoom(name: "Limit")
            let limit = try await fixture.mediaConfigLimit()
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, uploadLimit: .bytes(limit), temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.awaitJoin(room)
            let staged = try MediaCases.stage(MediaCases.file(size: Int(limit) + 1, marker: "C91-BIG"), mimeType: "application/zip", into: owner.staging, scratch: scratch)
            let send = try MediaCases.send(staged, msgtype: "m.file", name: "big.zip", in: room)
            try await fixture.net.proxy.resetCounters()

            // Act
            let phase = try await owner.running(sync: .off) { _ in
                try await owner.submit(send)
                return try await owner.terminalPhase(send.transaction, "the file reaches a terminal phase")
            }
            await owner.release()
            let media = try await fixture.net.proxy.log().filter { $0.path.hasPrefix("/_matrix/media/") || $0.path.contains("/send/") }

            // Assert
            #expect(phase == .blocked(.fileTooLarge(limit: limit)))
            #expect(media.isEmpty)
        }
    }

    /// C94: the image is staged while the room is still unencrypted and queued while Fabric is offline; encryption
    /// turns on before the send runs, so its one decision encrypts both the upload and the event: the proxy sees only
    /// `m.room.encrypted`, the server holds the staged ciphertext, and nio decrypts the image. The engines run with sync
    /// off: once the server holds the encryption event, one sync pass (`SendRun.syncPass(_:)`) brings it, so a store
    /// that never shows the room encrypted fails that wait at idle, and the send's wait fails at idle or at its stops.
    @Test
    func imageSentWhileEncryptionTurnsOnMidPreparationIsEncrypted() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.mediaPeer("bob")
            let room = try await fixture.createRoom(name: "Turns on", invite: [bob.account.userID])
            try await bob.join(room)
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let image = MediaCases.file(size: 200_000, marker: "C94-IMAGE")
            let staged = try MediaCases.stage(image, mimeType: "image/jpeg", into: owner.staging, scratch: scratch)
            let send = try MediaCases.send(staged, msgtype: "m.image", name: "turns-on.jpg", in: room)
            setup.conditions.set(.unsatisfied)

            // Act
            try await owner.running(sync: .off) { run in
                try await owner.submit(send)
                try await fixture.sendState("m.room.encryption", content: ["algorithm": "m.megolm.v1.aes-sha2"], to: room)
                try await run.syncPass("sync brings the room's encryption")
                let me = fixture.alice
                _ = try await owner.untilCommitted("the store sees the room encrypted") { snapshot throws(StoreFailure) -> Bool? in
                    guard case .encrypted = try RoomFacts(account: me).encryption(of: room, in: snapshot) else {
                        return nil
                    }
                    return true
                }
                setup.conditions.set(.satisfied)
                try await owner.waitForSent(send.transaction, "the image is recorded")
            }
            await owner.release()
            let puts = try await fixture.net.proxy.log().filter { $0.method == "PUT" && $0.path.contains("/send/") }.map(\.path)
            try await bob.syncOnce()
            let content = try #require(try await bob.contents(in: room).first { Self.string("msgtype", of: $0) == "m.image" })
            let file = Self.member("file", of: content)
            let served = try await fixture.download(try MxcUri(Self.string("url", of: file) ?? ""))
            let fetched = try await bob.fetch(Self.string("url", of: file) ?? "", file: file)
            let stagedBytes = try Data(contentsOf: staged.url(in: owner.staging))
            await bob.stop()

            // Assert
            #expect(!puts.isEmpty)
            #expect(puts.allSatisfy { $0.contains("/send/m.room.encrypted/") })
            #expect(served == stagedBytes)
            #expect(fetched == MediaCases.digest(image))
        }
    }

    /// Attack R2-NOTIFICATIONS-17: a file with a marker pattern is sent into a room confirmed unencrypted and into an
    /// encrypted one; no file under the account directory ever contains the marker, nio downloads the plain one
    /// byte-identical and decrypts the encrypted one to the original. The account directory is searched before the
    /// sends, at every read of the waits for their terminal phases, and after them.
    @Test
    func stagedMediaIsNeverPlaintextOnDisk() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.mediaPeer("bob")
            let plainRoom = try await fixture.createRoom(name: "Plain", invite: [bob.account.userID])
            try await bob.join(plainRoom)
            let secretRoom = try await fixture.sharedRoom(with: bob, encrypted: true)
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(plainRoom, secretRoom)
            let marker = "R2N17-MARKER-NEVER-ON-DISK"
            let original = MediaCases.file(size: 500_000, marker: marker)
            let account = fixture.store.paths.directory
            let plainSend = try MediaCases.send(
                try MediaCases.stage(original, mimeType: "application/pdf", into: owner.staging, scratch: scratch), msgtype: "m.file", name: "a.pdf",
                in: plainRoom)
            let secretSend = try MediaCases.send(
                try MediaCases.stage(original, mimeType: "application/pdf", into: owner.staging, scratch: scratch), msgtype: "m.file", name: "b.pdf",
                in: secretRoom)

            // Act
            let sightings = MarkerSightings(marker: marker, under: account)
            let seenOnDisk = try await owner.running { _ in
                try await owner.submit(plainSend)
                try await owner.submit(secretSend)
                sightings.look()
                for send in [plainSend, secretSend] {
                    try await owner.waitForArrival(send.transaction, "\(send.transaction) is recorded") { phase in
                        sightings.look()
                        return isSent(phase) || phase == nil
                    }
                }
                sightings.look()
                return sightings.seen
            }
            await owner.release()
            try await bob.syncOnce()
            let plainContent = try #require(try await bob.contents(in: plainRoom).first { Self.string("body", of: $0) == "a.pdf" })
            let secretContent = try #require(try await bob.contents(in: secretRoom).first { Self.string("body", of: $0) == "b.pdf" })
            let plainFetched = try await bob.fetch(Self.string("url", of: plainContent) ?? "", file: nil)
            let secretFile = Self.member("file", of: secretContent)
            let secretFetched = try await bob.fetch(Self.string("url", of: secretFile) ?? "", file: secretFile)
            await bob.stop()

            // Assert
            #expect(seenOnDisk == false)
            #expect(MediaCases.contains(marker, under: account) == false)
            #expect(plainFetched == MediaCases.digest(original))
            #expect(Self.member("file", of: plainContent) == nil)
            #expect(secretFetched == MediaCases.digest(original))
            #expect(Self.string("url", of: secretContent) == nil)
        }
    }

    /// One member of an object value.
    private static func member(_ key: JSONKey, of value: JSONValue?) -> JSONValue? {
        guard case .some(.object(let object)) = value else {
            return nil
        }
        return object[key]
    }

    /// One string member of an object value.
    private static func string(_ key: JSONKey, of value: JSONValue?) -> String? {
        guard case .some(.string(let text)) = member(key, of: value) else {
            return nil
        }
        return text
    }
}

/// Whether a marker was ever found in a file under a folder, searched each time `look()` is called (from a commit
/// wait's read, so its state is shared behind a lock).
private final class MarkerSightings: Sendable {
    /// The marker.
    private let marker: String
    /// The folder searched.
    private let folder: URL
    /// Whether a search found it.
    private let found = Mutex(false)

    /// Sightings of `marker` under `folder`.
    init(marker: String, under folder: URL) {
        self.marker = marker
        self.folder = folder
    }

    /// Searches the folder now.
    func look() {
        if MediaCases.contains(marker, under: folder) {
            found.withLock { $0 = true }
        }
    }

    /// Whether any search found the marker.
    var seen: Bool {
        found.withLock { $0 }
    }
}

/// The server's media configuration, and a fixture over a server variant.
extension EngineFixture {
    /// `m.upload.size` as the server states it.
    func mediaConfigLimit() async throws -> Int64 {
        let response = try await net.server.request(RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/config"), as: net.alice)
            .requiring(status: 200..<300, path: "media/config")
        return try response.document().root.decode(Int64.self, at: "m.upload.size")
    }

    /// Runs `body` against a server of `configuration` and a fresh store, as `with` does for the plain server.
    static func with(configuration: ServerConfiguration, body: @Sendable (EngineFixture) async throws -> Void) async throws {
        try await NetFixture.with(configuration: configuration) { net in
            let root = try TestScratch.folder().appending(path: "fabric-root", directoryHint: .isDirectory)
            let store = StoreLocation(root: FabricPaths(root: root), account: net.account)
            let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
            _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
            try await body(EngineFixture(net: net, store: store, modules: modules, keys: TestSealingKey()))
        }
    }
}
