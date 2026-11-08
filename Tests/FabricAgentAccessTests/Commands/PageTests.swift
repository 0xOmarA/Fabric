import CryptoKit
import FabricAPI
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Page cursors and paged tools (agent access 4.8, 7.1): the framework adds `cursor` and `limit`, seals the position
/// with the call's filters under the account's token key, and stops a page at the result budget with the cursor of
/// the last item kept; a cursor of another client, account, tool or set of filters, or a tampered one, is
/// `cursor_invalid`.
@Suite(.scratchDirectory)
struct PageTests {
    /// A server with the paged test tool for alice's client and for another client on her account.
    private static func server(_ world: CommandWorld) throws -> AccessServer {
        let other = ClientKey(sha256Digest: Array(repeating: 9, count: 32))
        let grant = AccessGrant(client: other, account: AccessWorld.aliceKey, user: AccessWorld.alice, scope: .read, consentedClasses: [.read], generation: 1)
        return world.server(
            try AccessCatalog { NumberPages.self },
            standings: [
                "approved": AccessWorld.approved([AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)]),
                "other": ApprovedClient(key: other, grants: [grant], name: "Test Client").map(ClientStanding.approved) ?? .notApproved(other),
            ], facts: FixedFacts(accounts: [:], rooms: [:]))
    }

    /// The numbers of a page.
    private static func numbers(_ outcome: CallOutcome) -> [Int64] {
        guard case .array(let items)? = outcome.value(at: "numbers") else {
            return []
        }
        return items.compactMap { item in
            guard case .object(let object) = item, case .number(let number)? = object["value"] else {
                return nil
            }
            return try? number.int64()
        }
    }

    /// The `next_cursor` of a page.
    private static func cursor(_ outcome: CallOutcome) -> String? {
        guard case .string(let text)? = outcome.value(at: "next_cursor") else {
            return nil
        }
        return text
    }

    /// Ten numbers in pages of the default four list every number once, in order, each page but the last with a
    /// cursor, and the last with none.
    @Test func pagesListEveryNumberOnceAcrossPages() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        var arguments = #"{"from":0,"count":10}"#
        var pages: [[Int64]] = []
        var cursors: [String?] = []

        // Act
        for _ in 0..<3 {
            let page = await server.callTool(try AccessWorld.call("number_pages", arguments), for: AccessWorld.peer())
            pages.append(Self.numbers(page))
            cursors.append(Self.cursor(page))
            arguments = #"{"from":0,"count":10,"cursor":"\#(Self.cursor(page) ?? "")"}"#
        }

        // Assert
        #expect(pages == [[0, 1, 2, 3], [4, 5, 6, 7], [8, 9]])
        #expect(cursors.map { $0 != nil } == [true, true, false])
        await world.finish()
    }

    /// A cursor used by another client, with other filters, or with one character of its ciphertext changed is
    /// `cursor_invalid`, never another page. The changed character is the ninth, inside the ciphertext: the last
    /// character of base64url may carry spare bits a decoder drops, so changing it may change nothing.
    @Test func cursorOfAnotherClientOrFiltersOrChangedCiphertextIsInvalid() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let first = await server.callTool(try AccessWorld.call("number_pages", #"{"from":0,"count":10}"#), for: AccessWorld.peer())
        let cursor = try #require(Self.cursor(first))
        let position = cursor.index(cursor.startIndex, offsetBy: 8)
        let tampered = String(cursor[..<position]) + (cursor[position] == "A" ? "B" : "A") + String(cursor[cursor.index(after: position)...])

        // Act
        let codes = [
            await server.callTool(
                try AccessWorld.call("number_pages", #"{"from":0,"count":10,"cursor":"\#(cursor)"}"#), for: AccessWorld.peer("other", connection: 2)
            ).errorCode,
            await server.callTool(try AccessWorld.call("number_pages", #"{"from":1,"count":10,"cursor":"\#(cursor)"}"#), for: AccessWorld.peer()).errorCode,
            await server.callTool(try AccessWorld.call("number_pages", #"{"from":0,"count":10,"cursor":"\#(tampered)"}"#), for: AccessWorld.peer()).errorCode,
        ]

        // Assert
        #expect(codes == ["cursor_invalid", "cursor_invalid", "cursor_invalid"])
        await world.finish()
    }

    /// A page whose items would pass the 48,000-character budget stops at the last item that fits, at least one, and
    /// its cursor starts the next page at the first item left out.
    @Test func pageStopsAtTheResultLimitWithTheCursorOfTheLastItemKept() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let wide = #"{"from":0,"count":5,"width":15000,"limit":5}"#

        // Act
        let first = await server.callTool(try AccessWorld.call("number_pages", wide), for: AccessWorld.peer())
        let next = await server.callTool(
            try AccessWorld.call("number_pages", #"{"from":0,"count":5,"width":15000,"limit":5,"cursor":"\#(Self.cursor(first) ?? "")"}"#),
            for: AccessWorld.peer())

        // Assert
        #expect(Self.numbers(first) == [0, 1, 2])
        #expect(Self.numbers(next) == [3, 4])
        #expect(Self.cursor(next) == nil)
        await world.finish()
    }

    /// `limit` above the tool's maximum is `invalid_argument` at `/limit`, and the listed schema states the tool's own
    /// bounds and default for it beside `cursor`.
    @Test func limitFollowsTheToolsPageSize() async throws {
        // Arrange
        let world = CommandWorld()
        let server = try Self.server(world)
        let catalog = try AccessCatalog { NumberPages.self }

        // Act
        let tooMany = await server.callTool(try AccessWorld.call("number_pages", #"{"from":0,"count":10,"limit":11}"#), for: AccessWorld.peer())
        let schema = try #require(catalog.tool(named: "number_pages")?.descriptor.inputSchema)

        // Assert
        #expect(tooMany.errorCode == "invalid_argument")
        #expect(tooMany.errorMember("path") == "/limit")
        guard case .object(let root) = schema, case .object(let properties)? = root["properties"], case .object(let limit)? = properties["limit"] else {
            Issue.record("number_pages lists no limit")
            return
        }
        #expect(limit["minimum"] == 1)
        #expect(limit["maximum"] == 10)
        #expect(limit["default"] == 4)
        #expect(properties["cursor"] != nil)
        await world.finish()
    }

    /// A token opens only for the client, account and use it was sealed for: another client's key, another account's
    /// keys or another tool's use is `cursor_invalid`.
    @Test func tokenIsBoundToClientAccountAndTool() async throws {
        // Arrange
        let keys = try await FixedKeys().keys(for: AccessWorld.aliceKey)
        let tokens = AccessTokens(client: AccessWorld.client, account: AccessWorld.aliceKey, keys: keys)
        let sealed = try tokens.seal(NumberPosition(next: 3), for: .pageCursor("number_pages")).text
        let otherClient = AccessTokens(client: ClientKey(sha256Digest: Array(repeating: 9, count: 32)), account: AccessWorld.aliceKey, keys: keys)
        let otherAccount = AccessTokens(client: AccessWorld.client, account: AccessWorld.bobKey, keys: try await FixedKeys().keys(for: AccessWorld.bobKey))

        // Act
        let opened = try tokens.open(sealed, as: NumberPosition.self, for: .pageCursor("number_pages"))
        let refusals = [
            Result { () throws(ToolError) in try otherClient.open(sealed, as: NumberPosition.self, for: .pageCursor("number_pages")) },
            Result { () throws(ToolError) in try otherAccount.open(sealed, as: NumberPosition.self, for: .pageCursor("number_pages")) },
            Result { () throws(ToolError) in try tokens.open(sealed, as: NumberPosition.self, for: .pageCursor("other_pages")) },
        ]

        // Assert
        let errors: [ToolError] = refusals.compactMap { result -> ToolError? in
            guard case .failure(let error) = result else {
                return nil
            }
            return error
        }
        #expect(opened == NumberPosition(next: 3))
        #expect(errors == [ToolError.cursorInvalid, ToolError.cursorInvalid, ToolError.cursorInvalid])
    }
}
