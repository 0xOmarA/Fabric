import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// `m.room.message` and the contents next to it: lenient members, open msgtypes, edits and relations.
    @Suite struct MessageContentTests {
        /// Decodes a message content from JSON text.
        private func message(_ text: String) throws -> RoomMessageContent {
            try RoomMessageContent(json: Support.parse(text))
        }

        /// A message of a msgtype Fabric does not know, with a content URI and a member of its own.
        private static let hologram =
            #"{"msgtype":"org.example.hologram","body":"a hologram","url":"mxc:\#("//")example.org/x","depth":3}"#

        /// A msgtype Fabric does not know decodes with its body, keeps every other member, and encodes
        /// back to the same members.
        @Test func unknownMsgtypeKeepsEveryMemberAndReencodesVerbatim() throws {
            // Arrange
            let text = Self.hologram

            // Act
            let content = try message(text)

            // Assert
            #expect(content.kind == .unknown("org.example.hologram"))
            #expect(content.body == "a hologram")
            #expect(content.extensions["depth"] == 3)
            #expect(Support.normalised(content.jsonValue()) == (try Support.normalised(Support.parse(text).value())))
        }

        /// A message without `body` or `msgtype` is malformed and names the missing member; the decoded
        /// result keeps the exact bytes.
        @Test func messageWithoutBodyIsMalformedAndKeepsItsBytes() throws {
            // Arrange
            let text = #"{"msgtype":"m.text"}"#
            let view = try Support.parse(text)

            // Act
            let result = Decoded<RoomMessageContent>.decode(from: view)

            // Assert
            guard case .malformed(let raw, let error) = result else {
                Issue.record("expected malformed, got \(result)")
                return
            }
            #expect(error.failure == .missingKey("body"))
            #expect(String(decoding: raw.bytes, as: UTF8.self) == text)
        }

        /// A relation, mentions object or replacement that is not well formed does not fail the message; it
        /// stays in the extensions and reads as absent.
        @Test func malformedRelationAndMentionsAreLeftInExtensions() throws {
            // Arrange
            let text = #"{"msgtype":"m.text","body":"x","m.relates_to":"oops","m.mentions":{"user_ids":["not a user"]}}"#

            // Act
            let content = try message(text)

            // Assert
            #expect(content.relatesTo == nil)
            #expect(content.mentions == nil)
            #expect(content.extensions["m.relates_to"] == "oops")
            #expect(Support.normalised(content.jsonValue()) == (try Support.normalised(Support.parse(text).value())))
        }

        /// `format` without `formatted_body`, and the other way round, is not a formatted body; the lone
        /// member survives in the extensions.
        @Test func formattedBodyNeedsBothMembers() throws {
            // Arrange
            let onlyBody = #"{"msgtype":"m.text","body":"x","formatted_body":"<b>x</b>"}"#
            let both = #"{"msgtype":"m.text","body":"x","format":"org.matrix.custom.html","formatted_body":"<b>x</b>"}"#

            // Act
            let lone = try message(onlyBody)
            let paired = try message(both)

            // Assert
            #expect(lone.kind == .text(TextMessage(formatted: nil)))
            #expect(lone.extensions["formatted_body"] == "<b>x</b>")
            #expect(paired.kind == .text(TextMessage(formatted: FormattedBody(format: .customHTML, body: "<b>x</b>"))))
        }

        /// An edit's `m.new_content` decodes as a message of its own, and a new content without a body is
        /// reported as malformed with its bytes.
        @Test func editCarriesReplacementContentThatDecodes() throws {
            // Arrange
            let edit = """
                {"msgtype":"m.text","body":"* fixed","m.new_content":{"msgtype":"m.emote","body":"fixed"},
                 "m.relates_to":{"rel_type":"m.replace","event_id":"$orig:example.org"}}
                """
            let broken = #"{"msgtype":"m.text","body":"* x","m.new_content":{"msgtype":"m.text"}}"#

            // Act
            let content = try message(edit)
            let replacement = content.replacementContent()
            let brokenReplacement = try message(broken).replacementContent()

            // Assert
            guard case .valid(let new, _)? = replacement else {
                Issue.record("expected a valid replacement, got \(String(describing: replacement))")
                return
            }
            #expect(new.body == "fixed")
            #expect(new.kind == .emote(TextMessage()))
            #expect(content.relatesTo?.relationType == .replace)
            #expect(content.relatesTo?.eventId?.rawValue == "$orig:example.org")
            guard case .malformed(_, let error)? = brokenReplacement else {
                Issue.record("expected a malformed replacement, got \(String(describing: brokenReplacement))")
                return
            }
            #expect(error.failure == .missingKey("body"))
        }

        /// A thread message with a reply fallback decodes the thread root, the reply target and the flag,
        /// and an annotation keeps its key.
        @Test func relationsDecodeThreadReplyAndAnnotation() throws {
            // Arrange
            let thread = #"{"rel_type":"m.thread","event_id":"$root:a","m.in_reply_to":{"event_id":"$last:a"},"is_falling_back":true}"#
            let reaction = #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$t:a","key":"\#u{1F44D}\#u{FE0F}"}}"#

            // Act
            let relation = try RelatesToContent(json: Support.parse(thread))
            let annotation = try ReactionContent(json: Support.parse(reaction))

            // Assert
            #expect(relation.relationType == .thread)
            #expect(relation.eventId?.rawValue == "$root:a")
            #expect(relation.inReplyTo?.eventId.rawValue == "$last:a")
            #expect(relation.isFallingBack == true)
            #expect(annotation.relatesTo?.key == "\u{1F44D}\u{FE0F}")
        }

        /// Mentions keep `room` and the user list apart from absent, so a content re-encodes as sent.
        @Test func mentionsKeepAbsentUserListApartFromEmpty() throws {
            // Arrange
            let onlyRoom = #"{"room":true}"#
            let emptyList = #"{"user_ids":[]}"#

            // Act
            let room = try MentionsContent(json: Support.parse(onlyRoom))
            let empty = try MentionsContent(json: Support.parse(emptyList))

            // Assert
            #expect(room.userIds == nil)
            #expect(room.room == true)
            #expect(empty.userIds == [])
            #expect(room.jsonValue() == (try Support.parse(onlyRoom).value()))
            #expect(empty.jsonValue() == (try Support.parse(emptyList).value()))
        }

        /// An event type Fabric does not model is `unrecognized` with its bytes, and a modelled type with
        /// bad content is `malformed`.
        @Test func eventTypesAreRecognizedOrKeptVerbatim() throws {
            // Arrange
            let unknownType = try EventType("org.example.custom")
            let nameType = try EventType("m.room.name")
            let view = try Support.parse(#"{"name":5}"#)

            // Act
            let unknown = EventContent.decode(type: unknownType, from: view)
            let known = EventContent.decode(type: nameType, from: view)

            // Assert
            guard case .unrecognized(let raw) = unknown else {
                Issue.record("expected unrecognized, got \(unknown)")
                return
            }
            #expect(String(decoding: raw.bytes, as: UTF8.self) == #"{"name":5}"#)
            guard case .malformed(_, let error) = known else {
                Issue.record("expected malformed, got \(known)")
                return
            }
            #expect(error.path == [.key("name")])
        }

        /// Poll events decode in both spellings, remember the spelling, and re-encode in it (weaker oracle:
        /// the MSC3381 event shapes are Fabric's own reading, written from the proposal; the pinned spec,
        /// tuwunel, matrix-nio and the other counterparts carry no poll schema to check them against).
        @Test func pollsRoundTripInStableAndUnstableSpelling() throws {
            // Arrange
            let unstable = """
                {"org.matrix.msc1767.text":"Pick one","org.matrix.msc3381.poll.start":{
                 "kind":"org.matrix.msc3381.poll.disclosed","max_selections":1,
                 "question":{"org.matrix.msc1767.text":"Tea or coffee?","body":"Tea or coffee?","msgtype":"m.text"},
                 "answers":[{"id":"a","org.matrix.msc1767.text":"Tea"},{"id":"b","org.matrix.msc1767.text":"Coffee"}]}}
                """
            let stable = """
                {"m.text":"Pick one","m.poll":{"kind":"m.disclosed","max_selections":2,
                 "question":{"m.text":"Tea or coffee?"},
                 "answers":[{"m.id":"a","m.text":"Tea"}]}}
                """
            let response = #"{"m.relates_to":{"rel_type":"m.reference","event_id":"$p:a"},"org.matrix.msc3381.poll.response":{"answers":["b"]}}"#

            // Act
            let first = try PollStartContent(json: Support.parse(unstable))
            let second = try PollStartContent(json: Support.parse(stable))
            let vote = try PollResponseContent(json: Support.parse(response))

            // Assert
            #expect(first.naming == .unstable)
            #expect(second.naming == .stable)
            #expect(first.poll.question.plainText == "Tea or coffee?")
            #expect(second.poll.question.plainText == "Tea or coffee?")
            #expect(first.poll.answers.map(\.id) == ["a", "b"])
            #expect(first.poll.pollKind == .disclosed)
            #expect(second.poll.maxSelections == 2)
            #expect(vote.selections == ["b"])
            for (content, text) in [(first.jsonValue(), unstable), (second.jsonValue(), stable), (vote.jsonValue(), response)] {
                #expect(Support.normalised(content) == (try Support.normalised(Support.parse(text).value())))
            }
        }

        /// The pack image's content URI.
        private static let partyURI = "mxc://example.org/party"
        /// The sticker of a pack image with neither body nor info.
        private static let bareSticker = #"{"body":"party","info":{},"url":"mxc://example.org/party"}"#

        /// A sticker sent from a pack image takes the image's body, or its shortcode when the body is absent or empty,
        /// the image's info, or an empty info object, and its URL (`image_packs.md`, "Sending stickers").
        @Test func stickerFromAPackImageFallsBackToShortcodeAndEmptyInfo() throws {
            // Arrange
            let url = try MxcUri(Self.partyURI)
            let info = MediaInfo(isAnimated: true)
            let full = ImagePackImage(shortcode: "party", url: url, body: "Party parrot", info: info)
            let bare = ImagePackImage(shortcode: "party", url: url)
            let emptyBody = ImagePackImage(shortcode: "party", url: url, body: "")

            // Act
            let fromFull = StickerContent(packImage: full)
            let fromBare = StickerContent(packImage: bare)
            let fromEmptyBody = StickerContent(packImage: emptyBody)

            // Assert
            #expect(fromFull == StickerContent(body: "Party parrot", info: info, url: url))
            #expect(fromBare == StickerContent(body: "party", info: MediaInfo(), url: url))
            #expect(fromEmptyBody.body == "party")
            #expect(Support.normalised(fromBare.jsonValue()) == (try Support.normalised(Support.parse(Self.bareSticker).value())))
        }
    }
}
