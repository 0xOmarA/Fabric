import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The own profile photo's staged picture through the composed window (EI 1.34, CR-W5-18; R163): Settings' `setPhoto`
/// copies the picture into the account's `staging/profile-photo/` folder before its `edge.profilePhoto` intent, and the
/// copy goes when the intent ends, never while the intent can still run. A run whose task is cancelled leaves the
/// intent in the owner, so the picture stays for its upload; an intent that failed is removed with its picture.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfilePhotoStagingCompositionTests {
    /// The photo is queued in `.serial(.profile)` behind the user's earlier display name, whose answer the server has not
    /// sent yet, when the view's task is cancelled: the run answers cancelled, yet the intent stays and so does its staged
    /// picture. Once the name is answered the photo goes out by itself, `avatar_url` is set, and only then is the picture
    /// deleted. (The profile's lane holds only profile edits: before, the photo waited in the account-security lane, and
    /// this test queued it behind a device removal waiting for its password.) The picture is removed a step after the
    /// intent's end is committed, so the test waits for that, failing at rest if it stays.
    @Test func photoCancelledWhileQueuedKeepsItsPictureUntilTheIntentEnds() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let parts = try PhotoParts(open)
        let transport = open.scene.transport
        AccountPolicyCompositionTests.answerLegacyFacts(transport, capabilities: "{}")
        transport.hold(.put, Self.namePath)
        transport.answer(.post, "/_matrix/media/v1/create", status: 200, body: Self.created)
        transport.answer(.put, pathPrefix: "/_matrix/media/v3/upload/", status: 200, body: Self.created)
        transport.answer(.put, Self.avatarPath, status: 200, body: "{}")
        let profile = parts.profile
        let headRun = Task { await profile.setDisplayName("Ada") }
        await open.scene.settle { transport.count(.put, Self.namePath) == 1 }
        let picture = try Self.picture()

        // Act
        let photoRun = Task { await profile.setPhoto(picture) }
        _ = await CommitWait.until(feed: parts.feed) { () async -> Bool? in
            await AccountDepartureCompositionTests.liveIntents(of: ProfilePhotoKind.id, in: parts.readers) > 0 ? true : nil
        }
        photoRun.cancel()
        let cancelled = await photoRun.value
        let stagedWhileQueued = parts.staging.names()
        let uploadsWhileQueued = transport.paths(.put, prefix: "/_matrix/media/v3/upload/").count
        transport.answerOnce(.put, Self.namePath, status: 200, body: "{}")
        let headEnd = await headRun.value
        _ = await CommitWait.until(feed: parts.feed) { () async -> Bool? in
            await AccountDepartureCompositionTests.liveIntents(of: ProfilePhotoKind.id, in: parts.readers) == 0 ? true : nil
        }
        let avatarWrites = transport.requests(.put, Self.avatarPath).compactMap(\.json)
        await open.scene.settle { parts.staging.names().isEmpty }
        let stagedAfterwards = parts.staging.names()
        await open.close()

        // Assert
        #expect(cancelled == .failed(.cancelled))
        #expect(stagedWhileQueued.count == 1)
        #expect(uploadsWhileQueued == 0, "the photo did not wait for the earlier name")
        #expect(headEnd == .done)
        #expect(avatarWrites == [["avatar_url": "mxc://fabric.test/photo1"]])
        #expect(stagedAfterwards.isEmpty)
    }

    /// The server refuses the upload as too large: the intent fails, the owner run removes it, and its staged picture is
    /// deleted with it, so nothing is left in the folder.
    @Test func photoWhoseUploadIsRefusedLeavesNoStagedPicture() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let parts = try PhotoParts(open)
        let transport = open.scene.transport
        AccountPolicyCompositionTests.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.post, "/_matrix/media/v1/create", status: 200, body: Self.created)
        transport.answer(.put, pathPrefix: "/_matrix/media/v3/upload/", status: 413, body: #"{"errcode":"M_TOO_LARGE","error":"Too large"}"#)
        let picture = try Self.picture()

        // Act
        let outcome = await parts.profile.setPhoto(picture)
        let staged = parts.staging.names()
        let live = await AccountDepartureCompositionTests.liveIntents(of: ProfilePhotoKind.id, in: parts.readers)
        let avatarWrites = transport.count(.put, Self.avatarPath)
        await open.close()

        // Assert
        #expect(outcome == .tooLarge)
        #expect(staged.isEmpty)
        #expect(live == 0)
        #expect(avatarWrites == 0)
    }

    /// A logout's wipe retires the account directory while Settings awaits its reads, before `setPhoto` stages the picture
    /// (EI 1.11): the photo fails before any intent, nothing is uploaded, and neither the account directory nor its
    /// `staging/profile-photo/` comes back with the user's picture in it, so the other process's wipe lease never meets a
    /// directory without its store (backbone 3.1, CR-W13-71). The test puts the directory back before the window closes.
    @Test func photoStagedAfterTheWipeRetiredTheAccountDirectoryFailsAndCreatesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let parts = try PhotoParts(open)
        let transport = open.scene.transport
        AccountPolicyCompositionTests.answerLegacyFacts(transport, capabilities: "{}")
        transport.answer(.post, "/_matrix/media/v1/create", status: 200, body: Self.created)
        transport.answer(.put, pathPrefix: "/_matrix/media/v3/upload/", status: 200, body: Self.created)
        transport.answer(.put, Self.avatarPath, status: 200, body: "{}")
        let picture = try Self.picture()
        let directory = parts.staging.folder.accountDirectory
        let tombstone = directory.deletingLastPathComponent().appending(path: ".wipe-" + directory.lastPathComponent, directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: directory, to: tombstone)

        // Act
        let outcome = await parts.profile.setPhoto(picture)
        let recreated = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: tombstone, to: directory)
        let live = await AccountDepartureCompositionTests.liveIntents(of: ProfilePhotoKind.id, in: parts.readers)
        let uploads = transport.count(.put, Self.avatarPath)
        await open.close()

        // Assert
        #expect(outcome == .failed(.internalFault))
        #expect(!recreated)
        #expect(live == 0)
        #expect(uploads == 0)
        #expect(parts.staging.names().isEmpty)
    }

    /// The server's answer to the media ID creation and the upload.
    static let created = #"{"content_uri":"mxc://fabric.test/photo1"}"#

    /// The account's own `avatar_url`.
    static let avatarPath = AccountPolicyCompositionTests.profilePath + "/avatar_url"
    /// Where the display name is written.
    static let namePath = AccountPolicyCompositionTests.profilePath + "/displayname"

    /// An 8 × 8 BMP in the test's scratch folder, as a user picks it.
    nonisolated static func picture() throws -> URL {
        let side = 8
        let rowBytes = side * 3
        var file: [UInt8] = Array("BM".utf8)
        for value in [UInt32(54 + rowBytes * side), 0, 54, 40, UInt32(side), UInt32(side)] {
            file += little(value)
        }
        file += [1, 0, 24, 0]
        for value in [UInt32(0), UInt32(rowBytes * side), 2_835, 2_835, 0, 0] {
            file += little(value)
        }
        for index in 0..<(rowBytes * side) {
            file.append(UInt8(truncatingIfNeeded: index &* 37))
        }
        let url = try TestScratch.newFolder(named: "picked").appending(path: "picked.bmp")
        try Data(file).write(to: url)
        return url
    }

    /// `value` as four little-endian bytes.
    nonisolated static func little(_ value: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)]
    }
}

/// The photo's parts over a launched window: Settings' profile backend as `AccountSettings.profile` composes it, without
/// the background refresh, the owner's runner and the account's staging folder.
@MainActor
struct PhotoParts {
    /// The own profile backend.
    let profile: ProfileSettings
    /// The production runner over the account's owner.
    let operations: OwnerOperations
    /// The account's `staging/profile-photo/` folder.
    let staging: ProfilePhotoStaging
    /// The account's readers.
    let readers: ReaderPool
    /// The account's feed.
    let feed: ChangeFeed

    /// The parts of `open`'s shown account.
    init(_ open: OpenWindow) throws {
        let process = try #require(open.composition.process)
        let surface = open.session.surface
        let staging = process.environment.paths.account(surface.key).stagingFolder
        profile = ProfileSettings.composed(
            owner: surface.owner, readers: surface.readers, feed: surface.feed, sender: process.environment.network.sender, account: surface.key,
            access: .member, user: surface.account.userId, homeserver: surface.account.homeserver, staging: staging, zone: { TimeZone.gmt },
            opener: RecordedPages())
        operations = OwnerOperations(
            owner: surface.owner, readers: surface.readers, feed: surface.feed,
            context: UIAContext(homeserver: surface.account.homeserver, user: .user(surface.account.userId.rawValue)), opener: RecordedPages())
        self.staging = ProfilePhotoStaging(staging: staging)
        readers = surface.readers
        feed = surface.feed
    }
}

/// A sheet that waits until the test answers it, then cancels: the intent it was asked for holds its lane until then.
final class HeldSheet: UIAResponder {
    /// Yields once when the sheet is first asked.
    private let asks: AsyncStream<Void>
    /// The continuation of `asks`.
    private let ask: AsyncStream<Void>.Continuation
    /// Yields when the test answers.
    private let answers: AsyncStream<Void>
    /// The continuation of `answers`.
    private let answering: AsyncStream<Void>.Continuation

    /// A sheet not yet asked.
    init() {
        (asks, ask) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        (answers, answering) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// Returns once the sheet was asked.
    func asked() async {
        for await _ in asks {
            return
        }
    }

    /// The user cancels the sheet.
    func answer() {
        answering.yield()
    }

    /// Waits for the test's answer, then cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        ask.yield()
        for await _ in answers {
            break
        }
        return .cancel
    }
}
