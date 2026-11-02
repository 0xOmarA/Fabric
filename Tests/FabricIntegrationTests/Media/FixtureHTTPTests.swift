import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Self-tests of FixtureHTTP (ES 1.13.5), the application service listener of the bridge tests and the page server of
/// tuwunel's URL previews: it reports only the test's own requests. No tuwunel starts; every wait is an answer or an
/// output line of the server.
@Suite(.scratchDirectory)
struct FixtureHTTPTests {
    /// A probe from a Fetch implementation of the server's own address (Node's `fetch`: `User-Agent: node`,
    /// `Sec-Fetch-Mode: cors`) and a probe naming `localhost`, as local processes send each new loopback port, are
    /// answered 421 and reported apart, while the requests the bridge tests read hold only the request with the
    /// registration's token. The probes ask for paths of their own, so a real probe of `GET /` cannot change them.
    @Test func strayProbesAreAnsweredWithoutBeingReportedAsForwardedRequests() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "appservice")
        try Data("{}".utf8).write(to: folder.appending(path: "own.json", directoryHint: .notDirectory))
        let server = try await FixtureHTTP.serve(folder)
        let url = try server.baseURL

        // Act
        let fetched = await StrayRequest.send(
            path: "/fetch-probe", authority: "127.0.0.1:\(server.port)", headers: StrayRequest.nodeFetch, to: url)
        let named = await StrayRequest.send(path: "/named-probe", authority: "localhost:\(server.port)", to: url)
        let own = try await HarnessHTTP(baseURL: url).send(RawAdminRequest(method: .get, path: "/own.json"), bearer: "hs-token")
        let reported = await server.process.output.firstLine { $0.contains("/own.json") }
        let requests = try server.requests()
        let strays = server.strays()
        await server.stop()

        // Assert
        #expect(fetched == .answered(status: 421))
        #expect(named == .answered(status: 421))
        #expect(own.status == 200)
        #expect(reported == .found(#"{"request": "/own.json", "authorization": "Bearer hs-token"}"#))
        #expect(requests == [FixtureRequest(target: "/own.json", authorization: "Bearer hs-token")])
        #expect(strays.filter { $0.hasSuffix("-probe") } == ["/fetch-probe", "/named-probe"])
    }
}
