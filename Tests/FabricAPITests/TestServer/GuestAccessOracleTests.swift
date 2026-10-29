import FabricAPI
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// `GuestAccessOracle`: the guest list of the spec copy's `guest_access.md`, resolved through the OpenAPI files, with
/// the prose's restrictions and the versions entries were added in.
@Suite(.scratchDirectory)
struct GuestAccessOracleTests {
    /// The list holds exactly the module's 26 operations, in its order, each resolved to the OpenAPI template of its
    /// anchor (the room-preview `GET /events`, not the deprecated one of the same path).
    @Test func specListGivesGuestsExactlyTheModulesOperations() throws {
        // Arrange
        let spec = try SpecFixtures.specDirectory()

        // Act
        let oracle = try GuestAccessOracle(specRoot: spec)

        // Assert
        let v3 = "/_matrix/client/v3"
        let expected = [
            "GET \(v3)/rooms/{roomId}/state", "GET \(v3)/rooms/{roomId}/context/{eventId}",
            "GET \(v3)/rooms/{roomId}/event/{eventId}", "GET \(v3)/rooms/{roomId}/state/{eventType}/{stateKey}",
            "GET \(v3)/rooms/{roomId}/messages", "GET \(v3)/rooms/{roomId}/members", "GET \(v3)/rooms/{roomId}/initialSync",
            "GET \(v3)/sync", "GET \(v3)/events", "GET /_matrix/client/v1/media/download/{serverName}/{mediaId}",
            "GET /_matrix/client/v1/media/download/{serverName}/{mediaId}/{fileName}",
            "GET /_matrix/client/v1/media/thumbnail/{serverName}/{mediaId}", "POST \(v3)/rooms/{roomId}/join",
            "POST \(v3)/rooms/{roomId}/leave", "PUT \(v3)/rooms/{roomId}/send/{eventType}/{txnId}",
            "PUT \(v3)/rooms/{roomId}/state/{eventType}/{stateKey}", "PUT \(v3)/sendToDevice/{eventType}/{txnId}",
            "PUT \(v3)/profile/{userId}/{keyName}", "DELETE \(v3)/profile/{userId}/{keyName}", "GET \(v3)/devices",
            "GET \(v3)/devices/{deviceId}", "PUT \(v3)/devices/{deviceId}", "GET \(v3)/account/whoami",
            "POST \(v3)/keys/upload", "POST \(v3)/keys/query", "POST \(v3)/keys/claim",
        ]
        #expect(oracle.entries.map { "\($0.method.rawValue) \($0.template)" } == expected)
        #expect(oracle.entries.filter { $0.restriction.requiredQuery == ["room_id"] }.map(\.template) == ["\(v3)/events"])
    }

    /// The profile entries are restricted to the display name: a guest may write and delete `displayname`, not
    /// `avatar_url`.
    @Test func displayNameIsTheOnlyProfileFieldAGuestMayWrite() throws {
        // Arrange
        let oracle = try GuestAccessOracle(specRoot: SpecFixtures.specDirectory())
        let newest = SpecVersion(major: 1, minor: 16)
        let profile = "/_matrix/client/v3/profile/%40g%3Aexample.org"

        // Act
        let name = oracle.allows(.put, profile + "/displayname", query: [], advertising: newest)
        let deleteName = oracle.allows(.delete, profile + "/displayname", query: [], advertising: newest)
        let avatar = oracle.allows(.put, profile + "/avatar_url", query: [], advertising: newest)

        // Assert
        #expect(name)
        #expect(deleteName)
        #expect(!avatar)
    }

    /// `GET /events` is listed only as room previews use it, with `room_id`.
    @Test func eventStreamIsListedOnlyForARoomPreview() throws {
        // Arrange
        let oracle = try GuestAccessOracle(specRoot: SpecFixtures.specDirectory())
        let version = SpecVersion(major: 1, minor: 12)

        // Act
        let preview = oracle.allows(.get, "/_matrix/client/v3/events", query: [QueryItem(name: "room_id", value: "!r")], advertising: version)
        let stream = oracle.allows(.get, "/_matrix/client/v3/events", query: [], advertising: version)

        // Assert
        #expect(preview)
        #expect(!stream)
    }

    /// An entry added in a version is listed only on a server advertising that version or a newer one: room members
    /// from v1.1, authenticated media from v1.12, deleting the display name from v1.16; entries listed from the start
    /// are listed at v1.0.
    @Test func entriesAreListedFromTheVersionThatAddedThem() throws {
        // Arrange
        let oracle = try GuestAccessOracle(specRoot: SpecFixtures.specDirectory())
        let members = "/_matrix/client/v3/rooms/%21r/members"
        let media = "/_matrix/client/v1/media/download/example.org/abc"
        let name = "/_matrix/client/v3/profile/%40g%3Aexample.org/displayname"
        func allowed(_ method: HTTPMethod, _ path: String, _ minor: Int) -> Bool {
            oracle.allows(method, path, query: [], advertising: SpecVersion(major: 1, minor: minor))
        }

        // Act
        let listed = [
            allowed(.get, members, 0), allowed(.get, members, 1), allowed(.get, media, 11), allowed(.get, media, 12),
            allowed(.delete, name, 15), allowed(.delete, name, 16), allowed(.get, "/_matrix/client/v3/sync", 0),
        ]

        // Assert
        #expect(listed == [false, true, false, true, false, true, true])
    }

    /// A state write with an empty state key (no trailing segment) is listed from v1.2, and an `r0` path is read as
    /// `v3`; a path with an extra segment is not listed.
    @Test func stateWriteWithAnEmptyStateKeyAndR0PathsAreListed() throws {
        // Arrange
        let oracle = try GuestAccessOracle(specRoot: SpecFixtures.specDirectory())
        let version = SpecVersion(major: 1, minor: 2)

        // Act
        let empty = oracle.allows(.put, "/_matrix/client/v3/rooms/%21r/state/m.room.name", query: [], advertising: version)
        let r0 = oracle.allows(.get, "/_matrix/client/r0/sync", query: [], advertising: version)
        let extra = oracle.allows(.get, "/_matrix/client/v3/sync/extra", query: [], advertising: version)

        // Assert
        #expect(empty)
        #expect(r0)
        #expect(!extra)
    }

    /// A list link whose anchor names no operation of the OpenAPI files is refused, naming the anchor.
    @Test func linkThatNamesNoOperationIsRefused() throws {
        // Arrange
        let spec = try TestScratch.newFolder(named: "spec")
        let modules = spec.appending(path: "content/client-server-api/modules", directoryHint: .isDirectory)
        let api = spec.appending(path: "data/api/client-server", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: api, withIntermediateDirectories: true)
        try "#### Client behaviour\n\n* [GET /sync](#get_matrixclientv3sync)\n* [GET /gone](#get_matrixclientv3gone)\n\n#### Server\n"
            .write(to: modules.appending(path: "guest_access.md"), atomically: true, encoding: .utf8)
        try "paths:\n  \"/sync\":\n    get:\n      operationId: sync\nservers:\n  - url: x\n    variables:\n      basePath:\n        default: /_matrix/client/v3\n"
            .write(to: api.appending(path: "sync.yaml"), atomically: true, encoding: .utf8)

        // Act
        let outcome = Result { () throws(GuestAccessOracleError) in try GuestAccessOracle(specRoot: spec) }

        // Assert
        #expect(throws: GuestAccessOracleError.unresolvedLink(anchor: "get_matrixclientv3gone")) { try outcome.get() }
    }
}
