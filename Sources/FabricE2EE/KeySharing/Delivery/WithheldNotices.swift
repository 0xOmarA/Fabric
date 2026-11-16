internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// Applies an `m.room_key.withheld` notice (EI 1.16 routing table, 1.20): records it and re-classifies the
/// session's waiting events without decrypting.
///
/// The notice is kept per (session, sending device), a keyed upsert so a re-delivered notice changes nothing.
/// Events of the session from the notice's sender still waiting for its key become `withheld(code)`; events whose
/// held copy starts too late keep `ratchetedPastIndex`, which the classifier ranks first. Notices usually arrive
/// unencrypted, so a notice from another user than the events' sender re-classifies none of them: nobody can
/// relabel someone else's waiting messages as withheld. A notice that names no session (`m.no_olm` about the Olm
/// channel) changes no event.
///
/// ```swift
/// let outcome = try WithheldNotices.apply(content, from: event.sender, in: &txn)
/// ```
enum WithheldNotices {
    /// Records the notice in `content`, sent by `sender`, and re-classifies the session's waiting events from
    /// `sender`.
    static func apply(_ content: JSONValue, from sender: UserId, in txn: inout WriteTransaction) throws(StoreFailure)
        -> WithheldOutcome
    {
        guard let document = try? JSONDocument.parse(content.encoded()), let notice = try? RoomKeyWithheldContent(json: document.root),
            let senderKey = try? Curve25519PublicKey(base64: notice.senderKey)
        else {
            return .malformed
        }
        guard let session = notice.sessionId else {
            return .noSession
        }
        try WithheldNoticeStore.record(notice.code, session: session, sender: senderKey, in: &txn)
        let waiting: [WaitingEvent] =
            switch try txn.lookup(sender) {
            case .interned(let user): try UndecryptableStore.awaitingKey(for: session, sentBy: user, in: txn)
            case .notInterned: []
            }
        for row in waiting {
            guard case .interned(let room) = try txn.identifier(of: row.room), case .interned(let event) = try txn.identifier(of: row.event)
            else {
                continue
            }
            try UndecryptableStore.reclassify(row.event, as: .withheld(notice.code), scope: .event(room, event), in: &txn)
        }
        Log.crypto.info(
            "withheld notice \(loggedName(of: notice.code), privacy: .public) recorded; \(waiting.count, privacy: .public) waiting events re-classified"
        )
        return .recorded(reclassified: waiting.count)
    }

    /// The code as a log line may show it in clear: a code the spec names, or `unknown`. An unknown code is text the
    /// sending device chose, of any length and content, so it is never written (backbone 7.2: another party's strings are
    /// private at best).
    static func loggedName(of code: WithheldCode) -> String {
        switch code {
        case .unknown: "unknown"
        case .blacklisted, .unverified, .unauthorised, .unavailable, .noOlm, .historyNotShared: code.wireValue
        }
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
}
