import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// The `m.call.*` contents (spec `voip_events.md`, ES 5.1): a `version` written as a string or a number
    /// and invites without a party ID.
    @Suite struct CallContentTests {
        /// An invite content with the given `version` literal.
        private func invite(version: String, extra: String = "") throws -> CallInviteContent {
            let text =
                #"{"call_id":"c1","version":\#(version),"lifetime":60000,"offer":{"type":"offer","sdp":"v=0"}\#(extra)}"#
            return try CallInviteContent(json: Support.parse(text))
        }

        /// The string `"1"`, the number 1 and any other version are the current protocol, only the number 0
        /// is the legacy one, and each re-encodes as it was written.
        @Test func inviteVersionVariantsDecodeOnce() throws {
            // Arrange
            let literals = [#""1""#, "1", "0", #""0""#, "2", #""org.example""#]

            // Act
            let invites = try literals.map { try invite(version: $0) }

            // Assert
            #expect(invites.map(\.identity.version.protocolLevel) == [.current, .current, .legacy, .current, .current, .current])
            #expect(invites.map { String(decoding: $0.identity.version.jsonValue().encoded(), as: UTF8.self) } == literals)
        }

        /// A version that is neither a string nor a number is not a version, so the content fails to decode.
        @Test(arguments: ["true", "null", "{}", "[]"])
        func versionThatIsNeitherStringNorNumberFailsTheContent(literal: String) throws {
            // Arrange
            let version = literal

            // Act
            let failure = #expect(throws: JSONDecodingError.self) { try invite(version: version) }

            // Assert
            #expect(failure?.path == [.key("version")])
        }

        /// An invite without `party_id`, as version 0 clients send it, decodes with no party and
        /// re-encodes without one.
        @Test func inviteWithoutPartyIdDecodesWithoutParty() throws {
            // Arrange
            let text = #"{"call_id":"c1","version":0,"lifetime":60000,"offer":{"type":"offer","sdp":"v=0"}}"#

            // Act
            let content = try CallInviteContent(json: Support.parse(text))

            // Assert
            #expect(content.identity.partyId == nil)
            #expect(content.identity.callId.rawValue == "c1")
            #expect(content.lifetime == 60_000)
            #expect(Support.normalised(content.jsonValue()) == (try Support.normalised(Support.parse(text).value())))
        }

        /// A hangup without a reason, as version 0 allows, decodes, and a reason Fabric does not know is
        /// kept.
        @Test func hangupReasonIsOptionalAndOpen() throws {
            // Arrange
            let withoutReason = #"{"call_id":"c1","version":"1"}"#
            let unknownReason = #"{"call_id":"c1","version":"1","reason":"org.example.reason"}"#

            // Act
            let absent = try CallHangupContent(json: Support.parse(withoutReason))
            let unknown = try CallHangupContent(json: Support.parse(unknownReason))

            // Assert
            #expect(absent.reason == nil)
            #expect(unknown.reason == .unknown("org.example.reason"))
            #expect(unknown.jsonValue() == (try Support.parse(unknownReason).value()))
        }

        /// Stream metadata keeps its streams in order, treats a stream of an unknown purpose as known data
        /// and refuses a stream without a purpose.
        @Test func streamMetadataKeepsOrderAndUnknownPurposes() throws {
            // Arrange
            let text = """
                {"s2":{"purpose":"m.screenshare","audio_muted":true},"s1":{"purpose":"m.usermedia"},
                 "s3":{"purpose":"org.example.purpose"}}
                """

            // Act
            let metadata = try StreamMetadata(json: Support.parse(text))

            // Assert
            #expect(metadata.streams.map(\.streamId) == ["s2", "s1", "s3"])
            #expect(metadata.streams.map(\.purpose) == [.screenShare, .userMedia, .unknown("org.example.purpose")])
            #expect(metadata.streams[0].audioMuted == true)
            #expect(throws: JSONDecodingError.self) { try StreamMetadata(json: Support.parse(#"{"s":{}}"#)) }
        }

        /// The end-of-candidates marker, an empty candidate, decodes as a candidate, and a candidate batch
        /// keeps the members Fabric does not model.
        @Test func candidateBatchKeepsEmptyCandidateAndExtraMembers() throws {
            // Arrange
            let text = """
                {"call_id":"c1","version":"1","party_id":"p","candidates":[
                 {"candidate":"candidate:1 1 UDP 1 1.2.3.4 5 typ host","sdpMid":"0","sdpMLineIndex":0,"usernameFragment":"u"},
                 {"candidate":""}]}
                """

            // Act
            let batch = try CallCandidatesContent(json: Support.parse(text))

            // Assert
            #expect(batch.candidates.map(\.candidate) == ["candidate:1 1 UDP 1 1.2.3.4 5 typ host", ""])
            #expect(batch.candidates[0].sdpMLineIndex == 0)
            #expect(batch.candidates[0].extensions["usernameFragment"] == "u")
            #expect(Support.normalised(batch.jsonValue()) == (try Support.normalised(Support.parse(text).value())))
        }
    }
}
