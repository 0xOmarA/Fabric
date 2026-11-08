import FabricProtocol
import Testing

extension FabricProtocolSuite {
    /// The tag namespaces of `tags.md` ("Room Tagging"): which names Fabric understands, which are user tags with
    /// which display name, and which it must ignore; and the 255-byte bound on a user tag Fabric writes.
    @Suite struct TagNameNamespaceTests {
        /// The three tags the spec defines for Fabric are understood as themselves.
        @Test func definedMatrixTagsAreUnderstood() {
            // Arrange
            let names = ["m.favourite", "m.lowpriority", "m.server_notice"]

            // Act
            let meanings = names.map { TagName(wireValue: $0).meaning }

            // Assert
            #expect(meanings == [.favourite, .lowPriority, .serverNotice])
        }

        /// Any other `m.*` name is ignored ("Clients must ignore any tags in this namespace they don't understand").
        @Test(arguments: ["m.unknown", "m.", "m.favourite.extra"])
        func otherMatrixTagsAreIgnored(name: String) {
            // Arrange
            let tag = TagName(wireValue: name)

            // Act
            let meaning = tag.meaning

            // Assert
            #expect(meaning == .ignored(.unknownMatrixTag))
        }

        /// `u.<name>` is a user tag shown as the part after `u.`, dots included; a bare `u.` shows nothing and is
        /// ignored.
        @Test func userNamespaceShowsThePartAfterThePrefix() {
            // Arrange
            let names = ["u.work", "u.a.b", "u.", "u.x"]

            // Act
            let meanings = names.map { TagName(wireValue: $0).meaning }

            // Assert
            #expect(meanings[0] == .user(UserTag(name: .unknown("u.work"), displayName: "work")))
            #expect(meanings[1] == .user(UserTag(name: .unknown("u.a.b"), displayName: "a.b")))
            #expect(meanings[2] == .ignored(.noDisplayName))
            #expect(meanings[3] == .user(UserTag(name: .unknown("u.x"), displayName: "x")))
        }

        /// A `tld.name.*` name is another client's namespace and is ignored; two segments, or empty leading
        /// segments, are not that form, so such a name is a user tag shown as written.
        @Test func otherClientNamespacesAreIgnoredAndBareNamesAreUserTags() {
            // Arrange
            let names = ["com.example.x", "org.matrix.msc.tag", "work", "work.home", ".x.y", "a..b", "Ünïcode tag"]

            // Act
            let meanings = names.map { TagName(wireValue: $0).meaning }

            // Assert
            #expect(meanings[0] == .ignored(.otherNamespace))
            #expect(meanings[1] == .ignored(.otherNamespace))
            #expect(meanings[2] == .user(UserTag(name: .unknown("work"), displayName: "work")))
            #expect(meanings[3] == .user(UserTag(name: .unknown("work.home"), displayName: "work.home")))
            #expect(meanings[4] == .user(UserTag(name: .unknown(".x.y"), displayName: ".x.y")))
            #expect(meanings[5] == .user(UserTag(name: .unknown("a..b"), displayName: "a..b")))
            #expect(meanings[6] == .user(UserTag(name: .unknown("Ünïcode tag"), displayName: "Ünïcode tag")))
        }

        /// A received name over 255 bytes breaks the spec's limit and is ignored; one of exactly 255 bytes is
        /// shown; the empty name shows nothing.
        @Test func receivedNamesOverTheByteLimitAndTheEmptyNameAreIgnored() {
            // Arrange
            let longest = "u." + String(repeating: "é", count: 126) + "x"
            let over = "u." + String(repeating: "é", count: 127)

            // Act
            let kept = TagName(wireValue: longest).meaning
            let dropped = TagName(wireValue: over).meaning
            let empty = TagName(wireValue: "").meaning

            // Assert
            #expect(longest.utf8.count == 255)
            #expect(over.utf8.count == 256)
            #expect(kept == .user(UserTag(name: .unknown(longest), displayName: String(longest.dropFirst(2)))))
            #expect(dropped == .ignored(.tooLong))
            #expect(empty == .ignored(.noDisplayName))
        }

        /// A user tag Fabric writes is `u.` and the display name, refused when empty or when the whole name would
        /// pass 255 bytes, and read back as the same display name.
        @Test func writtenUserTagsStayWithinTheByteLimit() throws {
            // Arrange
            let fits = String(repeating: "a", count: 253)
            let overflows = String(repeating: "a", count: 254)

            // Act
            let written = try UserTagName(displayName: fits)
            let tooLong = #expect(throws: UserTagNameError.self) { try UserTagName(displayName: overflows) }
            let empty = #expect(throws: UserTagNameError.self) { try UserTagName(displayName: "") }

            // Assert
            #expect(written.tag.wireValue == "u." + fits)
            #expect(written.tag.meaning == .user(UserTag(name: written.tag, displayName: fits)))
            #expect(tooLong == .tooLong(bytes: 256))
            #expect(empty == .empty)
        }
    }
}
