import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// Untrusted media metadata (ES 1.5.5, C93): a malformed declaration is told apart from an absent one,
    /// never fails the message and is kept verbatim.
    @Suite struct MediaMetadataTests {
        /// Decodes `info` as the `info` member of an image message and returns the message.
        private func imageMessage(info: String) throws -> RoomMessageContent {
            let text = #"{"msgtype":"m.image","body":"cat.png","url":"mxc://example.org/abc","info":\#(info)}"#
            return try RoomMessageContent(json: Support.parse(text))
        }

        /// The decoded info object of an image message.
        private func decodedInfo(_ info: String) throws -> MediaInfo {
            let message = try imageMessage(info: info)
            guard case .image(let media) = message.kind, let info = media.info else {
                throw SupportError.unreadableOutput("no info in \(message)")
            }
            return info
        }

        /// A string, a float, zero, a negative number, an out-of-range number or a single side each make
        /// the size invalid, and the message and its body still decode.
        @Test(arguments: [
            #"{"w":"640","h":480}"#, #"{"w":640.5,"h":480}"#, #"{"w":0,"h":480}"#, #"{"w":-4,"h":480}"#,
            #"{"w":32769,"h":480}"#, #"{"w":640}"#, #"{"h":480}"#, #"{"w":null,"h":480}"#, #"{"w":1e3,"h":480}"#,
        ])
        func malformedMediaInfoDecodesAsDeclaredInvalid(info: String) throws {
            // Arrange
            let text = info

            // Act
            let decoded = try decodedInfo(text)
            let message = try imageMessage(info: text)

            // Assert
            #expect(decoded.size == .invalid)
            #expect(message.body == "cat.png")
        }

        /// Sizes inside the range decode as valid with both sides, whatever else the info holds.
        @Test func wellFormedSizeDecodesAsValidWithBothSides() throws {
            // Arrange
            let text = #"{"w":32768,"h":1,"mimetype":"image/jpeg","size":31037,"is_animated":false}"#

            // Act
            let info = try decodedInfo(text)

            // Assert
            #expect(info.size == .valid(try PixelSize(width: 32768, height: 1)))
            #expect(info.byteCount == .valid(try ByteCount(31037)))
            #expect(info.mimeType == .hint(try MIMEType("image/jpeg")))
            #expect(info.isAnimated == false)
            #expect(info.duration == .absent)
        }

        /// An info object with none of the members declares nothing, which is not the same as declaring
        /// something unusable.
        @Test func absentDeclarationsAreAbsentNotInvalid() throws {
            // Arrange
            let text = "{}"

            // Act
            let info = try decodedInfo(text)

            // Assert
            #expect(info.size == .absent)
            #expect(info.byteCount == .absent)
            #expect(info.mimeType == .absent)
            #expect(info.duration == .absent)
        }

        /// A byte count must be an integer in `0...2^53 - 1`; a string `"123"`, a negative number and a
        /// larger number are invalid.
        @Test(arguments: [#"{"size":"123"}"#, #"{"size":-1}"#, #"{"size":9007199254740992}"#, #"{"size":1.5}"#])
        func invalidByteCountDecodesAsInvalid(info: String) throws {
            // Arrange
            let text = info

            // Act
            let decoded = try decodedInfo(text)

            // Assert
            #expect(decoded.byteCount == .invalid)
        }

        /// A duration is whole milliseconds up to one day; a longer one, a negative one and a string are
        /// invalid, and the limits themselves are valid.
        @Test func durationOutsideOneDayDecodesAsInvalid() throws {
            // Arrange
            let texts = [
                #"{"duration":86400001}"#, #"{"duration":-1}"#, #"{"duration":"5"}"#, #"{"duration":86400000}"#,
                #"{"duration":0}"#,
            ]

            // Act
            let durations = try texts.map { try decodedInfo($0).duration }

            // Assert
            #expect(
                durations == [
                    .invalid, .invalid, .invalid, .valid(try MediaDuration(milliseconds: 86_400_000)),
                    .valid(try MediaDuration(milliseconds: 0)),
                ])
        }

        /// A MIME type is a hint only when it is `type/subtype`; text without a slash, an empty type and a
        /// number are invalid, and parameters are accepted.
        @Test func mimeTypeThatIsNotATypeDecodesAsInvalid() throws {
            // Arrange
            let texts = [
                #"{"mimetype":"notamime"}"#, #"{"mimetype":"/png"}"#, #"{"mimetype":5}"#, #"{"mimetype":"a/b/c"}"#,
                #"{"mimetype":"text/plain; charset=utf-8"}"#, #"{"mimetype":"IMAGE/PNG"}"#,
            ]

            // Act
            let mimeTypes = try texts.map { try decodedInfo($0).mimeType }

            // Assert
            #expect(
                mimeTypes == [
                    .invalid, .invalid, .invalid, .invalid, .hint(try MIMEType("text/plain; charset=utf-8")),
                    .hint(try MIMEType("IMAGE/PNG")),
                ])
            #expect(try MIMEType("IMAGE/PNG").essence == "image/png")
        }

        /// Every unusable declaration stays in the info object's extensions, so the message re-encodes with
        /// the sender's own bytes for it.
        @Test func invalidDeclarationsSurviveReencoding() throws {
            // Arrange
            let text = #"{"w":"640","h":480,"size":"123","duration":-5,"mimetype":"nope","org.example.blur":"abc"}"#

            // Act
            let info = try decodedInfo(text)
            let encoded = Support.normalised(info.jsonValue())

            // Assert
            #expect(try encoded == Support.normalised(Support.parse(text).value()))
            #expect(info.size == .invalid)
            #expect(info.extensions["org.example.blur"] == "abc")
        }

        /// A thumbnail's own declarations are checked the same way, and an encrypted thumbnail wins over a
        /// plain one.
        @Test func thumbnailInfoIsCheckedAndEncryptedThumbnailWins() throws {
            // Arrange
            let text = """
                {"thumbnail_url":"mxc://example.org/plain","thumbnail_info":{"w":0,"h":10,"size":12},
                 "thumbnail_file":{"v":"v2","url":"mxc://example.org/enc","key":{"alg":"A256CTR","k":"a"},
                 "iv":"b","hashes":{"sha256":"c"}}}
                """

            // Act
            let info = try decodedInfo(text)

            // Assert
            #expect(info.thumbnailInfo?.size == .invalid)
            #expect(info.thumbnailInfo?.byteCount == .valid(try ByteCount(12)))
            guard case .encrypted(let file)? = info.thumbnailSource else {
                Issue.record("expected the encrypted thumbnail, got \(String(describing: info.thumbnailSource))")
                return
            }
            #expect(file.url.rawValue == "mxc://example.org/enc")
        }

        /// A `url` that is not an `mxc://` URI makes the message a message without a source, not a
        /// malformed one, so its body stays readable.
        @Test func nonMxcUrlLeavesMessageWithoutSource() throws {
            // Arrange
            let text = Self.fileMessageWithWebUrl

            // Act
            let message = try RoomMessageContent(json: Support.parse(text))

            // Assert
            guard case .file(let media) = message.kind else {
                Issue.record("expected m.file, got \(message.kind)")
                return
            }
            #expect(media.source == nil)
            #expect(message.body == "report.pdf")
            #expect(message.extensions["url"] == .string(Self.webUrl))
        }

        /// The address of the file in the message below, which is a web URL, not a content URI.
        private static let webUrl = "https:" + "//example.org/report.pdf"

        /// A file message whose `url` is a web URL.
        private static let fileMessageWithWebUrl =
            #"{"msgtype":"m.file","body":"report.pdf","url":"\#(webUrl)"}"#
    }
}
