internal import FabricAgentAccess
internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricMCP
internal import FabricProtocol
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricWork
internal import Foundation

/// `fixture_upload {file, send_to?}` (agent access 7, 7.7): a command tool of class `converse` that stages its file
/// through the production path (step 11's location check, the `file_from_this_mac` step, the bridge read or base64, and
/// `AttachmentPreparer` under the agent's budget). Without `send_to` it submits the test-only local kind
/// `fixture.access.stage`, whose own success type `{digest, size, width?, height?, thumbnail_size?}` its outcome reads
/// back with `result(as:)`; with `send_to` it plans DC 12.5's attachment send into that conversation
/// (`sync.sendRoomEvent` with the prepared files), so the owner uploads and sends and nio downloads the bytes.
enum FixtureUpload: CommandTool {
    /// The file and where it goes.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?
        /// The file.
        let file: FileInput
        /// The conversation to send it to; staged only when absent.
        let sendTo: ConversationRef?

        /// The shape.
        static let shape = ObjectShape(
            Input.init(account:file:sendTo:), .account(\.account), Field("file", \.file, doc: "The file to stage."),
            Field("send_to", \.sendTo, doc: "A conversation to send the file to; without it the file is only staged."))
    }

    /// The staged file's facts, or the sent message.
    struct Outcome: ToolOutput, Hashable {
        /// The staged ciphertext's SHA-256, when only staged.
        let digest: FixtureDigest?
        /// The prepared file's size in bytes, when only staged.
        let size: Int64?
        /// An image's width, when only staged.
        let width: Int64?
        /// An image's height, when only staged.
        let height: Int64?
        /// The thumbnail's size in bytes, when one was made and the file only staged.
        let thumbnailSize: Int64?
        /// The conversation, when sent.
        let conversation: RoomId?
        /// The message's event, when sent.
        let event: EventId?

        /// The shape.
        static let shape = ObjectShape(
            Outcome.init(digest:size:width:height:thumbnailSize:conversation:event:),
            Field("digest", \.digest, doc: "The staged file's SHA-256."), Field("size", \.size, doc: "The prepared file's size in bytes."),
            Field("width", \.width, doc: "An image's width in pixels."), Field("height", \.height, doc: "An image's height in pixels."),
            Field("thumbnail_size", \.thumbnailSize, doc: "The thumbnail's size in bytes."),
            Field("conversation", \.conversation, doc: "The conversation the file was sent to."),
            Field("event_id", \.event, doc: "The message the file was sent as."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_upload"
    /// The title.
    static let title: StaticString = "Fixture Upload"
    /// What the model reads.
    static let description: ToolDescription =
        "Test fixture: stages a file the way a file tool does, and with send_to sends it to a conversation; check it later with get_operation."
    /// Read and Send.
    static let scope = ScopeRule<Input>.readAndSend
    /// Files go in `converse`.
    static let actionClass = ActionClass.converse
    /// Each call adds a staging or a message.
    static let effect = ToolEffect.command(.adds)
    /// It sends a message with a file.
    static let othersSee: Set<VisibleEffect> = [.sendsMessage]

    /// Prepares the staged file, then stages its facts or sends it.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome> {
        guard let staged = context.files.take("file") else {
            throw .internalFault(FaultReference.logged("fixture_upload's file was not staged"))
        }
        let preparer = AttachmentPreparer(staging: staged.folder, mediaConfig: .unknown(.notYetLoaded))
        let prepared = try await prepare(staged, with: preparer)
        guard let sendTo = input.sendTo else {
            let facts = FixtureStageSuccess(
                digest: Data(prepared.content.encryption.ciphertextSHA256).base64EncodedString().replacingOccurrences(of: "=", with: ""),
                size: prepared.content.size, width: prepared.width, height: prepared.height, thumbnailSize: prepared.thumbnailSize)
            preparer.remove(prepared.content)
            if case .staged(let thumbnail, _) = prepared.thumbnail {
                preparer.remove(thumbnail)
            }
            return .submit(try context.drafts.prepare(FixtureStageCommand(facts: facts), in: nil))
        }
        let room = try await context.reads.account().visibleRoom(sendTo, in: [.joined])
        let type: EventType
        do {
            type = try EventType("m.room.message")
        } catch {
            throw .internalFault(FaultReference.logged("m.room.message is not an event type"))
        }
        let send = SendRoomEventCommand(
            room: room.id, transaction: .generate(), eventType: type, content: AttachmentContent.content(of: prepared, caption: .none),
            attachment: .media(prepared.files))
        return .submit(try context.drafts.prepare(send, in: room))
    }

    /// The stage kind's facts, or the sent message.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome {
        if operation.success.kind == SendRoomEventCommand.kind {
            let sent = try operation.result(as: SendRoomEventCommand.self)
            return Outcome(digest: nil, size: nil, width: nil, height: nil, thumbnailSize: nil, conversation: sent.room, event: sent.event)
        }
        let facts = try operation.result(as: FixtureStageCommand.self)
        return Outcome(
            digest: FixtureDigest(text: facts.digest), size: facts.size, width: facts.width, height: facts.height, thumbnailSize: facts.thumbnailSize, conversation: nil,
            event: nil)
    }

    /// The prepared attachment of `staged`: an image through the image branch, anything else as a file.
    private static func prepare(_ staged: StagedFileInput, with preparer: AttachmentPreparer) async throws(ToolError) -> PreparedAttachment {
        let name = staged.name ?? "file"
        do {
            switch try await preparer.prepare(.staged(staged.staged), name: name, budget: .agent) {
            case .prepared(let prepared): return prepared
            case .notAnImage: return try await preparer.prepareFile(.staged(staged.staged), name: name)
            }
        } catch {
            switch error {
            case .locationNotRemovable: throw .fileNotPrepared(.locationNotRemovable)
            case .locationNotCheckable: throw .fileNotPrepared(.unreadableImage)
            case .unreadable, .cipher: throw .fileNotPrepared(.unreadableImage)
            case .tooLarge(let limit): throw .tooLarge(bytes: limit)
            case .full: throw .accountUnavailable(.storageFull)
            case .io: throw .accountUnavailable(.storage)
            }
        }
    }
}

/// The facts of a prepared attachment that `fixture.access.stage` records.
extension PreparedAttachment {
    /// An image's width.
    fileprivate var width: Int64? {
        guard case .pixels(let size) = geometry else {
            return nil
        }
        return Int64(size.width)
    }

    /// An image's height.
    fileprivate var height: Int64? {
        guard case .pixels(let size) = geometry else {
            return nil
        }
        return Int64(size.height)
    }

    /// The thumbnail's size in bytes, when one was made.
    fileprivate var thumbnailSize: Int64? {
        guard case .staged(let thumbnail, _) = thumbnail else {
            return nil
        }
        return thumbnail.size
    }
}

/// A staged file's SHA-256 as `fixture_upload` reports it: 43 characters of unpadded base64, as an attachment's
/// `hashes.sha256`.
struct FixtureDigest: SchemaValue, Hashable {
    /// The text.
    let text: String

    /// `string` of 43 base64 characters.
    static var schema: JSONSchema {
        JSONSchema(["type": "string", "pattern": "^[A-Za-z0-9+/]{43}$"])
    }

    /// A digest's text.
    init(text: String) {
        self.text = text
    }

    /// Decodes the text (the kit reads outputs back).
    init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        self.text = text
    }

    /// The text.
    func schemaJSON() -> JSONValue {
        .string(text)
    }
}
