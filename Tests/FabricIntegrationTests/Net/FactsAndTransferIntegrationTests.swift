import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricProtocol
import FabricTestDoubles
import FabricTestHarness
import Foundation
import Testing

/// `ServerFactsJob` and the transfer path against tuwunel (`versions.yaml` and `capabilities.yaml` at
/// runtime, `authed-content-repo.yaml` config and transfers); the oracle is the server's own answer read
/// without Fabric code.
struct FactsAndTransferIntegrationTests {
    /// `/versions` through the job equals the server's raw answer, and its v1.11 advertisement selects the
    /// authenticated media endpoints.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func versionsBehavesAgainstTuwunel() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-versions")) { fixture in
            // Arrange
            let raw = try await fixture.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/versions"), as: nil)
                .requiring(status: 200..<300, path: "versions")
            let expected = try raw.document().root.decode([String].self, at: "versions")

            // Act
            let update = await ServerFactsJob(sender: fixture.coordinator).refresh(account: fixture.account, previous: .neverFetched, trace: .random())

            // Assert
            #expect(update.values.versions.map(\.versions) == .known(expected))
            #expect(MediaEndpointGeneration(versions: update.values.versions) == .authenticated)
            #expect(expected.contains("v1.11"))
        }
    }

    /// `/capabilities` through the job decodes the server's default room version and marks it available as
    /// the raw answer does.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func capabilitiesBehavesAgainstTuwunel() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-capabilities")) { fixture in
            // Arrange
            let raw = try await fixture.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/capabilities"), as: fixture.alice)
                .requiring(status: 200..<300, path: "capabilities")
            let versions = try raw.document().root.member("capabilities").member("m.room_versions")
            let expectedDefault = try versions.decode(String.self, at: "default")
            let expectedStability = try versions.member("available").decode(String.self, at: JSONKey(expectedDefault))

            // Act
            let update = await ServerFactsJob(sender: fixture.coordinator).refresh(account: fixture.account, previous: .neverFetched, trace: .random())

            // Assert
            guard case .known(let capabilities) = update.values.capabilities, let roomVersions = capabilities.roomVersions else {
                Issue.record("capabilities are \(update.values.capabilities)")
                return
            }
            #expect(roomVersions.defaultVersion.rawValue == expectedDefault)
            #expect(roomVersions.available.entries[JSONKey(expectedDefault)]?.wireValue == expectedStability)
        }
    }

    /// `/media/config` (authenticated) through the job reports the server's `max_request_size`; the server
    /// without OAuth answers `auth_metadata` with 404, which makes that never-known fact `confirmedAbsent`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func authedContentRepoConfigBehavesAgainstTuwunel() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-mediaconfig", media: .uploadLimit(bytes: 20 * 1_024 * 1_024))) { fixture in
            // Arrange
            let rawMetadata = try await fixture.instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v1/auth_metadata"), as: nil)

            // Act
            let update = await ServerFactsJob(sender: fixture.coordinator).refresh(account: fixture.account, previous: .neverFetched, trace: .random())

            // Assert
            #expect(update.values.mediaConfig.map(\.uploadSize) == .known(20 * 1_024 * 1_024))
            #expect(rawMetadata.status == 404)
            #expect(update.values.authMetadata == .confirmedAbsent)
        }
    }

    /// A media ID created and filled through the transfer path holds exactly the staged bytes (read back from
    /// the server without Fabric code), the download returns them into the destination file, and both
    /// transfers publish a final progress of the full size.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func uploadedMediaIsServedBackByteExactWithProgress() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-transfer")) { fixture in
            // Arrange
            let bytes = Data((0..<300_000).map { UInt8(($0 * 7) % 256) })
            let staged = try RateLimitIntegrationTests.stagedFile(bytes: 0)
            try bytes.write(to: staged.url)
            let file = StagedFile(url: staged.url, byteCount: UInt64(bytes.count))
            let created = try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options()).value.contentUri
            let uploadID = TransferID(owner: "transfer-test", part: .original)
            let downloadID = TransferID(owner: "transfer-test", part: .thumbnail)
            let uploadProgress = fixture.coordinator.progress.progress(of: uploadID)
            let downloadProgress = fixture.coordinator.progress.progress(of: downloadID)
            let destination = FileManager.default.temporaryDirectory.appending(path: "fabric-transfer-\(UUID().uuidString).bin")

            // Act
            let receipt = try await fixture.coordinator.upload(
                UploadRequest(scope: fixture.scope, operation: .toCreated(UploadContentToMXC(serverName: created.server, mediaId: created.mediaId, file: file)), options: fixture.options()),
                progress: uploadID)
            let downloaded = try await fixture.coordinator.download(
                DownloadRequest(scope: fixture.scope, download: MediaLocator(generation: .authenticated).download(created, name: .serverChoice), options: fixture.options(.visible)),
                into: DownloadTarget(destination: destination), progress: downloadID)
            let raw = try await fixture.instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v1/media/download/\(created.server.rawValue)/\(created.mediaId)"), as: fixture.alice)
            let uploadFinal = await Self.last(of: uploadProgress, reaching: Int64(bytes.count))
            let downloadFinal = await Self.last(of: downloadProgress, reaching: Int64(bytes.count))

            // Assert
            #expect(receipt.uri == created)
            #expect(raw.body == bytes)
            #expect(downloaded.byteCount == UInt64(bytes.count))
            #expect((try? Data(contentsOf: destination)) == bytes)
            #expect(uploadFinal == TransferProgress(completedBytes: Int64(bytes.count), totalBytes: .known(Int64(bytes.count))))
            #expect(downloadFinal?.completedBytes == Int64(bytes.count))
        }
    }

    /// A download onto a destination that already holds a file replaces it in place (ES 1.3.8 atomic
    /// rename): the destination holds exactly the server's bytes afterwards and no temporary file is left in
    /// the destination's directory.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func downloadOntoExistingFileReplacesItAndLeavesNoTemporaryFile() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-transfer-replace")) { fixture in
            // Arrange
            let bytes = Data((0..<50_000).map { UInt8(($0 * 13) % 256) })
            let staged = try RateLimitIntegrationTests.stagedFile(bytes: 0)
            try bytes.write(to: staged.url)
            let file = StagedFile(url: staged.url, byteCount: UInt64(bytes.count))
            let created = try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options()).value.contentUri
            _ = try await fixture.coordinator.upload(
                UploadRequest(scope: fixture.scope, operation: .toCreated(UploadContentToMXC(serverName: created.server, mediaId: created.mediaId, file: file)), options: fixture.options()),
                progress: TransferID(owner: "replace-test", part: .original))
            let directory = FileManager.default.temporaryDirectory.appending(path: "fabric-replace-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = directory.appending(path: "media.bin")
            try Data("stale earlier content".utf8).write(to: destination)

            // Act
            let downloaded = try await fixture.coordinator.download(
                DownloadRequest(scope: fixture.scope, download: MediaLocator(generation: .authenticated).download(created, name: .serverChoice), options: fixture.options(.visible)),
                into: DownloadTarget(destination: destination), progress: TransferID(owner: "replace-test", part: .thumbnail))
            let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))

            // Assert
            #expect(downloaded.byteCount == UInt64(bytes.count))
            #expect((try? Data(contentsOf: destination)) == bytes)
            #expect(contents == ["media.bin"])
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A `/sync` body above 4 MiB is collected in `staging/spill/sync.json` of the account (backbone 2.1, DC 6.3
    /// step 3): the answer's body reads from that file byte for byte as the server's proxy sent it, and no
    /// partial file is left behind; a small body stays in memory.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(1)))
    func largeSyncBodySpillsToTheAccountSpillFile() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "fabric-spill-\(UUID().uuidString)", directoryHint: .isDirectory)
        try await NetFixture.with(variant: InstanceVariant(suite: "net-spill"), spill: .accounts(FabricPaths(root: root))) { fixture in
            // Arrange
            let padding = String(repeating: "y", count: 5 * 1_024 * 1_024)
            let small = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }
            try await fixture.proxy.addRule(
                ProxyMatch(path: "^/_matrix/client/v3/sync$"),
                .replace(ReplacementResponse(status: 200, body: .json(["next_batch": "s-large", "fabric_padding": .string(padding)])), forward: .after),
                times: 1)
            let files = FabricPaths(root: root).account(fixture.account)

            // Act
            let large = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.send(Sync(serverTimeout: .zero, profile: .computed(attempt: 0)), scope: fixture.scope, options: fixture.options())
            }

            // Assert
            guard case .success(let smallAnswer) = small, case .success(let largeAnswer) = large else {
                Issue.record("a sync failed: \(String(describing: small.networkFailure)) \(String(describing: large.networkFailure))")
                return
            }
            guard case .memory = smallAnswer.value.body, case .source(let source) = largeAnswer.value.body else {
                Issue.record("bodies were not collected where expected")
                return
            }
            let spilled = try Data(contentsOf: files.spillFile(.sync))
            #expect(source.byteCount == spilled.count)
            #expect(spilled.count > 5 * 1_024 * 1_024)
            #expect(String(decoding: spilled, as: UTF8.self).contains(#""next_batch":"s-large""#))
            #expect(!FileManager.default.fileExists(atPath: files.partialSpillFile(.sync).path(percentEncoded: false)))
        }
        try? FileManager.default.removeItem(at: root)
    }

    /// The first progress value that reaches `total`.
    static func last(of stream: AsyncStream<TransferProgress>, reaching total: Int64) async -> TransferProgress? {
        for await progress in stream where progress.completedBytes >= total {
            return progress
        }
        return nil
    }
}
