import FabricJSON
import FabricMCP
import FabricMCPRelay
import Foundation
import Testing

extension FabricMCPSuite {
    /// AA-T12 for the legacy subscription bound (agent access 12.2: 32 per legacy session).
    @Suite struct LegacySubscriptionBoundTests {
        /// A legacy `resources/subscribe` of the test URI numbered `uri`.
        private static func subscribe(_ id: Int, uri: Int) -> String {
            legacy(String(id), "resources/subscribe", #"{"uri":"fabric://n/\#(uri)"}"#)
        }

        /// A legacy session takes 32 distinct subscriptions; the 33rd distinct URI is refused with `-32602`, while
        /// subscribing again to a URI it already holds is still answered, since it adds nothing.
        @Test func thirtyThirdLegacySubscriptionIsRefused() async throws {
            // Arrange
            let client = RigClient()
            let bound = MCPLimits.standard.legacySubscriptions

            // Act
            let answers = await withServer(client) { client in
                client.send(initialize("0", revision: "2025-11-25"))
                _ = await client.nextLine()
                client.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
                var answers: [ServerLine?] = []
                for index in 0..<bound {
                    client.send(Self.subscribe(index + 1, uri: index))
                    answers.append(await client.nextLine())
                }
                client.send(Self.subscribe(100, uri: bound))
                answers.append(await client.nextLine())
                client.send(Self.subscribe(101, uri: 0))
                answers.append(await client.nextLine())
                return answers
            }

            // Assert
            let accepted = try answers.prefix(bound).filter { try $0?.json["result"] != nil }.count
            #expect(accepted == 32)
            #expect(try answers[bound]?.json["error"]?["code"]?.int64() == -32602)
            #expect(try answers[bound + 1]?.json["result"] != nil)
        }
    }
}
