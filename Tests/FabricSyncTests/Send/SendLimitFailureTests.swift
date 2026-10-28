import FabricAPI
import FabricCore
import FabricCrypto
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A send the server refuses for a limit keeps what the error said on its row (DC 12.3 `failed`; client-server API
/// "Standard error response"; CR-W6-16): the administrator's contact and the server's message of
/// `M_RESOURCE_LIMIT_EXCEEDED`, or the page and upgrade of `M_USER_LIMIT_EXCEEDED`, stored with the failure, whether the
/// `PUT`, the media ID's creation or the file's upload was refused, so a store opened again still has them; a row written before those members existed still reads.
@Suite(.scratchDirectory)
struct SendLimitFailureTests {
    /// The resource limit the server refuses with.
    static let resourceLimit = ResourceLimit(adminContact: UserText("mailto:admin@example.org"), message: UserText("Monthly users reached"))

    /// A `PUT /send` refused `403 M_RESOURCE_LIMIT_EXCEEDED` leaves the row `failed` with the contact and the message,
    /// read back by a reader pool opened afterwards, and the intent failed with the error's code.
    @Test func sendRefusedForAResourceLimitKeepsTheAdminContact() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .resourceLimitExceeded(Self.resourceLimit), status: 403)
        let send = try SendHarness.text("over the limit")
        try await harness.submit(send)

        // Act
        let failed = try await harness.withEngine { try await Self.failure(of: send.transaction, in: harness) }
        let reopened = try await Self.storedFailure(of: send.transaction, in: harness)
        let intents = try await harness.intents()

        // Assert
        #expect(failed == .resourceLimited(Self.resourceLimit))
        #expect(reopened == .resourceLimited(Self.resourceLimit))
        #expect(intents == ["\(SendRoomEventKind.id.rawValue):\(IntentState.failed.rawValue)"])
        #expect(harness.server.puts.count == 1)
    }

    /// A file's upload refused `403 M_USER_LIMIT_EXCEEDED` leaves the row `failed` with the limit's page and that it can
    /// be raised, read back by a reader pool opened afterwards; the message itself is never sent.
    @Test func uploadRefusedForAUserLimitKeepsItsPageAfterReopening() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let limit = UserLimit(info: .page(try #require(URL(string: "https://example.org/limits"))), upgrade: .raisable)
        harness.server.refuseUploads(with: .userLimitExceeded(limit), status: 403)
        let send = try Self.media(try Self.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        let failed = try await harness.withEngine { try await Self.failure(of: send.transaction, in: harness) }
        let reopened = try await Self.storedFailure(of: send.transaction, in: harness)

        // Assert
        #expect(failed == .userLimited(limit))
        #expect(reopened == .userLimited(limit))
        #expect(harness.server.puts.isEmpty)
    }

    /// A media ID's creation (`POST /media/v1/create`) refused `403 M_RESOURCE_LIMIT_EXCEEDED` leaves the row `failed`
    /// with the contact and the message, read back by a reader pool opened afterwards; no file is uploaded and the
    /// message itself is never sent.
    @Test func mediaCreationRefusedForAResourceLimitKeepsTheAdminContact() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuseMediaCreation(with: .resourceLimitExceeded(Self.resourceLimit), status: 403)
        let send = try Self.media(try Self.stage(Data("a picture".utf8), into: harness.staging))
        try await harness.submit(send)

        // Act
        let failed = try await harness.withEngine { try await Self.failure(of: send.transaction, in: harness) }
        let reopened = try await Self.storedFailure(of: send.transaction, in: harness)

        // Assert
        #expect(failed == .resourceLimited(Self.resourceLimit))
        #expect(reopened == .resourceLimited(Self.resourceLimit))
        #expect(harness.server.mediaCreations == 1)
        #expect(harness.server.uploads.isEmpty)
        #expect(harness.server.puts.isEmpty)
    }

    /// A stored refusal keeps the error's members beside its code and reads back as the same failure; a row written
    /// before the members existed (the code alone) reads as the limit with no page and a hard limit, or as the bare
    /// refusal for any other code.
    @Test func storedRefusalsReadBackAndOldRowsStillDecode() throws {
        // Arrange
        let limit = UserLimit(info: .page(try #require(URL(string: "https://example.org/limits"))), upgrade: .raisable)
        let written = [SendFailure.userLimited(limit), .resourceLimited(Self.resourceLimit), .resourceLimited(ResourceLimit(adminContact: nil, message: nil))]
        let oldUserLimit = #"{"failure":"rejected","code":"M_USER_LIMIT_EXCEEDED"}"#
        let oldForbidden = #"{"failure":"rejected","code":"M_FORBIDDEN"}"#

        // Act
        let read = try written.map { try SendFailure(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }
        let encoded = String(decoding: SendFailure.userLimited(limit).jsonValue().encoded(), as: UTF8.self)
        let oldLimit = try SendFailure(json: try JSONDocument.parse(Array(oldUserLimit.utf8)).root)
        let forbidden = try SendFailure(json: try JSONDocument.parse(Array(oldForbidden.utf8)).root)

        // Assert
        #expect(read == written)
        #expect(encoded == Self.storedUserLimit)
        #expect(oldLimit == .userLimited(UserLimit(info: .absent, upgrade: .hard)))
        #expect(forbidden == .rejected(try ErrorCode("M_FORBIDDEN")))
    }

    /// How a user limit with its page and `can_upgrade` is stored.
    static let storedUserLimit = #"{"failure":"rejected","code":"M_USER_LIMIT_EXCEEDED","info_uri":"https://example.org/limits","can_upgrade":true}"#

    /// The failure of `transaction`'s row once it is `failed`, read now and after every commit of the harness's feed;
    /// none once the send's intent ended with the row in any other phase, so a refusal recorded wrongly fails the test
    /// instead of leaving it waiting.
    static func failure(of transaction: TransactionId, in harness: SendHarness) async throws -> SendFailure? {
        let subscription = harness.feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            switch try await standing(of: transaction, in: harness) {
            case .failed(let failure):
                return failure
            case .endedOtherwise:
                return nil
            case .running:
                break
            }
            guard await wakeups.next() != nil else {
                return nil
            }
            _ = subscription.drain()
        }
        return nil
    }

    /// Where `transaction`'s send stands, its row and its intent read in one snapshot, so a recording that fails the
    /// intent and the row together is never seen half done.
    private static func standing(of transaction: TransactionId, in harness: SendHarness) async throws -> SendStanding {
        let ended = [IntentState.succeeded, .failed, .cancelled].map { "\(SendRoomEventKind.id.rawValue):\($0.rawValue)" }
        return try await harness.read { snapshot throws(StoreFailure) -> SendStanding in
            if case .found(let record) = try OutgoingRows.record(of: transaction, in: snapshot), case .failed(let failure) = record.phase {
                return .failed(failure)
            }
            let intents = try snapshot.query(SendIntentsProbe.all, NoBindings())
            return !intents.isEmpty && intents.allSatisfy(ended.contains) ? .endedOtherwise : .running
        }
    }

    /// The failure of `transaction`'s row as a reader pool opened now reads it from the store's file.
    static func storedFailure(of transaction: TransactionId, in harness: SendHarness) async throws -> SendFailure? {
        let readers = try harness.schema.readers()
        let record = try await readers.read { snapshot throws(StoreFailure) in try OutgoingRows.record(of: transaction, in: snapshot) }.value
        guard case .found(let found) = record, case .failed(let failure) = found.phase else {
            return nil
        }
        return failure
    }

    /// Stages `plaintext` as ciphertext under a random name.
    static func stage(_ plaintext: Data, into staging: URL) throws -> StagedUpload {
        var sink = MemoryAttachmentSink()
        let source = try TestScratch.newFolder(named: "source").appending(path: "file", directoryHint: .notDirectory)
        try plaintext.write(to: source)
        let encryption = try AttachmentCipher.encrypt(source: try FileByteSource(url: source), into: &sink)
        let name = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        try Data(sink.bytes).write(to: staging.appending(path: name, directoryHint: .notDirectory))
        return try StagedUpload(name: name, size: Int64(plaintext.count), mimeType: "image/png", encryption: encryption)
    }

    /// A media message of `file` into the harness's room.
    static func media(_ file: StagedUpload) throws -> SendRoomEventCommand {
        SendRoomEventCommand(
            room: SendHarness.room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.image"), JSONObject.Member(key: "body", value: "p.png")]),
            kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: nil)))
    }
}

/// Where a send of the tests stands.
private enum SendStanding: Sendable {
    /// Its row is `failed` with this failure.
    case failed(SendFailure)
    /// Its intent ended and the row is in another phase.
    case endedOtherwise
    /// Its intent has not ended.
    case running
}
