import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricTestServer
import Testing

/// `M_UNKNOWN` is read by its HTTP status (client-server API `_index.md`, "Standard error response"; ES 1.3.4,
/// CR-W3-12) where it decides what the server facts record: the production coordinator and classifier over an
/// in-process server.
struct UnknownErrorFactsTests {
    /// A fact endpoint the server answers `404 M_UNKNOWN` is one the server does not serve: the job records the
    /// never-known media configuration `confirmedAbsent`, as for `404 M_NOT_FOUND`, instead of leaving it unknown,
    /// while the facts the server served are known.
    @Test func serverFactAnswered404UnknownIsConfirmedAbsent() async throws {
        // Arrange
        let wire = try InProcessWire.make(account: try AccountKey("0b0c0b0c0b0c0b0c0b0c0b0c0b0c0b0c"))
        wire.server.answerAlways(RequestPattern(.get, "/_matrix/client/versions"), with: .response(.ok(["versions": ["v1.11"]])))
        wire.server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/capabilities"), with: .response(.ok(["capabilities": [:]])))
        wire.answerAlways(RequestPattern(.get, "/_matrix/client/v1/auth_metadata"), status: 404, errcode: "M_UNRECOGNIZED")
        wire.answerAlways(RequestPattern(.get, "/_matrix/client/v1/media/config"), status: 404, errcode: "M_UNKNOWN")

        // Act
        let update = await ServerFactsJob(sender: wire.coordinator).refresh(account: wire.account, previous: .neverFetched, trace: .random())

        // Assert
        #expect(update.values.mediaConfig.map(\.uploadSize) == .confirmedAbsent)
        #expect(update.values.versions.map(\.versions) == .known(["v1.11"]))
        #expect(wire.server.count(matching: RequestPattern(.get, "/_matrix/client/v1/media/config")) == 1)
    }
}
