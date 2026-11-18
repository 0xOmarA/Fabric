internal import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricRichText
package import FabricStore

/// The emoji a send uses, which `m.recent_emoji` records (`recent_emoji.md`, DC 13.3): the specification leaves what
/// counts as a use to the client and recommends both annotations and messages. A use counts once the server has taken
/// the event (`SendRecording`), so a message cancelled or refused before then counts nothing; the text of a message into
/// a room not known unencrypted counts on this Mac only (`OwnEmojiUses`), never in the synced list.
///
/// A reaction uses its key when the key is one emoji; a key of text or of several emoji is not an emoji the picker
/// could offer again. A text, emote or notice message uses every distinct emoji of its `body`, in the order they first
/// appear, so the last new emoji of the message ends up first in the recents; an edit (`m.replace`) uses none, since
/// the emoji were counted when the original was sent. Media captions, stickers, polls, state and call signalling use
/// none. A message lists at most `maximumPerMessage` emoji, so a pasted wall of emoji costs a bounded number of
/// document edits.
package enum RecentEmojiUse {
    /// The most distinct emoji one message records.
    static let maximumPerMessage = 10

    /// The emoji `send` uses, in the order their uses are recorded.
    static func emoji(of send: SendRoomEventCommand) -> [RecentEmoji] {
        emoji(kind: send.kind, eventType: send.eventType, content: send.content)
    }

    /// The emoji a send of `kind` and `eventType` with `content` uses, in the order their uses are recorded.
    static func emoji(kind: OutgoingKind, eventType: EventType, content: JSONObject) -> [RecentEmoji] {
        let texts: [String]
        switch (kind, eventType.rawValue) {
        case (.reaction, "m.reaction"):
            texts = reactionKey(of: content).map { EmojiClassifier.classify(text: $0) == .emojiOnly(count: 1) && EmojiClassifier.emoji(in: $0) == [$0] ? [$0] : [] } ?? []
        case (.message, "m.room.message"):
            texts = messageEmoji(of: content)
        default:
            texts = []
        }
        return texts.compactMap { try? RecentEmoji($0) }
    }

    /// Whether a use of `kind` stays on this Mac: text into a room `encryption` does not know unencrypted, whose emoji
    /// never reach the synced `m.recent_emoji`. A reaction's key goes to the synced list wherever it was sent.
    package static func staysOnThisMac(kind: OutgoingKind, encryption: RoomEncryptionFact) -> Bool {
        switch (kind, encryption) {
        case (.reaction, _), (_, .unencrypted): false
        default: true
        }
    }

    /// The `m.relates_to.key` of an annotation.
    private static func reactionKey(of content: JSONObject) -> String? {
        guard case .object(let relation)? = content["m.relates_to"], relation["rel_type"] == .string("m.annotation"), case .string(let key)? = relation["key"] else {
            return nil
        }
        return key
    }

    /// The distinct emoji of a text-like message's body, unless the message is an edit.
    private static func messageEmoji(of content: JSONObject) -> [String] {
        if case .object(let relation)? = content["m.relates_to"], relation["rel_type"] == .string("m.replace") {
            return []
        }
        guard case .string(let type)? = content["msgtype"], ["m.text", "m.emote", "m.notice"].contains(type), case .string(let body)? = content["body"] else {
            return []
        }
        var seen: Set<String> = []
        return Array(EmojiClassifier.emoji(in: body).filter { seen.insert($0).inserted }.prefix(maximumPerMessage))
    }
}
