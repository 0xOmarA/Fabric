import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricTestScratchTesting
import Testing

/// A field's schema description keeps what its type tells the model (agent access 4.9, 5.1): the field's doc, then the
/// type's own description, so an `UntrustedText` field still says its text is data and an identifier field still says
/// it is a labelled identifier, which AA-G17's oracle reads from the listing.
@Suite(.scratchDirectory)
struct FieldDescriptionTests {
    /// An output with an untrusted text, an identifier and a number.
    private struct Described: SchemaObject, Hashable {
        /// A name.
        let name: UntrustedText
        /// A user.
        let user: UserId
        /// A count.
        let count: Int64

        /// The shape.
        static let shape = ObjectShape(
            Described.init, Field("name", \.name, doc: "Its name."), Field("user", \.user, doc: "Its user."), Field("count", \.count, doc: "Its count."))
    }

    /// The untrusted text's description is its doc and the fixed sentence of 4.9, the identifier's its doc and the
    /// labelled-identifier sentence, and the number's its doc alone.
    @Test func fieldDocsKeepTheirTypesDescription() throws {
        // Arrange
        let properties = try JSONDocument.parse(Array(Described.schema.value.encoded())).root.member("properties")

        // Act
        let name = try properties.member("name").decode(String.self, at: "description")
        let user = try properties.member("user").decode(String.self, at: "description")
        let count = try properties.member("count").decode(String.self, at: "description")

        // Assert
        #expect(name == "Its name. \(UntrustedText.fixedDescription)")
        #expect(user == "Its user. \(labelledIdentifierDescription)")
        #expect(count == "Its count.")
    }
}
