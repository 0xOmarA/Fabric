import FabricJSON
import FabricMCP
import FabricMCPRelay
import Testing

extension FabricMCPSuite {
    /// AA-T2: what every modern result carries (agent access 3.6).
    @Suite struct ResultEnvelopeTests {
        /// The params of a read of the fake handler's one resource.
        private static let accountsURI = #""uri":"fabric:"# + "//accounts\""

        /// Every modern result has `resultType` and `serverInfo`; discover and every list and read also have `ttlMs`
        /// and `cacheScope: private`; the icon appears only in discover; tools keep the handler's order; two listings
        /// are byte-identical; legacy results carry none of the modern members.
        @Test func everyResultCarriesResultTypeServerInfoAndCacheFields() async throws {
            // Arrange
            let requests: [(String, String, Bool)] = [
                ("server/discover", "", true), ("tools/list", "", true), ("resources/list", "", true),
                ("resources/templates/list", "", true), ("resources/read", Self.accountsURI, true),
                ("prompts/list", "", true), ("tools/call", #""name":"alpha""#, false),
            ]

            // Act
            let (modernLines, repeated) = try await withServer(RigClient()) { client in
                for (index, request) in requests.enumerated() {
                    client.send(modern(String(index + 1), request.0, request.1))
                }
                var lines: [ServerLine] = []
                for _ in requests {
                    if let line = await client.nextLine() {
                        lines.append(line)
                    }
                }
                client.send(modern("2", "tools/list"))
                let sorted = try lines.sorted { left, right in
                    try (left.json["id"]?.int64() ?? 0) < (right.json["id"]?.int64() ?? 0)
                }
                return (sorted, await client.nextLine())
            }
            let legacyLines = await withServer(RigClient()) { client in
                client.send(initialize("1", revision: "2025-11-25"))
                let initialized = await client.nextLine()
                client.send(legacy("2", "tools/list"))
                let listed = await client.nextLine()
                client.send(legacy("3", "tools/call", #"{"name":"alpha"}"#))
                return [initialized, listed, await client.nextLine()]
            }

            // Assert
            #expect(modernLines.count == requests.count)
            for (line, request) in zip(modernLines, requests) {
                let result = try line.json["result"]
                #expect(try result?["resultType"]?.string() == "complete", "\(request.0)")
                #expect(try result?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"]?.string() == "fabric", "\(request.0)")
                let scope = try result?["cacheScope"]?.string()
                let cached = result?["ttlMs"] != nil && scope == "private"
                #expect(cached == request.2, "\(request.0)")
                let icons = result?["_meta"]?["io.modelcontextprotocol/serverInfo"]?["icons"] != nil
                #expect(icons == (request.0 == "server/discover"), "\(request.0)")
            }
            #expect(try modernLines[0].json["result"]?["ttlMs"]?.int64() == 300_000)
            let names = try (modernLines[1].json["result"]?["tools"]?.elements() ?? []).map { try $0["name"]?.string() }
            #expect(names == ["zeta", "alpha", "mid"])
            #expect(repeated?.bytes == modernLines[1].bytes)
            #expect(try legacyLines.allSatisfy { line in
                let result = try line?.json["result"]
                return result?["resultType"] == nil && result?["ttlMs"] == nil && result?["_meta"] == nil
            })
            #expect(try legacyLines[0]?.json["result"]?["serverInfo"]?["icons"] != nil)
        }

        /// The tool listing changes nothing per connection: two connections get identical bytes.
        @Test func listingBytesAreTheSameOnEveryConnection() async throws {
            // Arrange
            let first = RigClient()
            let second = RigClient()

            // Act
            let a = await withServer(first) { client in
                client.send(modern("1", "tools/list"))
                return await client.nextLine()
            }
            let b = await withServer(second) { client in
                client.send(modern("1", "tools/list"))
                return await client.nextLine()
            }

            // Assert
            #expect(a?.bytes == b?.bytes)
            #expect(a != nil)
        }
    }
}
