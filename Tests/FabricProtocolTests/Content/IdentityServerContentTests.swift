import FabricJSON
import FabricProtocol
import Foundation
import Testing

/// `m.identity_server` account data (client-server-api "Identity server account data"): a missing `base_url` (use the
/// default), an explicit `null` (no identity server, every identity feature off) and a URL text are three different
/// settings, and each encodes back to what it decoded from.
struct IdentityServerContentTests {
    /// `{}` is unset, `{"base_url": null}` disabled, a string names a server and a number is malformed; each re-encodes
    /// to the same members, the `null` included, and unknown members survive.
    @Test func identityServerContentKeepsNullApartFromAbsent() throws {
        // Arrange
        let texts = [#"{}"#, #"{"base_url":null}"#, "{\"base_url\":\"https://id.example\"}", #"{"base_url":7,"org.example.x":true}"#]

        // Act
        let contents = try texts.map { try IdentityServerContent(json: try JSONDocument.parse(Array($0.utf8)).root) }
        let encoded = contents.map { String(decoding: $0.jsonValue().encoded(), as: UTF8.self) }

        // Assert
        #expect(contents.map(\.setting) == [.unset, .disabled, .server("https://id.example"), .malformed(.number(JSONNumber(Int64(7))))])
        #expect(encoded == texts)
        #expect(contents[3].extensions["org.example.x"] == .bool(true))
    }

    /// Writing the disabled setting puts an explicit `null`, never leaves the key out, so other clients read "none"
    /// rather than "use the default".
    @Test func disabledSettingWritesAnExplicitNull() throws {
        // Arrange
        let disabled = IdentityServerContent(setting: .disabled)
        let unset = IdentityServerContent(setting: .unset)

        // Act
        let disabledText = String(decoding: disabled.jsonValue().encoded(), as: UTF8.self)
        let unsetText = String(decoding: unset.jsonValue().encoded(), as: UTF8.self)

        // Assert
        #expect(disabledText == #"{"base_url":null}"#)
        #expect(unsetText == "{}")
    }
}
