import FabricMCP
import Testing

extension FabricMCPSuite {
    /// The list methods' pages (agent access 7.1, CR-W12-112): `tools/list`, `resources/list` and
    /// `resources/templates/list` answer at most a page of entries and a `nextCursor` while more follow, and a cursor
    /// pages only the listing and the client it was given for.
    @Suite struct ListPagingTests {
        /// The identities of `count` listed tools.
        private static func names(_ count: Int) -> [String] {
            (0..<count).map { "tool_\($0)" }
        }

        /// Every page of `identities` for `viewer`, following each page's cursor, as lists of entries.
        private static func pages(of identities: [String], viewer: String, size: ListPageSize) throws -> [[String]] {
            var pages: [[String]] = []
            var cursor: String?
            repeat {
                let page = try ListPaging.page(identities, identities: identities, list: .tools, viewer: viewer, size: size, cursor: cursor)
                pages.append(page.entries)
                cursor = page.next
            } while cursor != nil && pages.count <= identities.count
            return pages
        }

        /// 120 tools page as 50, 50 and 20 at the agent's size and 8 at a time at the fixture host's, every tool once
        /// and in order, and the last page carries no cursor.
        @Test func listingPagesAtItsSizeAndEndsWithoutACursor() throws {
            // Arrange
            let tools = Self.names(120)

            // Act
            let standard = try Self.pages(of: tools, viewer: "client-a", size: .standard)
            let fixtures = try Self.pages(of: Self.names(17), viewer: "client-a", size: .fixtureCatalog)
            let short = try ListPaging.page(Self.names(3), identities: Self.names(3), list: .tools, viewer: "client-a", size: .fixtureCatalog, cursor: nil)

            // Assert
            #expect(standard.map(\.count) == [50, 50, 20])
            #expect(standard.flatMap { $0 } == tools)
            #expect(fixtures.map(\.count) == [8, 8, 1])
            #expect(fixtures.flatMap { $0 } == Self.names(17))
            #expect(short.entries == Self.names(3))
            #expect(short.next == nil)
        }

        /// The same listing for the same client gives the same cursors whenever it is read, so a cursor survives an
        /// agent restart, which keeps no state for it.
        @Test func sameListingGivesTheSameCursorAfterARestart() throws {
            // Arrange
            let tools = Self.names(20)
            let first = try ListPaging.page(tools, identities: tools, list: .tools, viewer: "client-a", size: .fixtureCatalog, cursor: nil)

            // Act
            let again = try ListPaging.page(tools, identities: tools, list: .tools, viewer: "client-a", size: .fixtureCatalog, cursor: nil)
            let second = try ListPaging.page(tools, identities: tools, list: .tools, viewer: "client-a", size: .fixtureCatalog, cursor: first.next)

            // Assert
            #expect(first.next != nil)
            #expect(again.next == first.next)
            #expect(second.entries == Array(tools[8..<16]))
        }

        /// A cursor pages nothing but the listing, list and client it was given for: a tampered one (a data character of
        /// its offset or digest changed), another client's, another list's, one into a listing that changed since (an
        /// entry renamed or narrowed) and text Fabric never gave are each `-32602`.
        @Test func cursorOfAnotherClientListOrListingIsInvalidParams() throws {
            // Arrange
            let tools = Self.names(20)
            let cursor = try #require(
                try ListPaging.page(tools, identities: tools, list: .tools, viewer: "client-a", size: .fixtureCatalog, cursor: nil).next)
            var characters = Array(cursor)
            characters[10] = characters[10] == "A" ? "B" : "A"
            let tampered = String(characters)
            var changed = tools
            changed[3] = "tool_3_narrowed"
            let attempts = [
                Attempt(identities: tools, list: .tools, viewer: "client-a", cursor: tampered),
                Attempt(identities: tools, list: .tools, viewer: "client-b", cursor: cursor),
                Attempt(identities: tools, list: .resources, viewer: "client-a", cursor: cursor),
                Attempt(identities: changed, list: .tools, viewer: "client-a", cursor: cursor),
                Attempt(identities: tools, list: .tools, viewer: "client-a", cursor: "page-2"),
                Attempt(identities: tools, list: .tools, viewer: "client-a", cursor: "c1." + cursor.dropFirst(3)),
            ]

            // Act
            let codes = attempts.map(\.refusal)

            // Assert
            #expect(codes == Array(repeating: RPCErrorCode.invalidParams, count: attempts.count))
        }
    }

    /// One read of a listing with a cursor, and the code it was refused with.
    private struct Attempt {
        /// The listing read.
        let identities: [String]
        /// The list method.
        let list: PagedList
        /// The client reading.
        let viewer: String
        /// The cursor sent.
        let cursor: String

        /// The fault's code, `nil` when the cursor paged.
        var refusal: RPCErrorCode? {
            do {
                _ = try ListPaging.page(identities, identities: identities, list: list, viewer: viewer, size: .fixtureCatalog, cursor: cursor)
                return nil
            } catch {
                return error.code
            }
        }
    }
}
