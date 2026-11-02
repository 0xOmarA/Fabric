import FabricJSON
import FabricProtocol
import Testing

/// `m.room.server_acl` read with the schema's defaults (W1.1, R003; `m.room.server_acl.yaml`): a list with entries that
/// are not strings keeps its strings, mistyped members read as absent, and encoding writes the content back as it came.
struct ServerACLContentTests {
    /// `{"allow":["good.org",5],"deny":"x","allow_ip_literals":"false"}` decodes to allow `["good.org"]` with deny and the
    /// flag absent, and encodes to the same object, each key once.
    @Test func mixedListKeepsItsStringsAndRoundTripsVerbatim() throws {
        // Arrange
        let text = #"{"allow":["good.org",5],"deny":"x","allow_ip_literals":"false"}"#

        // Act
        let content = try ServerACLContent(json: try JSONDocument.parse(Array(text.utf8)).root)
        let encoded = content.jsonValue()

        // Assert
        #expect(content.allow == ["good.org"])
        #expect(content.deny == nil)
        #expect(content.allowIPLiterals == nil)
        #expect(encoded == .object(["allow": ["good.org", 5], "deny": "x", "allow_ip_literals": "false"]))
    }

    /// Well-typed members encode as typed members, with unknown keys after them.
    @Test func wellTypedContentEncodesItsMembers() throws {
        // Arrange
        let text = #"{"deny":["evil.org"],"x":1,"allow":["*"],"allow_ip_literals":false}"#

        // Act
        let content = try ServerACLContent(json: try JSONDocument.parse(Array(text.utf8)).root)

        // Assert
        #expect(content.allow == ["*"])
        #expect(content.deny == ["evil.org"])
        #expect(content.allowIPLiterals == false)
        #expect(content.jsonValue() == .object(["allow_ip_literals": false, "allow": ["*"], "deny": ["evil.org"], "x": 1]))
    }
}
