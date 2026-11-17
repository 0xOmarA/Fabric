internal import FabricCore
internal import FabricJSON
internal import FabricMCP
internal import FabricProtocol
internal import FabricStore
internal import FabricSync
internal import Foundation

/// One read of `fabric://media/{handle}` (agent access 9, 7.6, 4.8): the handle opened under the client's grants (it
/// opens under the one account it was sealed for, and only for the client it was issued to), checked against the
/// approval and the agent start it was issued in and its hour; the message resolved again from the account store
/// under the grant now (`visibleRoom`, joined or left as `read_messages` reads); and the file fetched through the
/// account's sender, decrypted in memory, one read at a time per process and at most 4 MiB.
///
/// A picture over the bound is answered with the sender's own thumbnail when the message carries one (`variant:
/// thumbnail`); any other file over it is `too_large` with its size. Nothing reaches a file on disk and nothing here can
/// send or change anything: a media read takes `read_messages`' Read scope and rate class.
struct MediaReads: Sendable {
    /// The services of the call.
    let services: CallServices
    /// One read at a time per process.
    let gate: MediaReadGate

    /// The handle `handle` opened for `client`: the grant whose account it was sealed for and what it names, still valid
    /// for that grant's approval, this agent start and its hour. Local work only: no store or server is read.
    func open(_ handle: String, for client: ApprovedClient) async throws(ToolError) -> OpenedMedia {
        let (grant, tokens) = try await opening(handle, for: client)
        let clock = MediaHandleClock(epoch: services.confirmations.epoch, time: services.gateway.time)
        do throws(ToolError) {
            return OpenedMedia(grant: grant, reference: try MediaHandle.open(handle, tokens: tokens, grant: grant, clock: clock))
        } catch {
            throw error
        }
    }

    /// The attachment `opened` names, read for its grant now.
    func fetch(_ opened: OpenedMedia) async throws(ToolError) -> MediaRead {
        let grant = opened.grant
        let reference = opened.reference
        await services.demand.called([grant.account])
        let reads = AccountReads(grant: grant, source: services.gateway.reads)
        let room = try await reads.visibleRoom(ofEvent: reference.event)
        let readable = try await reads.visibleRoom(.room(room.id), in: [.joined, .left])
        let messages = try await reads.room(ConversationMessages.self, in: readable)
        let window: ConversationMessageWindow?
        do throws(StoreFailure) {
            window = try await messages.window(.around(reference.event), limit: 1, events: false)
        } catch {
            throw ToolError(store: error)
        }
        guard let message = window?.messages.first(where: { $0.id == reference.event }), let media = message.media, let main = media.source else {
            throw .eventNotFound
        }
        let directory = try await reads.directory()
        let file = Self.file(of: media, main: main, asked: reference.file)
        let bytes: AttachmentBytes
        do throws(ToolError) {
            bytes = try await gate.read(size: file.declared ?? 0) { () async throws(ToolError) -> AttachmentBytes in
                try await directory.attachment(file.source)
            }
        } catch {
            guard case .attachmentTooLarge = error, file.variant == .original, let thumbnail = Self.thumbnail(of: media, kind: message.kind) else {
                throw error
            }
            let small = try await gate.read(size: 0) { () async throws(ToolError) -> AttachmentBytes in try await directory.attachment(thumbnail.source) }
            return Self.answer(small, file: thumbnail, grant: grant, room: readable.id, event: reference.event)
        }
        return Self.answer(bytes, file: file, grant: grant, room: readable.id, event: reference.event)
    }

    /// The grant whose account `handle` was sealed for, with this client's tokens on it; `cursor_invalid` when it opens
    /// under none (another client's handle, a tampered one, or one of an account this client no longer holds).
    private func opening(_ handle: String, for client: ApprovedClient) async throws(ToolError) -> (AccessGrant, AccessTokens) {
        for grant in client.grants {
            guard let keys = try? await services.gateway.keys.keys(for: grant.account) else {
                continue
            }
            let tokens = AccessTokens(client: client.key, account: grant.account, keys: keys)
            if (try? MediaHandle.open(handle, tokens: tokens)) != nil {
                return (grant, tokens)
            }
        }
        throw .cursorInvalid
    }

    /// The file a read fetches first: the original, or the sender's thumbnail when the handle names it.
    private static func file(of media: MessageMedia, main: MediaSource, asked: MediaFile) -> MediaReadFile {
        switch asked {
        case .main:
            return MediaReadFile(source: main, declared: media.sizeBytes, mimeType: media.mimeType, variant: .original)
        case .thumbnail:
            guard let thumbnail = media.thumbnail else {
                return MediaReadFile(source: main, declared: media.sizeBytes, mimeType: media.mimeType, variant: .original)
            }
            return MediaReadFile(source: thumbnail, declared: nil, mimeType: media.thumbnailMimeType, variant: .thumbnail)
        }
    }

    /// The thumbnail a picture over the bound is answered with, when its message carries one.
    private static func thumbnail(of media: MessageMedia, kind: MessageKindValue) -> MediaReadFile? {
        guard kind == .image, let thumbnail = media.thumbnail else {
            return nil
        }
        return MediaReadFile(source: thumbnail, declared: nil, mimeType: media.thumbnailMimeType, variant: .thumbnail)
    }

    /// The answer of `bytes`: the declared type, else the type a plain file was served with, else a generic one.
    private static func answer(_ bytes: AttachmentBytes, file: MediaReadFile, grant: AccessGrant, room: RoomId, event: EventId) -> MediaRead {
        MediaRead(
            bytes: bytes.bytes, mimeType: file.mimeType ?? bytes.contentType ?? "application/octet-stream", variant: file.variant, account: grant.account,
            room: room, event: event)
    }
}

/// A media handle opened for a client: the grant it was sealed under and what it names.
struct OpenedMedia: Sendable {
    /// The grant.
    let grant: AccessGrant
    /// What the handle names.
    let reference: MediaReference
}

/// One file a media read may fetch.
private struct MediaReadFile: Sendable {
    /// Where it is fetched from.
    let source: MediaSource
    /// Its declared size, when the message gives one.
    let declared: Int64?
    /// Its declared type.
    let mimeType: String?
    /// The original or a thumbnail.
    let variant: MediaVariant
}

/// Which file a media read answered with (agent access 9).
enum MediaVariant: String, Sendable, Hashable {
    /// The attachment itself.
    case original
    /// The sender's thumbnail of a picture over the bound.
    case thumbnail
}

/// What a media read answers, and what its activity row names (agent access 9, 11).
struct MediaRead: Sendable {
    /// The plaintext, at most 4 MiB.
    let bytes: [UInt8]
    /// Its MIME type.
    let mimeType: String
    /// The original or a thumbnail.
    let variant: MediaVariant
    /// The account.
    let account: AccountKey
    /// The message's conversation.
    let room: RoomId
    /// The message.
    let event: EventId

    /// The `BlobResourceContents` of the read for `uri`; a thumbnail says so in `_meta`.
    func contents(uri: String) -> JSONValue {
        var object: JSONObject = ["uri": .string(uri), "mimeType": .string(mimeType), "blob": .string(Data(bytes).base64EncodedString())]
        if variant == .thumbnail {
            object["_meta"] = ["variant": "thumbnail"]
        }
        return .object(object)
    }
}
