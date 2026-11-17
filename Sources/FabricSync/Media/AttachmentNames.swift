package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// The file name of a stored message's attachment, read at display time (agent access 11: the activity log holds the
/// message's reference and the size a media read returned, never the name, so a deleted message's name is not shown).
///
/// ```swift
/// let name = try AttachmentNames.name(of: event, account: account, in: snapshot)
/// ```
package enum AttachmentNames {
    /// The attachment's file name, `nil` when the store does not hold the message, it was deleted, it cannot be read
    /// (not decrypted, or sent from a device its owner has not verified), or it names no file.
    package static func name(of event: EventId, account: AccountKey, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> UserText? {
        guard let parts = try ArrivalEventReading.event(event, account: account, in: snapshot), !parts.redacted, parts.type == "m.room.message",
            let content = parts.content, let document = try? JSONDocument.parse(Array(content.encoded())),
            let message = try? RoomMessageContent(json: document.root)
        else {
            return nil
        }
        switch message.kind {
        case .image(let media), .video(let media), .audio(let media), .file(let media):
            return media.filename.flatMap { $0.isEmpty ? nil : UserText($0) }
        case .text, .emote, .notice, .location, .serverNotice, .keyVerificationRequest, .unknown:
            return nil
        }
    }
}
