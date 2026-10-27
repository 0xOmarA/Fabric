import FabricAPI
import FabricCore
import FabricNet
import Foundation
import Testing

/// What reaches the wire for the writes the spec gives no request body: every `POST` and `PUT` but the
/// uploads and the logout pair must carry a (potentially empty) JSON object (client-server-api/_index.md:31-43).
struct EmptyObjectBodyTests {
    /// `POST /rooms/{roomId}/forget` leaves the production coordinator with the bytes `{}` and
    /// `Content-Type: application/json`.
    @Test func forgetRoomGoesOutAsAnEmptyJSONObject() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { _ in .emptyObject })

        // Act
        _ = try await fixture.coordinator.send(ForgetRoom(roomId: try RoomId("!r:s")), scope: fixture.scope, options: fixture.options())
        let request = try #require(fixture.transport.requests.first)

        // Assert
        #expect(request.url.path() == "/_matrix/client/v3/rooms/%21r%3As/forget")
        #expect(request.body == .bytes(Array("{}".utf8)))
        #expect(request.headers.filter { $0.name == "Content-Type" }.map(\.value) == ["application/json"])
    }

    /// `POST /_matrix/media/v1/create` leaves the production coordinator with the bytes `{}` and
    /// `Content-Type: application/json`.
    @Test func createContentGoesOutAsAnEmptyJSONObject() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { _ in
            .respond(status: 200, headers: ["Content-Type": "application/json"], body: Array(#"{"content_uri":"mxc:\/\/s\/m"}"#.utf8))
        })

        // Act
        _ = try await fixture.coordinator.send(CreateContent(), scope: fixture.scope, options: fixture.options())
        let request = try #require(fixture.transport.requests.first)

        // Assert
        #expect(request.url.path() == "/_matrix/media/v1/create")
        #expect(request.body == .bytes(Array("{}".utf8)))
        #expect(request.headers.filter { $0.name == "Content-Type" }.map(\.value) == ["application/json"])
    }

    /// `POST /logout` stays bodiless, one of the spec's listed exceptions: no bytes and no `Content-Type`.
    @Test func logoutGoesOutWithoutABody() async throws {
        // Arrange
        let fixture = try CoordinatorFixture(responder: { _ in .emptyObject })

        // Act
        _ = try await fixture.coordinator.send(Logout(), scope: fixture.scope, options: fixture.options())
        let request = try #require(fixture.transport.requests.first)

        // Assert
        #expect(request.body == TransportBody.none)
        #expect(request.headers.filter { $0.name == "Content-Type" }.isEmpty)
    }
}
