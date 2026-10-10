internal import FabricCore
internal import FabricJSON
internal import FabricRichText
internal import FabricStore

/// The emoji a send uses, which `m.recent_emoji` records (`recent_emoji.md`, DC 13.3): the specification leaves what
/// counts as a use to the client and recommends both annotations and messages.
///
/// A reaction uses its key when the key is one emoji; a key of text or of several emoji is not an emoji the picker
/// could offer again. A text, emote or notice message uses every distinct emoji of its `body`, in the order they first
/// appear, so the last new emoji of the message ends up first in the recents; an edit (`m.replace`) uses none, since
/// the emoji were counted when the original was sent. Media captions, stickers, polls, state and call signalling use
/// none. A message lists at most `maximumPerMessage` emoji, so a pasted wall of emoji costs a bounded number of
/// document edits.
enum RecentEmojiUse {
    /// The most distinct emoji one message records.
    static let maximumPerMessage = 10

    /// The emoji `send` uses, in the order their uses are recorded.
    static func emoji(of send: SendRoomEventCommand) -> [RecentEmoji] {
        let texts: [String]
        switch (send.kind, send.eventType.rawValue) {
        case (.reaction, "m.reaction"):
            texts = reactionKey(of: send.content).map { EmojiClassifier.classify(text: $0) == .emojiOnly(count: 1) && EmojiClassifier.emoji(in: $0) == [$0] ? [$0] : [] } ?? []
        case (.message, "m.room.message"):
            texts = messageEmoji(of: send.content)
        default:
            texts = []
        }
        return texts.compactMap { try? RecentEmoji($0) }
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
