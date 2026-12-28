package import AppKit
internal import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricMedia
internal import FabricProtocol
internal import FabricPresentation
package import FabricSync
package import Foundation
internal import FabricWork
internal import os

/// Sends files from the composer (ES 1.5.7, 1.8.6): an attachment chip, a pasted image or long text the user chose to
/// send as a file is staged as ciphertext by FabricSync's `AttachmentPreparer` (images and files) or, for what it does
/// not read as an image and AVFoundation reads as video or audio, by FabricMedia's `MediaPreparer` (CR-W12-60); DC's
/// send command then carries the staged files (`SendAttachment`) with the message content `AttachmentContent` builds,
/// the one shape agent access sends too (Law 18), through the account's send path, so the echo shows at once and the
/// upload, the encryption decision and the event follow as one durable intent (DC 12.5).
///
/// Bytes that exist only in memory (a pasted image, pasted text) are written to a `0600` file of this process's
/// temporary area for the preparers to read and deleted once they staged them; nothing is ever written as plaintext into
/// `staging/` (attack R2-NOTIFICATIONS-17), and a still image's GPS-free rewrite goes straight into staged ciphertext.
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

    /// Sends `attachment` as one media message of `room` placed as `placement` says, with `caption`, under `transaction`
    /// (a new one unless the caller names it: Send as File, or a composer send that knows its upload by it).
    package func send(
        _ attachment: FileToSend, in room: RoomId, placement: MessagePlacement, caption: MediaCaption, transaction: TransactionId = .generate(),
        preview: (@Sendable (CGImage) -> Void)? = nil
    ) async -> MediaSendOutcome {
        let prepared: PreparedAttachment
        switch attachment {
        case .selected(let file):
            // This send may have waited behind another upload. Check again on
            // both sides of staging before a send command can own the files.
            guard file.isCurrent else { return .notPrepared(.unreadable) }
            switch await prepare(file.url, name: file.url.lastPathComponent, preview: preview) {
            case .success(let made): prepared = made
            case .failure(let failure): return .notPrepared(failure)
            }
            guard file.isCurrent else {
                let preparer = await media.preparers().attachments
                preparer.remove(prepared.content)
                if let thumbnail = prepared.files.thumbnail { preparer.remove(thumbnail) }
                return .notPrepared(.unreadable)
            }
        case .bytes(let data, let name):
            let file: TemporaryPlaintext
            do {
                file = try temporary.create()
                try data.write(to: file.url)
            } catch {
                Log.media.error("pasted bytes could not be written for staging: \(cases: error)")
                return .notPrepared(.unreadable)
            }
            let made = await prepare(file.url, name: name, preview: preview)
            file.close()
            switch made {
            case .success(let made): prepared = made
            case .failure(let failure): return .notPrepared(failure)
            }
        }
        guard let message = try? EventType("m.room.message") else {
            return .notRecorded(.localFault)
        }
        let fallback: ThreadFallbackTarget =
            switch placement.fallbackThread {
            case .some(let root): await media.threadFallback.target(inThreadOf: root, in: room)
            case .none: .root
            }
        let relation = placement.relation(fallback: fallback)
        let content = relation.applied(to: AttachmentContent.content(of: prepared, caption: caption.sent(by: media.user)))
        let command = SendRoomEventCommand(
            room: room, transaction: transaction, eventType: message, content: content, target: relation.target, thread: relation.sendThread,
            attachment: .media(prepared.files))
        do {
            _ = try await sends.submit(command, origin: .ui)
            return .sent
        } catch {
            Log.media.error("a media send could not be recorded: \(cases: error)")
            return .notRecorded(StoreUnavailability(error))
        }
    }

    /// The prepared attachment of the file at `url`, or why it could not be made: the core first, which reads images;
    /// then FabricMedia for video and audio; then the core's file branch for anything else (ES 1.5.7's order of image,
    /// audio-visual media, file).
    private func prepare(_ url: URL, name: String, preview: (@Sendable (CGImage) -> Void)?) async -> Result<PreparedAttachment, MediaPreparationFailure> {
        let preparers = await media.preparers()
        do {
            if case .prepared(let image) = try await preparers.attachments.prepare(url, name: name, preview: preview) {
                return .success(image)
            }
        } catch {
            return .failure(MediaPreparationFailure(error))
        }
        let audioVisual: AudioVisualPreparation
        do {
            audioVisual = try await preparers.media.prepare(url, name: name)
        } catch {
            return .failure(error)
        }
        switch audioVisual {
        case .prepared(let plan):
            guard let prepared = Self.prepared(plan) else {
                plan.remove()
                return .failure(.unreadable)
            }
            return .success(prepared)
        case .notAudioVisual:
            do {
                return .success(try await preparers.attachments.prepareFile(url, name: name))
            } catch {
                return .failure(MediaPreparationFailure(error, of: .file))
            }
        }
    }

    /// FabricMedia's video or audio plan as the prepared attachment every send carries; nil only if a staged name were
    /// not a leaf name, which the staging writer's random names never are.
    static func prepared(_ plan: MediaPlan) -> PreparedAttachment? {
        guard let content = try? StagedUpload(plan.content, mimeType: plan.mimeType) else {
            return nil
        }
        let thumbnail: PreparedAttachmentThumbnail
        switch plan.thumbnail {
        case .staged(let staged, let size):
            guard let jpeg = try? MIMEType("image/jpeg"), let upload = try? StagedUpload(staged, mimeType: jpeg) else {
                return nil
            }
            thumbnail = .staged(upload, size)
        case .unavailable(let reason):
            thumbnail = .unavailable(reason)
        }
        return PreparedAttachment(
            content: content, kind: plan.kind, mimeType: plan.mimeType, size: plan.size, geometry: plan.geometry, duration: plan.duration,
            thumbnail: thumbnail, name: plan.name)
    }
}

/// The caption of a media message: FabricSync's `AttachmentCaption`, which `AttachmentContent` writes for the interface
/// and agent access alike (CR-W12-60).
package typealias MediaCaption = AttachmentCaption

/// FabricMedia's preparation failure is what the composer reports for either half of a send's preparation, so its
/// outcome type stays one (`MediaSendOutcome.notPrepared`).
nonisolated extension MediaPreparationFailure {
    /// The interface's failure of a core preparation failure: the composer shows the same reasons whichever half refused
    /// the file, and a refusal for a location names what was refused (`of`: a picture from the image branch, a file from
    /// the file branch).
    package init(_ failure: AttachmentPreparationFailure, of located: LocatedMedia = .picture) {
        switch failure {
        case .unreadable: self = .unreadable
        case .locationNotRemovable: self = .locationNotRemovable(located)
        case .locationNotCheckable: self = .locationNotCheckable(located)
        case .tooLarge(let limit): self = .tooLarge(limit: limit)
        case .full: self = .storage(.full)
        case .io: self = .storage(.io)
        case .cipher: self = .cipher
        }
    }
}

/// A video or audio plan that cannot become a prepared attachment is cleaned up here, because no intent will ever own
/// its staged files.
nonisolated extension MediaPlan {
    /// Deletes the plan's staged files (a plan that could not become a send).
    func remove() {
        content.remove()
        if case .staged(let staged, _) = thumbnail {
            staged.remove()
        }
    }
}

/// A file the composer sends.
nonisolated package enum FileToSend: Sendable, Equatable {
    /// The revision selected in the composer.
    case selected(SelectedFile)
    package static func file(_ url: URL) -> Self { .selected(SelectedFile(url)) }
    /// Bytes from the pasteboard, sent under this name.
    case bytes(Data, name: String)
}

/// A file the composer sends and the transaction its send takes, chosen before the send so the card that sent it can know
/// its upload (DESIGN.md 3.11.8).
nonisolated package struct PlannedFileSend: Sendable, Equatable {
    package let file: FileToSend
    package let transaction: TransactionId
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
