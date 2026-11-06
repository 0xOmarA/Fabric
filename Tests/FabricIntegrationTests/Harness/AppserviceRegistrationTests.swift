import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing
@testable import FabricTestHarness

/// The application service registration's user namespace (ES 1.13.1): what the relations interop variant installs
/// so its scenario can send events as the room's users with a chosen `origin_server_ts`.
@Suite(.scratchDirectory)
struct AppserviceRegistrationTests {
    /// A registration that shares the users matching a regex writes one non-exclusive entry in `namespaces.users`,
    /// the regex as a quoted YAML string whose backslash is escaped, and keeps the alias and room namespaces empty.
    @Test func sharedUserNamespaceRendersOneNonExclusiveRegexEntry() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "instance")
        let registration = AppserviceRegistration(
            id: "massager", url: try #require(URL(string: "http://127.0.0.1:9")), protocols: [], users: .shared(regex: #"@.*:fabric\.test"#))
        let configuration = TuwunelConfiguration(
            configuration: ServerConfiguration(appservice: .registered(registration)), directory: directory, port: nil, registrationToken: "t")

        // Act
        let files = configuration.files

        // Assert
        #expect(files.map(\.location) == [directory.appending(path: "appservices/massager.yaml", directoryHint: .notDirectory)])
        #expect(
            files.map(\.text) == [
                #"""
                id: "massager"
                url: "http://127.0.0.1:9"
                as_token: "fabric-test-as-token"
                hs_token: "fabric-test-hs-token"
                sender_localpart: "fixturebridge"
                rate_limited: false
                protocols: []
                namespaces:
                  users: [{"exclusive": false, "regex": "@.*:fabric\\.test"}]
                  aliases: []
                  rooms: []

                """#
            ])
    }
}
