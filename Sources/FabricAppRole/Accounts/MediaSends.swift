internal import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricMedia
internal import FabricProtocol
internal import FabricPresentation
package import FabricRichText
package import FabricSync
package import Foundation
internal import FabricWork
internal import os

/// Sends files from the composer (ES 1.5.7, 1.8.6): an attachment chip, a pasted image or long text the user chose to
/// send as a file is staged by FabricMedia's preparer as ciphertext, then DC's send command carries the staged files
/// (`SendAttachment`) with the message content the preparer's plan describes, through the account's send path, so the
/// echo shows at once and the upload, the encryption decision and the event follow as one durable intent (DC 12.5).
///
/// Bytes that exist only in memory (a pasted image, pasted text) are written to a `0600` file of this process's
/// temporary area for the preparer to read and deleted once it staged them; nothing is ever written as plaintext into
/// `staging/` (attack R2-NOTIFICATIONS-17).
///
/// A file goes where the composer's text would (R021): `placement` is the composer's (the thread shown, the reply being
/// written), and `m.relates_to` comes from the same `MessageRelation` builder the composer uses, so a file sent in a
/// thread view is a thread message on the server (with the thread's latest message as its reply fallback) and one sent
/// while replying answers the message replied to. Every media message carries `filename` and `m.mentions`: a caption's
/// pills, the sender left out, or an empty object.
///
/// ```swift
/// let sends = MediaSends(media: surface.media, sends: surface.sends)
/// let outcome = await sends.send(.file(url), in: room, placement: .reply(to: event, .main), caption: .none)
/// ```
nonisolated package struct MediaSends: Sendable {
    /// The name a pasted image is sent under.
    package static let pastedImageName = "Pasted Image"
    /// The name pasted text is sent under.
    package static let pastedTextName = "Pasted Text.txt"

    /// The account's media, whose preparer stages the files under the server's current limit.
    private let media: AccountMedia
    /// Holds in-memory bytes while they are staged.
    private let temporary: TemporaryPlaintextArea
    /// The account's send path.
    private let sends: SendSubmitter

    /// Sends of the account whose media is `media`, through `sends`.
    package init(media: AccountMedia, sends: SendSubmitter) {
        self.media = media
        temporary = media.temporary
        self.sends = sends
    }

    /// Sends `attachment` as one new media message of `room`'s main timeline or of a thread, without a caption.
    package func send(_ attachment: FileToSend, in room: RoomId, thread: SendThread) async -> MediaSendOutcome {
        let placement: MessagePlacement =
            switch thread {
            case .main: .main
            case .thread(let root): .thread(root: root)
            }
        return await send(attachment, in: room, placement: placement, caption: .none)
    }

    /// Sends `attachment` as one media message of `room` placed as `placement` says, with `caption`.
    package func send(_ attachment: FileToSend, in room: RoomId, placement: MessagePlacement, caption: MediaCaption) async -> MediaSendOutcome {
        let plan: MediaPlan
        switch attachment {
        case .file(let url):
            switch await prepare(url, name: url.lastPathComponent) {
            case .success(let prepared): plan = prepared
            case .failure(let failure): return .notPrepared(failure)
            }
        case .bytes(let data, let name):
            let file: TemporaryPlaintext
            do {
                file = try temporary.create()
                try data.write(to: file.url)
            } catch {
                Log.media.error("pasted bytes could not be written for staging: \(String(describing: error), privacy: .public)")
                return .notPrepared(.unreadable)
            }
            let prepared = await prepare(file.url, name: name)
            file.close()
            switch prepared {
            case .success(let made): plan = made
            case .failure(let failure): return .notPrepared(failure)
            }
        }
        guard let files = Self.files(of: plan), let message = try? EventType("m.room.message") else {
            return .notRecorded(.localFault)
        }
        let fallback: ThreadFallbackTarget =
            switch placement.fallbackThread {
            case .some(let root): await media.threadFallback.target(inThreadOf: root, in: room)
            case .none: .root
            }
        let relation = placement.relation(fallback: fallback)
        let content = relation.applied(to: Self.content(of: plan, caption: caption.sent(by: media.user)))
        let command = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: message, content: content, target: relation.target, thread: relation.sendThread,
            attachment: .media(files))
        do {
            _ = try await sends.submit(command, origin: .ui)
            return .sent
        } catch {
            Log.media.error("a media send could not be recorded: \(String(describing: error), privacy: .public)")
            return .notRecorded(StoreUnavailability(error))
        }
    }

    /// The plan of the file at `url`, or why it could not be made.
    private func prepare(_ url: URL, name: String) async -> Result<MediaPlan, MediaPreparationFailure> {
        do {
            return .success(try await media.preparer().prepare(url, name: name))
        } catch {
            return .failure(error)
        }
    }

    /// The message content of `plan` with `caption`: `msgtype` of its kind, `filename` the file name, `body` the caption
    /// (with `format` and `formatted_body` when it is formatted) or else the file name (`instant_messaging.md` 355 to
    /// 360), `m.mentions` the caption's (an empty object without one, `mentions.md` 51 to 54), and `info` with the MIME
    /// type, the size, the dimensions, the duration and the thumbnail's info; the send adds `url` or `file` (and the
    /// thumbnail's) once the uploads finished, by the event's one encryption decision (C94).
    static func content(of plan: MediaPlan, caption: MediaCaption) -> JSONObject {
        var info = JSONObject(members: [
            JSONObject.Member(key: "mimetype", value: .string(plan.mimeType.rawValue)),
            JSONObject.Member(key: "size", value: .number(JSONNumber(plan.size.value))),
        ])
        if case .pixels(let size) = plan.geometry {
            info["w"] = .number(JSONNumber(Int64(size.width)))
            info["h"] = .number(JSONNumber(Int64(size.height)))
        }
        if case .measured(let duration) = plan.duration {
            info["duration"] = .number(JSONNumber(duration.milliseconds))
        }
        if case .staged(let thumbnail, let size) = plan.thumbnail {
            info["thumbnail_info"] = .object(
                JSONObject(members: [
                    JSONObject.Member(key: "mimetype", value: "image/jpeg"),
                    JSONObject.Member(key: "size", value: .number(JSONNumber(Int64(clamping: thumbnail.file.byteCount)))),
                    JSONObject.Member(key: "w", value: .number(JSONNumber(Int64(size.width)))),
                    JSONObject.Member(key: "h", value: .number(JSONNumber(Int64(size.height)))),
                ]))
        }
        let text: [JSONObject.Member]
        switch caption {
        case .none:
            text = [
                JSONObject.Member(key: "body", value: .string(plan.name.value)),
                JSONObject.Member(key: "m.mentions", value: MentionsContent().jsonValue()),
            ]
        case .text(let caption):
            let written = caption.messageContent(.text).jsonValue()
            let keys: Set<String> = ["body", "format", "formatted_body", "m.mentions"]
            text = Self.members(of: written).filter { keys.contains($0.key.rawValue) }
        }
        return JSONObject(
            members: [JSONObject.Member(key: "msgtype", value: .string(msgtype(of: plan.kind)))] + text + [
                JSONObject.Member(key: "filename", value: .string(plan.name.value)),
                JSONObject.Member(key: "info", value: .object(info)),
            ])
    }

    /// The members of an encoded content object (none for any other value, which content types never encode).
    private static func members(of value: JSONValue) -> [JSONObject.Member] {
        if case .object(let object) = value { object.members } else { [] }
    }

    /// The staged files of `plan` as DC's send command carries them; nil only if a staged name were not a leaf name,
    /// which the preparer's random names never are.
    static func files(of plan: MediaPlan) -> MediaFiles? {
        guard let file = upload(plan.content, mimeType: plan.mimeType.rawValue) else {
            return nil
        }
        switch plan.thumbnail {
        case .staged(let staged, _):
            guard let thumbnail = upload(staged, mimeType: "image/jpeg") else {
                return nil
            }
            return MediaFiles(file: file, thumbnail: thumbnail)
        case .unavailable:
            return MediaFiles(file: file, thumbnail: nil)
        }
    }

    /// DC's record of one staged file.
    private static func upload(_ staged: StagedCiphertext, mimeType: String) -> StagedUpload? {
        try? StagedUpload(
            name: staged.file.url.lastPathComponent, size: Int64(clamping: staged.file.byteCount), mimeType: mimeType, encryption: staged.encryption)
    }

    /// The `msgtype` of an attachment kind.
    private static func msgtype(of kind: AttachmentKind) -> String {
        switch kind {
        case .image: "m.image"
        case .video: "m.video"
        case .audio: "m.audio"
        case .file: "m.file"
        }
    }
}

/// The caption of a media message (`instant_messaging.md` 355 to 389): none, or the composer's text, which then is the
/// message's `body` (and formatted body) while `filename` names the file. W14.7 decides which text becomes a caption;
/// this is where one goes.
nonisolated package enum MediaCaption: Sendable, Hashable {
    /// No caption: `body` is the file name.
    case none
    /// This text.
    case text(OutgoingText)

    /// The caption as `own` sends it: its `m.mentions` never name `own`.
    func sent(by own: UserId) -> MediaCaption {
        switch self {
        case .none: .none
        case .text(let text): .text(text.sent(by: own))
        }
    }
}

/// A file the composer sends.
nonisolated package enum FileToSend: Sendable, Equatable {
    /// A file on disk, read where it is.
    case file(URL)
    /// Bytes from the pasteboard, sent under this name.
    case bytes(Data, name: String)
}

/// How sending one file ended.
nonisolated package enum MediaSendOutcome: Sendable, Equatable {
    /// The send command is in the inbox; the echo shows and the upload follows.
    case sent
    /// The file could not be staged (unreadable, too large, disk full).
    case notPrepared(MediaPreparationFailure)
    /// The staged file's command could not be recorded.
    case notRecorded(StoreUnavailability)
}
