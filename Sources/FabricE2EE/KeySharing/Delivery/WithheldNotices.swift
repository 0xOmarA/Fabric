internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// Applies an `m.room_key.withheld` notice (EI 1.16 routing table, 1.20): records it and re-classifies the
/// session's waiting events without decrypting.
///
/// A notice counts only when the device that created the session sent it over its Olm channel: the channel
/// authenticates the sending device's key and its user, and the notice's `sender_key` must be that key. A notice in
/// clear, or one about another device's session, is ignored and logged, so nobody else (another room member, the
/// server) can label someone's messages withheld and stop the key requests to own devices. The notice is kept per
/// (session, sending device) with the user, a keyed upsert so a re-delivered notice changes nothing. Events of the
/// session from that user still waiting for its key become `withheld(code)`; events whose held copy starts too late
/// keep `ratchetedPastIndex`, which the classifier ranks first. A notice that names no session (`m.no_olm` about the
/// Olm channel) changes no event, whichever way it came.
///
/// ```swift
/// let outcome = try WithheldNotices.apply(content, from: sender, over: .olm(channelKey), in: &txn)
/// ```
enum WithheldNotices {
    /// Records the notice in `content`, sent by `sender` over `channel`, and re-classifies the session's waiting events
    /// from `sender`.
    static func apply(_ content: JSONValue, from sender: UserId, over channel: WithheldChannel, in txn: inout WriteTransaction)
        throws(StoreFailure) -> WithheldOutcome
    {
        guard let document = try? JSONDocument.parse(content.encoded()), let notice = try? RoomKeyWithheldContent(json: document.root),
            let senderKey = try? Curve25519PublicKey(base64: notice.senderKey)
        else {
            return .malformed
        }
        guard let session = notice.sessionId else {
            return .noSession
        }
        guard case .olm(let channelKey) = channel else {
            Log.crypto.notice("withheld notice \(notice.code.wireValue, privacy: .public) arrived in clear; ignored")
            return .ignored
        }
        guard channelKey == senderKey else {
            Log.crypto.notice("withheld notice \(notice.code.wireValue, privacy: .public) about another device's session; ignored")
            return .ignored
        }
        let user = try txn.intern(sender)
        try WithheldNoticeStore.record(notice.code, session: session, sender: senderKey, user: user, in: &txn)
        let waiting = try UndecryptableStore.awaitingKey(for: session, sentBy: user, in: txn)
        for row in waiting {
            guard case .interned(let room) = try txn.identifier(of: row.room), case .interned(let event) = try txn.identifier(of: row.event)
            else {
                continue
            }
            try UndecryptableStore.reclassify(row.event, as: .withheld(notice.code), scope: .event(room, event), in: &txn)
        }
        Log.crypto.info(
            "withheld notice \(notice.code.wireValue, privacy: .public) recorded; \(waiting.count, privacy: .public) waiting events re-classified"
        )
        return .recorded(reclassified: waiting.count)
    }
}

/// What one withheld notice did.
enum WithheldOutcome: Sendable, Equatable {
    /// Recorded; this many waiting events were re-classified.
    case recorded(reclassified: Int)
    /// The notice names no session.
    case noSession
    /// The content does not decode.
    case malformed
    /// It came in clear or about another device's session, so it counts for nothing.
    case ignored
}

/// How a withheld notice reached this device.
enum WithheldChannel: Sendable, Equatable {
    /// Inside an Olm message from the device with this Curve25519 key.
    case olm(Curve25519PublicKey)
    /// In clear.
    case plaintext
}
