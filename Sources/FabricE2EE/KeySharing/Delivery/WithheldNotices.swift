internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// Applies an `m.room_key.withheld` notice (EI 1.16 routing table, 1.20): records it under its sender and channel, and
/// marks the rows of that sender's messages of the session for redrawing.
///
/// The specification and every client send these notices in clear, so the one fact a notice carries that the server
/// vouches for is its to-device `sender`. A notice therefore names the reason only for the messages of that user: one
/// from anyone else about someone's session (another member, a stranger) labels nothing and is logged when that
/// session's messages are already here. A notice never stops anything: the stored reason of a waiting message stays what
/// its facts say, the key request to this account's other devices and the backup lookup go on with their retries, and a
/// key that arrives later decrypts the message (`UndecryptableStore` reads the notice over the stored reason). A notice
/// that came over the Olm channel of the device whose key it names (the session's creator) outweighs one in clear. A
/// notice that names no session (`m.no_olm` about the Olm channel) changes nothing.
///
/// ```swift
/// let outcome = try WithheldNotices.apply(content, from: sender, over: .olm(channelKey), in: &txn)
/// ```
enum WithheldNotices {
    /// Records the notice in `content`, sent by `sender` over `channel`.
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
        let via: WithheldVia =
            switch channel {
            case .olm(let channelKey) where channelKey == senderKey: .creatorChannel
            case .olm, .plaintext: .clear
            }
        let user = try txn.intern(sender)
        let waiting = try UndecryptableStore.awaitingKey(for: session, sentBy: user, in: txn)
        var scopes: Set<DirtyScope> = []
        for row in waiting {
            if case .interned(let room) = try txn.identifier(of: row.room), case .interned(let event) = try txn.identifier(of: row.event) {
                scopes.insert(.event(room, event))
            }
        }
        try WithheldNoticeStore.record(
            notice.code, session: session, sender: user, via: via, effect: scopes.isEmpty ? .bookkeeping : .changes([.decryption: scopes]),
            in: &txn)
        if waiting.isEmpty, try UndecryptableStore.hasRows(of: session, fromOtherThan: user, in: txn) {
            Log.crypto.notice(
                "withheld notice \(loggedName(of: notice.code), privacy: .public) from another user than its session's sender; ignored")
        } else {
            Log.crypto.info(
                "withheld notice \(loggedName(of: notice.code), privacy: .public) recorded; \(waiting.count, privacy: .public) waiting events relabelled"
            )
        }
        return .recorded(relabelled: waiting.count)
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
    /// Recorded; this many waiting events of its sender now show its code.
    case recorded(relabelled: Int)
    /// The notice names no session.
    case noSession
    /// The content does not decode.
    case malformed
}

/// How a withheld notice reached this device.
enum WithheldChannel: Sendable, Equatable {
    /// Inside an Olm message from the device with this Curve25519 key.
    case olm(Curve25519PublicKey)
    /// In clear.
    case plaintext
}
