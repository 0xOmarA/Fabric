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
import Testing

/// Media sends against tuwunel through the fault proxy, with nio downloading and decrypting what Fabric uploaded
/// (DC 12.5, ES 1.5.7; C33, C91, C94, attack R2-NOTIFICATIONS-17): uploads are steps of the item in the room's
/// queue, the staged ciphertext goes up as-is for an encrypted room and decrypted into a temporary file for one
/// confirmed unencrypted, and no plaintext copy ever lands under the account directory.
@Suite(.scratchDirectory)
struct MediaSendTests {
    /// C33: a photo, then a text; the photo's upload is held by the proxy and the process killed while it is in
    /// flight; after the restart the photo lands exactly once, before the text, and the server serves its bytes.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func throttledUploadKilledHalfwayLandsOnceBeforeFollowingText() async throws {
        try await EngineFixture.with(suite: "w71-c33") { fixture in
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
                ProxyMatch(method: .put, path: "^/_matrix/media/v3/upload/"), .delay(.seconds(5), at: .request), times: 1)

            // Act
            try await first.running { _ in
                try await first.submit(photoSend)
                try await first.submit(text)
                try await eventually("the upload is in flight", timeout: .seconds(30)) {
                    try await fixture.net.proxy.log().contains { $0.path.hasPrefix("/_matrix/media/v3/upload/") && $0.progress == .inFlight }
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForPhase(text.transaction, "the text is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
            }
            await second.release()
            let history = try await fixture.sent("m.room.message", in: room)
            let served = try await fixture.download(try MxcUri(Self.string("url", of: history.first?.content) ?? ""))

            // Assert
            #expect(history.map(\.body) == ["photo.png", "after the photo"])
            #expect(history.map(\.transaction) == [photoSend.transaction.rawValue, text.transaction.rawValue])
            #expect(served == photo)
        }
    }

    /// C91 (scaled: 2 MB, one dropped response, a kill during the upload): an encrypted video is killed while its
    /// upload's response is lost; the next owner repeats the upload to the same media ID (the server keeps the first
    /// copy) and sends the event exactly once; nio decrypts the event and the file.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func killDuringEncryptedVideoUploadSendsExactlyOnce() async throws {
        try await EngineFixture.with(suite: "w71-c91") { fixture in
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
            _ = try await fixture.net.proxy.addRule(ProxyMatch(method: .put, path: "^/_matrix/media/v3/upload/"), .dropAfterForward, times: 1)

            // Act
            try await first.running { _ in
                try await first.submit(send)
                try await eventually("the upload's response is lost", timeout: .seconds(60)) {
                    try await fixture.net.proxy.log().contains { $0.path.hasPrefix("/_matrix/media/v3/upload/") && $0.progress == .finished }
                }
            }
            await first.release()
            let second = try await SendOwner.acquire(fixture, setup: setup)
            try await second.running { _ in
                try await second.waitForPhase(send.transaction, "the video is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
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
            #expect(uploads.count >= 2)
            #expect(Self.string("url", of: video_) == nil)
            #expect(fetched == MediaCases.digest(video))
        }
    }

    /// C91: a file larger than the server's `m.upload.size` is refused before any byte moves: no media is created and
    /// nothing is uploaded, and the item shows the limit.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func fileAboveUploadLimitFailsBeforeAnyTransfer() async throws {
        try await EngineFixture.with(variant: InstanceVariant(suite: "w71-limit", media: .uploadLimit(bytes: 10_485_760))) { fixture in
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
            let phase = try await owner.running { _ in
                try await owner.submit(send)
                return try await eventuallyFinds("the file is refused", timeout: .seconds(30)) { () async throws -> OutgoingPhase? in
                    guard case .some(.blocked(let block)) = try await owner.phase(send.transaction) else {
                        return nil
                    }
                    return .blocked(block)
                }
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
    /// `m.room.encrypted`, the server holds the staged ciphertext, and nio decrypts the image.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func imageSentWhileEncryptionTurnsOnMidPreparationIsEncrypted() async throws {
        try await EngineFixture.with(suite: "w71-c94") { fixture in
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
            try await owner.running { _ in
                try await owner.submit(send)
                try await fixture.sendState("m.room.encryption", content: ["algorithm": "m.megolm.v1.aes-sha2"], to: room)
                try await eventually("the store sees the room encrypted", timeout: .seconds(60)) {
                    let encryption = try await owner.read { snapshot throws(StoreFailure) in try RoomFacts(account: fixture.alice).encryption(of: room, in: snapshot) }
                    if case .encrypted = encryption {
                        return true
                    }
                    return false
                }
                setup.conditions.set(.satisfied)
                try await owner.waitForPhase(send.transaction, "the image is recorded", timeout: .seconds(90)) { isSent($0) || $0 == nil }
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
    /// byte-identical and decrypts the encrypted one to the original.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(6)))
    func stagedMediaIsNeverPlaintextOnDisk() async throws {
        try await EngineFixture.with(suite: "w71-plain") { fixture in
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
            let seenOnDisk = try await owner.running { _ in
                try await owner.submit(plainSend)
                try await owner.submit(secretSend)
                var seen = MediaCases.contains(marker, under: account)
                for send in [plainSend, secretSend] {
                    try await eventually("\(send.transaction) is recorded", timeout: .seconds(90)) {
                        if MediaCases.contains(marker, under: account) {
                            seen = true
                        }
                        let phase = try await owner.phase(send.transaction)
                        return isSent(phase) || phase == nil
                    }
                }
                return seen || MediaCases.contains(marker, under: account)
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

/// The server's media configuration, and a fixture over a server variant.
extension EngineFixture {
    /// `m.upload.size` as the server states it.
    func mediaConfigLimit() async throws -> Int64 {
        let response = try await net.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/config"), as: net.alice)
            .requiring(status: 200..<300, path: "media/config")
        return try response.document().root.decode(Int64.self, at: "m.upload.size")
    }

    /// Runs `body` against a fresh server of `variant` and a fresh store, as `with(suite:)` does for the plain server,
    /// in a test that holds the engine gate (its `engineGate` trait).
    static func with(variant: InstanceVariant, body: @Sendable (EngineFixture) async throws -> Void) async throws {
        try EngineTestGate.require(.shared)
        try await NetFixture.with(variant: variant) { net in
            let root = try TestScratch.folder().appending(path: "fabric-root", directoryHint: .isDirectory)
            let store = StoreLocation(root: FabricPaths(root: root), account: net.account)
            let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
            _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
            try await body(EngineFixture(net: net, store: store, modules: modules, keys: TestSealingKey()))
        }
    }
}
