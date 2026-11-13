import FabricAPI
import FabricCore
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Cancel Upload through the production composition (DC 12.5, 12.7; row C1): a file goes up through the account's real
/// send path and FabricNet's coordinator to a `MemoryHomeserver` whose content repository stores a file only once its
/// whole body arrived, the body reaching the server only as the test moves it, and the user's cancel is the command the
/// window submits. Each test holds the transfer at one moment, cancels there, and reads what the server received and
/// stored, what it was sent besides, and what the item's row became.
///
/// | Moment of the cancel | The server keeps | The row |
/// |---|---|---|
/// | before the first body byte | an empty reserved media ID, nothing stored | gone |
/// | mid-body | the same: the body was cut and never arrived | gone |
/// | after the last byte, before the answer | the file (stored, answer held) | `withdrawn(possiblyFile)` |
/// | after the answer, before the event (encrypted room, key shares held) | the ciphertext, whose key no request carried | `withdrawn(file)` |
///
/// In none of them does the room get an event. Without the engine's stop of a running step whose row left the store, the
/// body is never cut: the upload runs on, and a test that moves the rest of the body finds the file stored. Nothing
/// waits on time: every wait is for the launch's tracked tasks to rest.
@Suite(.scratchDirectory)
struct UploadCancelRuntimeTests {
    /// The file: 64 KiB, so a move of half of it is mid-body.
    static let file = Data((0..<65_536).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })

    /// The user cancels after the upload's request reached the server but before any body byte did: the request is
    /// closed with nothing of the body sent, the server stores nothing (it keeps only the media ID `create` reserved,
    /// empty), the room gets no event and the item's row is gone. Moving the rest of the body afterwards sends nothing.
    @Test func cancelBeforeTheFirstByteLeavesNothingStored() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: false)
        let send = try await launch.sendFile(Self.file, name: "report.pdf")
        await launch.settle()
        let flowingBeforeTheCancel = launch.server.bodies

        // Act
        try await launch.cancel(send.transaction)
        await launch.settle()
        launch.server.flowBody(.rest, of: MediaRepository.reservedUploads)
        await launch.settle()
        let bodies = launch.server.bodies
        let stored = launch.media.stored
        let reserved = launch.media.reserved
        let roomSends = launch.server.count(matching: UploadLaunch.roomSends)
        let phase = try await launch.phase(of: send.transaction)
        await launch.quit()

        // Assert
        #expect(flowingBeforeTheCancel.map(\.end) == [.flowing])
        #expect(bodies.map(\.end) == [.cut])
        #expect(bodies.map(\.received) == [0])
        #expect(stored.isEmpty)
        #expect(reserved.count == 1)
        #expect(roomSends == 0)
        #expect(phase == nil)
    }

    /// The user cancels with half the body on the server: the request is closed there, the server never receives it
    /// and stores nothing, and no byte more goes out; the room gets no event and the row is gone. The plaintext the
    /// upload into this unencrypted room streamed from is deleted with the request.
    @Test func cancelMidBodyCutsTheUploadAndStoresNothing() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: false)
        let send = try await launch.sendFile(Self.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.bytes(Int64(Self.file.count / 2)), of: MediaRepository.reservedUploads)
        await launch.settle()
        let plaintextWhileUploading = launch.plaintextFiles().count

        // Act
        try await launch.cancel(send.transaction)
        await launch.settle()
        launch.server.flowBody(.rest, of: MediaRepository.reservedUploads)
        await launch.settle()
        let bodies = launch.server.bodies
        let stored = launch.media.stored
        let roomSends = launch.server.count(matching: UploadLaunch.roomSends)
        let phase = try await launch.phase(of: send.transaction)
        let plaintextAfterTheCancel = launch.plaintextFiles().count
        await launch.quit()

        // Assert
        #expect(plaintextWhileUploading == 1)
        #expect(plaintextAfterTheCancel == 0)
        #expect(bodies.map(\.end) == [.cut])
        #expect(bodies.map(\.received) == [Int64(Self.file.count / 2)])
        #expect(stored.isEmpty)
        #expect(roomSends == 0)
        #expect(phase == nil)
    }

    /// The whole body reached the server, which stored the file and has not answered yet: the cancel closes the
    /// request, the room gets no event, and since the server may keep the file (here it does), the row stays as the
    /// window's notice that the file may already have been uploaded, readable, as the room is not encrypted.
    @Test func cancelAfterTheLastByteBeforeTheAnswerSaysTheFileMayBeOnTheServer() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: false)
        launch.media.holdAnswers()
        let send = try await launch.sendFile(Self.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.rest, of: MediaRepository.reservedUploads)
        await launch.settle()
        let parkedBeforeTheCancel = launch.server.parked.filter { MediaRepository.reservedUploads.matches($0.request) }.count

        // Act
        try await launch.cancel(send.transaction)
        await launch.settle()
        let parkedAfterTheCancel = launch.server.parked.filter { MediaRepository.reservedUploads.matches($0.request) }.count
        let stored = launch.media.stored
        let roomSends = launch.server.count(matching: UploadLaunch.roomSends)
        let phase = try await launch.phase(of: send.transaction)
        await launch.quit()

        // Assert
        #expect(parkedBeforeTheCancel == 1)
        #expect(parkedAfterTheCancel == 0)
        #expect(stored.values.map { Data($0) } == [Self.file])
        #expect(roomSends == 0)
        #expect(phase == .withdrawn(LeftUpload(reach: .possiblyFile, protection: .readable)))
    }

    /// In an encrypted room the server answered the upload and the send waits for its key shares: the cancel stops it
    /// there, the room gets no event, no request the server received carries the attachment's key, what the server
    /// stores is the staged ciphertext, and the row stays as the notice that the file was uploaded, encrypted.
    @Test func encryptedCancelAfterTheAnswerLeavesCiphertextWhoseKeyNeverLeft() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: true)
        let send = try await launch.sendFile(Self.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.rest, of: MediaRepository.reservedUploads)
        await launch.settle()
        let phaseBeforeTheCancel = try await launch.phase(of: send.transaction)

        // Act
        try await launch.cancel(send.transaction)
        await launch.settle()
        let stored = launch.media.stored
        let roomSends = launch.server.count(matching: UploadLaunch.roomSends)
        let keyLeft = launch.anyBodyContains(send.key)
        let phase = try await launch.phase(of: send.transaction)
        await launch.quit()

        // Assert
        #expect(phaseBeforeTheCancel != .sending)
        #expect(stored.values.map { $0 } == [send.ciphertext])
        #expect(roomSends == 0)
        #expect(!keyLeft)
        #expect(phase == .withdrawn(LeftUpload(reach: .file, protection: .encrypted)))
    }

    /// In an encrypted room a cancel mid-body cuts the ciphertext's upload: the server stores nothing, the bytes that
    /// went out were ciphertext, and no request carried the key.
    @Test func encryptedCancelMidBodyStoresNothing() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: true)
        let send = try await launch.sendFile(Self.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.bytes(Int64(Self.file.count / 4)), of: MediaRepository.reservedUploads)
        await launch.settle()

        // Act
        try await launch.cancel(send.transaction)
        await launch.settle()
        launch.server.flowBody(.rest, of: MediaRepository.reservedUploads)
        await launch.settle()
        let bodies = launch.server.bodies
        let stored = launch.media.stored
        let keyLeft = launch.anyBodyContains(send.key)
        let phase = try await launch.phase(of: send.transaction)
        await launch.quit()

        // Assert
        #expect(bodies.map(\.end) == [.cut])
        #expect(bodies.map(\.size) == [Int64(send.ciphertext.count)])
        #expect(stored.isEmpty)
        #expect(!keyLeft)
        #expect(phase == nil)
    }
}

/// The temporary plaintext of uploads into unencrypted rooms never outlives the next launch (DC 12.5): a process
/// runtime's run deletes, when it starts, the folders of processes that no longer run (a crash or a kill during an
/// upload left them), and keeps its own, which another runtime of the process may be uploading from. A quit's own
/// plaintext goes with its upload (`UploadQuitRuntimeTests`).
@Suite(.scratchDirectory)
struct UploadPlaintextLifetimeTests {
    /// A process that no longer runs: no process can have the largest process ID.
    static let endedProcess: Int32 = .max - 1

    /// The run's start deletes the ended process's folder and keeps its own.
    @Test func aRunSweepsTheFoldersOfEndedProcesses() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make()
        let root = unit.environment.temporary.url
        let ended = root.appending(path: "Fabric-\(Self.endedProcess)", directoryHint: .isDirectory)
        let own = root.appending(path: "Fabric-\(ProcessInfo.processInfo.processIdentifier)", directoryHint: .isDirectory)
        for folder in [ended, own] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("plaintext".utf8).write(to: folder.appending(path: "left", directoryHint: .notDirectory))
        }
        let account = try await unit.signIn()

        // Act
        let launch = try await PolicyLaunch.start(unit, account: account)
        let endedAfterTheStart = FileManager.default.fileExists(atPath: ended.path(percentEncoded: false))
        let ownAfterTheStart = FileManager.default.fileExists(atPath: own.path(percentEncoded: false))
        await launch.quit()

        // Assert
        #expect(!endedAfterTheStart)
        #expect(ownAfterTheStart)
    }
}

/// The user's own leave while a file uploads into the room (DC 12.5, 12.7): the upload stops as Cancel Upload stops it,
/// the server stores nothing and gets no event of it, and the leave reaches the server without waiting for the upload.
@Suite(.scratchDirectory)
struct UploadLeaveRuntimeTests {

    /// The leave comes with half the body on the server: the body is cut, nothing is stored, and the leave goes out.
    @Test func leavingStopsTheRoomsUpload() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: false)
        let send = try await launch.sendFile(UploadCancelRuntimeTests.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.bytes(Int64(UploadCancelRuntimeTests.file.count / 2)), of: MediaRepository.reservedUploads)
        await launch.settle()

        // Act
        try await launch.leave()
        await launch.settle()
        let bodies = launch.server.bodies
        let stored = launch.media.stored
        let roomSends = launch.server.count(matching: UploadLaunch.roomSends)
        let leaves = launch.server.exchanges.filter { $0.request.method == .post && $0.request.path.hasSuffix("/leave") }.count
        let phase = try await launch.phase(of: send.transaction)
        await launch.quit()

        // Assert
        #expect(bodies.map(\.end) == [.cut])
        #expect(stored.isEmpty)
        #expect(roomSends == 0)
        #expect(leaves == 1)
        #expect(phase == nil)
    }
}

/// The app quits while a file uploads (DC 12.5; PN 1.3.2): the account's teardown cancels its work, which closes the
/// upload's request, so the server never receives the body and stores nothing, and the plaintext the upload into this
/// unencrypted room streamed from is deleted with it. The message stays queued, as the user sent it and never cancelled
/// it: the next owner uploads it again from its first byte.
@Suite(.scratchDirectory)
struct UploadQuitRuntimeTests {
    /// The quit comes with half the body on the server: the body is cut before the server stops, nothing is stored,
    /// and the item is still on its way.
    @Test func quittingClosesTheUploadAndKeepsTheMessageQueued() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: false)
        let send = try await launch.sendFile(UploadCancelRuntimeTests.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.bytes(Int64(UploadCancelRuntimeTests.file.count / 2)), of: MediaRepository.reservedUploads)
        await launch.settle()
        let plaintextWhileUploading = launch.plaintextFiles().count

        // Act
        await launch.launch.quit()
        let plaintextAfterTheQuit = launch.plaintextFiles().count
        let bodies = launch.server.bodies
        let stored = launch.media.stored
        let phase = try? await launch.phase(of: send.transaction)
        launch.server.shutDown()

        // Assert
        #expect(plaintextWhileUploading == 1)
        #expect(plaintextAfterTheQuit == 0)
        #expect(bodies.map(\.end) == [.cut])
        #expect(stored.isEmpty)
        #expect(phase == .uploading(done: 0, total: Int64(UploadCancelRuntimeTests.file.count)))
    }
}

/// Delete Message on a message whose file went up but whose event the server refused (owner's decision of 2026-11-13):
/// the person is where a late cancel leaves them, so the row stays as the same notice, "was already uploaded", instead
/// of going without a word while the server keeps the file.
@Suite(.scratchDirectory)
struct FailedUploadDeleteRuntimeTests {
    /// The upload is answered, the event's `PUT` refused 403: Delete Message keeps the notice of the stored file.
    @Test func deletingAFailedMessageWhoseFileWentUpSaysTheFileIsOnTheServer() async throws {
        // Arrange
        let launch = try await UploadLaunch.start(encrypted: false)
        let send = try await launch.sendFile(UploadCancelRuntimeTests.file, name: "report.pdf")
        await launch.settle()
        launch.server.flowBody(.rest, of: MediaRepository.reservedUploads)
        await launch.settle()
        let refused = launch.server.answer(
            UploadLaunch.roomSends, with: .matrixError(status: 403, errcode: "M_FORBIDDEN", message: "You may not send here."))
        await launch.settle()
        let failed = try await launch.phase(of: send.transaction)

        // Act
        try await launch.cancel(send.transaction)
        await launch.settle()
        let stored = launch.media.stored
        let phase = try await launch.phase(of: send.transaction)
        await launch.quit()

        // Assert
        #expect(refused != nil)
        #expect(failed.map { if case .failed = $0 { true } else { false } } == true)
        #expect(stored.values.map { Data($0) } == [UploadCancelRuntimeTests.file])
        #expect(phase == .withdrawn(LeftUpload(reach: .file, protection: .readable)))
    }
}
