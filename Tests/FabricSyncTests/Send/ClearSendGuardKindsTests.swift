import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricSQLite
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// The last check before bytes in clear leave (`ClearSendGuard`, DC 9.4, 12.4) for every kind of thing the send path
/// carries, not only a text message (2026-11-15 audit, A6). Each case queues the thing as the app builds it into a room
/// confirmed unencrypted, runs its own steps up to the request that would carry its bytes in clear (the `PUT` of the event,
/// the upload of the file or of its thumbnail), then changes the world at exactly that point: the room's
/// `m.room.encryption` arrives, or the room becomes expected encrypted, or the store cannot be read. The step must answer
/// `clearRefused` with no request made, and its recording must plan the send again from its prerequisites.
///
/// The decision upstream would never make such bytes for a room already encrypted; these cases are the room that changed
/// after the decision, and the decision that was wrong. A kind added to `OutgoingKind` does not compile here until
/// `Carried.listed(_:)` says what carries it.
@Suite(.scratchDirectory)
struct ClearSendGuardKindsTests {
    /// Every outgoing kind is carried by at least one case here, or says why the send path never carries it; and every case
    /// is of the kind it lists.
    @Test func everyOutgoingKindIsListed() {
        // Arrange
        let kinds = OutgoingKind.allCases

        // Act
        let unlisted = kinds.filter { kind in
            switch Carried.listed(kind) {
            case .carried(let cases): cases.isEmpty || cases.contains { $0.kind != kind }
            case .notThisPath: false
            }
        }
        let listedTwice = Carried.allCases.filter { carried in kinds.filter { Self.cases(of: $0).contains(carried) }.count != 1 }

        // Assert
        #expect(unlisted.isEmpty, "kinds no case carries: \(unlisted)")
        #expect(listedTwice.isEmpty, "cases not listed under exactly one kind: \(listedTwice)")
    }

    /// A reaction in its bare form is the one kind sent in clear into an encrypted room (DC 9.4's first named exception;
    /// the owner's report R19): frozen while the room was unencrypted, it still goes as `m.reaction` once the room is
    /// encrypted, and the last check lets it pass. A reaction with anything more is refused like a message
    /// (`reactionWithMore` in `frozenBytesInClearNeverLeave`).
    @Test func aReactionIsTheOneKindSentInClearInAnEncryptedRoom() async throws {
        // Arrange
        let point = try await Self.stepped(.reaction, to: .transmit, .encryptionSeen)

        // Act
        let attempt = try await point.attempt(.encryptionSeen)

        // Assert
        #expect(point.harness.server.puts.dropFirst(point.puts).map(\.eventType) == ["m.reaction"])
        guard case .sent = attempt.response else {
            Issue.record("the reaction was not sent: \(attempt.response)")
            return
        }
    }

    /// The event's bytes, frozen in clear while the room was unencrypted, never reach the server once the room is or is
    /// expected encrypted, or while its store cannot be read; the send is planned again.
    @Test(arguments: Carried.refusedInClear, Refusal.allCases)
    func frozenBytesInClearNeverLeave(_ carried: Carried, _ refusal: Refusal) async throws {
        // Arrange
        let point = try await Self.stepped(carried, to: .transmit, refusal)

        // Act
        let attempt = try await point.attempt(refusal)

        // Assert
        Self.check(attempt, of: point, "\(carried) at transmit when \(refusal)")
    }

    /// A file or thumbnail about to go up in plaintext never reaches the server once the room is or is expected encrypted,
    /// or while its store cannot be read; the send is planned again.
    @Test(arguments: Carried.allCases.flatMap { carried in carried.uploads.map { Upload(carried: carried, part: $0) } }, Refusal.allCases)
    func plaintextUploadsNeverLeave(_ upload: Upload, _ refusal: Refusal) async throws {
        // Arrange
        let point = try await Self.stepped(upload.carried, to: upload.part.step, refusal)

        // Act
        let attempt = try await point.attempt(refusal)

        // Assert
        Self.check(attempt, of: point, "\(upload.testDescription) when \(refusal)")
    }

    /// Once the room's encryption arrived, the send planned again uploads only ciphertext and is planned encrypted: the
    /// refused plaintext is never retried as it was.
    @Test(arguments: Carried.allCases.flatMap { carried in carried.uploads.map { Upload(carried: carried, part: $0) } })
    func aRefusedUploadIsPlannedAgainInCiphertext(_ upload: Upload) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.createOlmAccount()
        let staged = try upload.carried.staged(into: harness.staging)
        let send = try upload.carried.command(staged)
        try await harness.submit(send)
        let stepper = try await SendStepper.start(send.transaction, in: harness)
        let before = try await stepper.run(until: upload.part.step)
        let plaintextUploads = harness.server.uploads.count
        try await Refusal.encryptionSeen.apply(to: harness)

        // Act
        let refused = try await stepper.step(upload.part.step, before)
        guard case .next(let next, let replanned) = refused else {
            Issue.record("the refused upload was not planned again: \(refused)")
            return
        }
        let ready = try await stepper.run(from: next, replanned, until: .prepareShares)
        let later = harness.server.uploads.dropFirst(plaintextUploads)

        // Assert
        guard case .files(let uploads) = ready.media else {
            Issue.record("the send lost its files: \(ready.media)")
            return
        }
        #expect(uploads.mode == .ciphertext)
        #expect(!later.isEmpty, "the files went up again")
        #expect(later.allSatisfy { !staged.plaintexts.contains($0.bytes) }, "nothing uploaded after the refusal is plaintext")
        #expect(harness.server.puts.isEmpty)
    }

    /// A send held for want of a connection (an hour offline, DESIGN 3.12.3) whose room turned encrypted while it was held:
    /// Send Now never sends what it froze in clear, and no file goes up in plaintext; it is planned encrypted.
    @Test(arguments: [Carried.text, .reply, .file])
    func aHeldSendIsNeverSentInClearAfterItsRoomTurnsEncrypted(_ carried: Carried) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.createOlmAccount()
        let staged = try carried.staged(into: harness.staging)
        let send = try carried.command(staged)
        try await harness.submit(send)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await harness.intent(try await Self.intent(of: send.transaction, in: harness))
        try await Refusal.encryptionSeen.apply(to: harness)
        try await run.online()

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: send.transaction))
        try await run.settle()
        await harness.time.advance(by: .seconds(60))
        try await run.settle()
        await run.stop()

        // Assert
        #expect(held.isHeld, "the send was held before Send Now")
        #expect(harness.server.puts.allSatisfy { $0.eventType == "m.room.encrypted" }, "sent in clear: \(harness.server.puts.map(\.eventType))")
        #expect(!harness.server.uploads.contains { staged.plaintexts.contains($0.bytes) }, "a file went up in plaintext")
        #expect(try await EncryptedCreationOrderTests.isPlannedEncrypted(harness), "planned encrypted after Send Now")
    }

    /// The intent of the outgoing row of `transaction`.
    static func intent(of transaction: TransactionId, in harness: SendHarness) async throws -> IntentID {
        guard case .found(let record) = try await harness.outgoing(transaction) else {
            throw SendStepperError.noRow(transaction.rawValue)
        }
        return record.intent
    }

    /// Queues `carried` in a room confirmed unencrypted, steps it to just before `step`, and makes the store say `refusal`.
    static func stepped(_ carried: Carried, to step: SendRoomEventStep, _ refusal: Refusal) async throws -> SteppedSend {
        let harness = try await SendHarness.make(binding: .bound, storage: refusal.storage)
        let staged = try carried.staged(into: harness.staging)
        let send = try carried.command(staged)
        try await harness.submit(send)
        let stepper = try await SendStepper.start(send.transaction, in: harness)
        let payload = try await stepper.run(until: step)
        let point = SteppedSend(
            harness: harness, stepper: stepper, step: step, payload: payload, puts: harness.server.puts.count, uploads: harness.server.uploads.count)
        try await refusal.apply(to: harness)
        return point
    }

    /// Checks that `attempt` sent nothing and planned the send again from its prerequisites.
    static func check(_ attempt: SteppedAttempt, of point: SteppedSend, _ what: String) {
        #expect(point.harness.server.puts.count == point.puts, "no event was sent: \(what)")
        #expect(point.harness.server.uploads.count == point.uploads, "no file went up: \(what)")
        guard case .clearRefused = attempt.response else {
            Issue.record("\(what): not refused: \(attempt.response)")
            return
        }
        guard case .next(.awaitPrerequisites, let next) = attempt.recorded else {
            Issue.record("\(what): the refused send was not planned again: \(attempt.recorded)")
            return
        }
        #expect(next.stage == .fresh)
    }

    /// The cases listed under `kind`.
    static func cases(of kind: OutgoingKind) -> [Carried] {
        switch Carried.listed(kind) {
        case .carried(let cases): cases
        case .notThisPath: []
        }
    }
}

/// One thing the send path carries, built as the app builds it (`ComposerContent`, the sticker and location builders,
/// `AttachmentContent`; the reaction as `RoomActions` builds it).
enum Carried: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A text message.
    case text
    /// An emote (`/me`).
    case emote
    /// A reply.
    case reply
    /// A message in a thread.
    case threadMessage
    /// An edit of a sent message.
    case edit
    /// A reaction.
    case reaction
    /// A reaction carrying more than its annotation (a `body`), which the last check refuses in clear like a message.
    case reactionWithMore
    /// A sticker.
    case sticker
    /// A sticker answering a message.
    case stickerReply
    /// A sticker in a thread.
    case stickerInThread
    /// A message holding a custom emoji from an image pack (`<img data-mx-emoticon>`, `:shortcode:` in the body).
    case customEmoji
    /// A message holding a custom emoji answering a message.
    case customEmojiReply
    /// A message holding a custom emoji in a thread.
    case customEmojiInThread
    /// A location.
    case location
    /// A picture with its thumbnail.
    case image
    /// A file.
    case file
    /// A voice message.
    case voice
    /// A video with its thumbnail.
    case video
    /// An answer to a poll.
    case pollResponse
    /// The end of a poll.
    case pollEnd
    /// A poll's start.
    case pollStart
    /// A poll started as a reply to a message.
    case pollStartReply
    /// A poll started in a thread.
    case pollStartInThread
    /// A call's invite.
    case callInvite
    /// An in-room verification request.
    case verificationRequest

    /// The event the relations point at.
    static let target = try! EventId("$target:example.org")

    /// The cases whose bytes the last check refuses in clear: every one but the reaction, which is sent in clear in every
    /// room (`aReactionIsTheOneKindSentInClearInAnEncryptedRoom`).
    static let refusedInClear = allCases.filter { $0 != .reaction }

    /// Where the send path carries each outgoing kind: a new kind does not compile until it is listed.
    static func listed(_ kind: OutgoingKind) -> Listing {
        switch kind {
        case .message: .carried([.text, .emote, .reply, .threadMessage, .customEmoji, .customEmojiReply, .customEmojiInThread])
        case .media: .carried([.image, .file, .voice, .video])
        case .reaction: .carried([.reaction, .reactionWithMore])
        case .edit: .carried([.edit])
        case .sticker: .carried([.sticker, .stickerReply, .stickerInThread])
        case .pollResponse: .carried([.pollResponse])
        case .pollEnd: .carried([.pollEnd])
        case .poll: .carried([.pollStart, .pollStartReply, .pollStartInThread])
        case .callSignal: .carried([.callInvite])
        case .location: .carried([.location])
        case .verification: .carried([.verificationRequest])
        case .redaction: .notThisPath("RedactKind's POST of m.room.redaction, which servers must read (DC 9.4's named exception)")
        case .stateChange: .notThisPath("no outgoing row of this kind is queued; a state event goes through SetStateKind's PUT /state")
        }
    }

    /// The outgoing kind of the case.
    var kind: OutgoingKind {
        switch self {
        case .text, .emote, .reply, .threadMessage, .customEmoji, .customEmojiReply, .customEmojiInThread: .message
        case .image, .file, .voice, .video: .media
        case .reaction, .reactionWithMore: .reaction
        case .edit: .edit
        case .sticker, .stickerReply, .stickerInThread: .sticker
        case .location: .location
        case .pollResponse: .pollResponse
        case .pollEnd: .pollEnd
        case .pollStart, .pollStartReply, .pollStartInThread: .poll
        case .callInvite: .callSignal
        case .verificationRequest: .verification
        }
    }

    /// The parts it uploads, in the order the send uploads them.
    var uploads: [TransferPart] {
        switch self {
        case .image, .video: [.thumbnail, .original]
        case .file, .voice: [.original]
        case .text, .emote, .reply, .threadMessage, .edit, .reaction, .reactionWithMore, .sticker, .stickerReply, .stickerInThread, .customEmoji, .customEmojiReply,
            .customEmojiInThread, .location, .pollResponse, .pollEnd, .pollStart, .pollStartReply, .pollStartInThread, .callInvite, .verificationRequest: []
        }
    }

    /// The name in a test's arguments.
    var testDescription: String { rawValue }

    /// The files it stages, if any.
    func staged(into staging: URL) throws -> StagedFiles {
        switch self {
        case .image, .video:
            let file = Data("the \(rawValue)'s plaintext".utf8)
            let thumbnail = Data("the \(rawValue)'s thumbnail plaintext".utf8)
            return StagedFiles(
                file: try SendLimitFailureTests.stage(file, into: staging), thumbnail: try SendLimitFailureTests.stage(thumbnail, into: staging),
                plaintexts: [Array(file), Array(thumbnail)])
        case .file, .voice:
            let file = Data("the \(rawValue)'s plaintext".utf8)
            return StagedFiles(file: try SendLimitFailureTests.stage(file, into: staging), thumbnail: nil, plaintexts: [Array(file)])
        case .text, .emote, .reply, .threadMessage, .edit, .reaction, .reactionWithMore, .sticker, .stickerReply, .stickerInThread, .customEmoji, .customEmojiReply,
            .customEmojiInThread, .location, .pollResponse, .pollEnd, .pollStart, .pollStartReply, .pollStartInThread, .callInvite, .verificationRequest:
            return StagedFiles(file: nil, thumbnail: nil, plaintexts: [])
        }
    }

    /// The command the app would submit for it into the harness's room.
    func command(_ staged: StagedFiles) throws -> SendRoomEventCommand {
        let room = SendHarness.room
        switch self {
        case .text: return try Self.composed(.text, .placed(.main))
        case .emote: return try Self.composed(.emote, .placed(.main))
        case .reply: return try Self.composed(.text, .placed(.reply(to: Self.target, .main)))
        case .threadMessage: return try Self.composed(.text, .placed(.thread(root: Self.target)))
        case .edit: return try Self.composed(.text, .edit(Self.target, mentions: DocumentMentions(users: [], room: .absent)))
        case .reactionWithMore:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(Self.target.rawValue)),
                JSONObject.Member(key: "key", value: "👍"),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.reaction"),
                content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation)), JSONObject.Member(key: "body", value: "👍")]),
                kind: .reaction, target: .event(Self.target))
        case .reaction:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(Self.target.rawValue)),
                JSONObject.Member(key: "key", value: "👍"),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.reaction"),
                content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction, target: .event(Self.target))
        case .sticker, .stickerReply, .stickerInThread:
            let relation: MessageRelation =
                switch self {
                case .stickerReply: .reply(to: Self.target)
                case .stickerInThread: .thread(root: Self.target, fallback: Self.target)
                default: .none
                }
            return try SendRoomEventCommand.sticker(
                room: room, image: ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://example.org/sticker"), body: "Waving hand"), relation: relation)
        case .customEmoji: return try Self.composed(.text, .placed(.main), document: Self.customEmojiDocument)
        case .customEmojiReply: return try Self.composed(.text, .placed(.reply(to: Self.target, .main)), document: Self.customEmojiDocument)
        case .customEmojiInThread: return try Self.composed(.text, .placed(.thread(root: Self.target)), document: Self.customEmojiDocument)
        case .location:
            let geo = try GeoURI(latitude: 51.5, longitude: -0.12, altitude: .unstated, uncertainty: .meters(20))
            return try SendRoomEventCommand.location(room: room, geo: geo, body: "Where I am", relation: .none)
        case .image, .file, .voice, .video:
            guard let file = staged.file else {
                throw SendStepperError.noPayload
            }
            let content = AttachmentContent.content(of: try prepared(file, thumbnail: staged.thumbnail), caption: .none)
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try ComposerContent.messageType(), content: content, kind: .media,
                attachment: .media(MediaFiles(file: file, thumbnail: staged.thumbnail)))
        case .pollResponse:
            return try SendRoomEventCommand.pollResponse(room: room, poll: Self.target, selections: ["answer-1"])
        case .pollEnd:
            return try SendRoomEventCommand.pollEnd(room: room, poll: Self.target, fallback: "The poll has ended.")
        case .pollStart, .pollStartReply, .pollStartInThread:
            guard let poll = PollStartDraft(question: "Lunch?", answers: ["Soup", "Salad"]) else {
                throw SendStepperError.noPayload
            }
            let relation: MessageRelation =
                self == .pollStartReply ? .reply(to: Self.target) : self == .pollStartInThread ? .thread(root: Self.target, fallback: Self.target) : .none
            return try SendRoomEventCommand.pollStart(room: room, poll: poll, relation: relation)
        case .callInvite:
            let content = JSONObject(members: [
                JSONObject.Member(key: "call_id", value: "call-1"), JSONObject.Member(key: "party_id", value: "SENDDEVICE"),
                JSONObject.Member(key: "version", value: "1"), JSONObject.Member(key: "lifetime", value: 60000),
                JSONObject.Member(key: "offer", value: .object(JSONObject(members: [
                    JSONObject.Member(key: "type", value: "offer"), JSONObject.Member(key: "sdp", value: "v=0"),
                ]))),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .call(try CallID("call-1")), eventType: try EventType("m.call.invite"), content: content,
                kind: .callSignal)
        case .verificationRequest:
            let peer = UnreadFixture.alice
            let content = RoomMessageContent(
                body: "verify", kind: .keyVerificationRequest(InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: peer)))
            guard case .object(let object) = content.jsonValue() else {
                throw SendStepperError.noPayload
            }
            return SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .verification(.request(to: peer)), eventType: try EventType("m.room.message"), content: object,
                kind: .verification)
        }
    }

    /// A composer send of "on my way" as `msgtype` in `mode`.
    private static func composed(
        _ msgtype: TextMsgtype, _ mode: ComposerContent.Mode, document: RichDocument = RichDocument(blocks: [.paragraph([.text("on my way")])])
    ) throws -> SendRoomEventCommand {
        try ComposerContent.command(room: SendHarness.room, own: SendHarness.me, document: document, msgtype: msgtype, mode: mode, fallback: .root, names: NoMentionNames())
    }

    /// A message holding a custom emoji as the message box writes it.
    private static var customEmojiDocument: RichDocument {
        RichDocument(blocks: [
            .paragraph([.text("on my way "), .customEmote(ImagePackImage(shortcode: "wave", url: try! MxcUri("mxc://example.org/wave"), body: "a waving cat"))])
        ])
    }

    /// The prepared attachment of the case's staged files.
    private func prepared(_ file: StagedUpload, thumbnail: StagedUpload?) throws -> PreparedAttachment {
        let kind: AttachmentKind
        let mime: String
        let name: String
        switch self {
        case .image: (kind, mime, name) = (.image, "image/png", "photo.png")
        case .video: (kind, mime, name) = (.video, "video/mp4", "clip.mp4")
        case .voice: (kind, mime, name) = (.audio, "audio/ogg", "voice.ogg")
        case .file, .text, .emote, .reply, .threadMessage, .edit, .reaction, .reactionWithMore, .sticker, .stickerReply, .stickerInThread, .customEmoji, .customEmojiReply,
            .customEmojiInThread, .location, .pollResponse, .pollEnd, .pollStart, .pollStartReply, .pollStartInThread, .callInvite, .verificationRequest:
            (kind, mime, name) = (.file, "application/pdf", "notes.pdf")
        }
        let thumbnailState: PreparedAttachmentThumbnail =
            switch thumbnail {
            case .some(let thumbnail): .staged(thumbnail, try PixelSize(width: 32, height: 24))
            case .none: .unavailable(.notApplicable)
            }
        let duration: AttachmentDuration =
            switch kind {
            case .audio, .video: .measured(try MediaDuration(milliseconds: 4000))
            case .image, .file: .none
            }
        return PreparedAttachment(
            content: file, kind: kind, mimeType: try MIMEType(mime), size: try ByteCount(file.size),
            geometry: kind == .image || kind == .video ? .pixels(try PixelSize(width: 640, height: 480)) : .none, duration: duration,
            thumbnail: thumbnailState, name: SafeFileName(untrusted: name, sniffedExtension: .unknown))
    }

    /// Where a kind is carried.
    enum Listing {
        /// By these cases.
        case carried([Carried])
        /// Never by the send path's room event, for this reason.
        case notThisPath(String)
    }
}

/// A send stepped to just before the request that would carry its bytes, with the server's counts then.
struct SteppedSend {
    /// The harness.
    let harness: SendHarness
    /// The send's stepper.
    let stepper: SendStepper
    /// The step about to run.
    let step: SendRoomEventStep
    /// The payload it runs with.
    let payload: SendRoomEventPayload
    /// The events the server had received.
    let puts: Int
    /// The files the server had received.
    let uploads: Int

    /// Runs the step as the engine would, then lets the store be read again and records the step's answer.
    func attempt(_ refusal: Refusal) async throws -> SteppedAttempt {
        let kind = stepper.kind
        let response = try await kind.runRemote(step, payload, trace: TraceID.random())
        try refusal.lift(from: harness)
        let step = step
        let payload = payload
        let recorded = try await harness.write { txn throws(StoreFailure) in try kind.record(step, response, payload, in: &txn) }
        return SteppedAttempt(response: response, recorded: recorded)
    }
}

/// What the step answered and what its recording planned.
struct SteppedAttempt {
    /// The step's answer.
    let response: SendResponse
    /// The recording's result.
    let recorded: StepResult<SendRoomEventStep, SendRoomEventPayload>
}

/// The files a case staged, with their plaintexts.
struct StagedFiles {
    /// The file.
    let file: StagedUpload?
    /// Its thumbnail.
    let thumbnail: StagedUpload?
    /// The plaintext bytes of each.
    let plaintexts: [[UInt8]]
}

/// One upload of a case.
struct Upload: Sendable, CustomTestStringConvertible {
    /// The case.
    let carried: Carried
    /// The part.
    let part: TransferPart

    /// The name in a test's arguments.
    var testDescription: String { "\(carried.rawValue) \(part == .thumbnail ? "thumbnail" : "file")" }
}

extension TransferPart {
    /// The step that uploads the part.
    var step: SendRoomEventStep {
        switch self {
        case .thumbnail: .uploadThumbnail
        case .original: .uploadFile
        }
    }
}

/// What the store says, at the moment the bytes would leave, about a room confirmed unencrypted when they were made.
enum Refusal: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// The room's `m.room.encryption` arrived in a complete snapshot.
    case encryptionSeen
    /// The room became expected encrypted (an invitation that showed encryption).
    case expectedEncrypted
    /// The store cannot be read.
    case storeUnreadable

    /// The name in a test's arguments.
    var testDescription: String { rawValue }

    /// The harness's storage: an unreadable store needs a world of its own.
    var storage: HarnessStorage {
        switch self {
        case .encryptionSeen, .expectedEncrypted: .unobserved
        case .storeUnreadable: .observed
        }
    }

    /// Makes the store say it.
    func apply(to harness: SendHarness) async throws {
        let room = SendHarness.room
        switch self {
        case .encryptionSeen:
            let encryption = try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-late", in: room)
            try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [encryption])
        case .expectedEncrypted:
            try await harness.write { txn throws(StoreFailure) in
                try ExpectedEncryption.expect(room, nid: try txn.intern(room), source: .invitedEncrypted, invitees: [], in: &txn)
            }
        case .storeUnreadable:
            try harness.observedWorld().refuseReads()
        }
    }

    /// Lets the store be read again, so the step's recording can commit.
    func lift(from harness: SendHarness) throws {
        if case .storeUnreadable = self {
            try harness.observedWorld().allowReads()
        }
    }
}
