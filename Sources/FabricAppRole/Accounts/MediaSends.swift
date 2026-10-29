internal import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricMedia
internal import FabricProtocol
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
/// ```swift
/// let outcome = await MediaSends(media: surface.media, sends: surface.sends).send(.file(url), in: room, thread: .main)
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

    /// Sends `attachment` as one media message of `room`, in `thread`.
    package func send(_ attachment: FileToSend, in room: RoomId, thread: SendThread) async -> MediaSendOutcome {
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
        let command = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: message, content: Self.content(of: plan), thread: thread, attachment: .media(files))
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

    /// The message content of `plan`: `msgtype` of its kind, the file name as `body`, and `info` with the MIME type, the
    /// size, the dimensions, the duration and the thumbnail's info; the send adds `url` or `file` (and the thumbnail's)
    /// once the uploads finished, by the event's one encryption decision (C94).
    static func content(of plan: MediaPlan) -> JSONObject {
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
        return JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: .string(msgtype(of: plan.kind))),
            JSONObject.Member(key: "body", value: .string(plan.name.value)),
            JSONObject.Member(key: "info", value: .object(info)),
        ])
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
