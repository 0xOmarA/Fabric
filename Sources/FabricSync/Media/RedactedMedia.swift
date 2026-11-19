package import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricWork

/// The attachments of a deleted message, marked for removal from this Mac's media cache in the transaction that
/// applies the deletion (DC 8.7 step 1; ES 1.5.3 "Redactions evict"): the picture, video, audio or file itself
/// (`url`, or `file.url` when encrypted), its thumbnail (`info.thumbnail_url`, `info.thumbnail_file.url`), and the same
/// of an edit's replacement (`m.new_content`). A sticker is read the same way.
///
/// The marks are `job_mark` rows of `job`, one per content URI, which the owner's `media.redactedRemoval` job drains in
/// either process (the app or the background part, whichever applied the deletion), so the cached files go when the
/// deletion is applied, and at the next start of an owner when the process ended first. The URIs are read from the
/// event as it was stored before the redaction rewrote it: the clear content, or the decrypted payload, which the same
/// transaction then erases.
///
/// ```swift
/// for uri in RedactedMedia.uris(ofContent: content) { try RedactedMedia.mark(uri, in: &txn) }
/// ```
package enum RedactedMedia {
    /// The job of the marks.
    package static let job = JobName("media.redactedRemoval")

    /// Adds the removal mark of `uri`.
    package static func mark(_ uri: MxcUri, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: job, item: Array(uri.rawValue.utf8), priority: MarkPriority(0), in: &txn)
    }

    /// The URI a mark names, nil for an item that is not one.
    package static func uri(of mark: JobMark) -> MxcUri? {
        try? MxcUri(String(decoding: mark.item, as: UTF8.self))
    }

    /// The events among `events` that the store holds in their redacted form: messages someone deleted, whose media a
    /// viewer must stop showing.
    package static func deleted(among events: [EventId], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<EventId> {
        var deleted: Set<EventId> = []
        for event in events {
            guard case .interned(let reference) = try snapshot.lookup(event), let stored = try snapshot.query(RelationEventQuery.byNid, reference.nid).first,
                stored.redaction != .none
            else {
                continue
            }
            deleted.insert(event)
        }
        return deleted
    }

    /// The content URIs of a stored event's raw bytes: its `content`, when the event is a message or a sticker.
    package static func uris(ofEvent raw: [UInt8], type: String) -> [MxcUri] {
        guard Self.carriesMedia(type), let root = try? JSONDocument.parse(raw).root, let content = root["content"] else {
            return []
        }
        return uris(ofContent: content)
    }

    /// The content URIs of a decrypted payload's `content`, when its type is a message or a sticker.
    static func uris(ofDecrypted content: [UInt8], type: String) -> [MxcUri] {
        guard Self.carriesMedia(type), let root = try? JSONDocument.parse(content).root else {
            return []
        }
        return uris(ofContent: root)
    }

    /// The content URIs a message or sticker `content` names: the attachment and its thumbnail, and those of
    /// `m.new_content`; each once, in that order. A value that is not a content URI is left out.
    static func uris(ofContent content: JSONView) -> [MxcUri] {
        var found: [MxcUri] = []
        for part in [content, content["m.new_content"]].compactMap({ $0 }) {
            let info = part["info"]
            for candidate in [Self.uri(part, "url"), Self.uri(part["file"], "url"), Self.uri(info, "thumbnail_url"), Self.uri(info?["thumbnail_file"], "url")] {
                if let candidate, !found.contains(candidate) {
                    found.append(candidate)
                }
            }
        }
        return found
    }

    /// Whether events of `type` may carry an attachment.
    private static func carriesMedia(_ type: String) -> Bool {
        type == "m.room.message" || type == "m.sticker"
    }

    /// The content URI at `key` of `object`, nil when absent or not one.
    private static func uri(_ object: JSONView?, _ key: JSONKey) -> MxcUri? {
        guard let text = try? object?.decode(String.self, at: key) else {
            return nil
        }
        return try? MxcUri(text)
    }
}
