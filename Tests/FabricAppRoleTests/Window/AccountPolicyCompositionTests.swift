import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import Foundation
import Testing

/// The account-management policy through the composed window (owner decision 15, EI 1.34 "Account management policy"):
/// the shown account's settings read the policy of the account's own server, over the stored facts the owner's operations
/// read, with a fact the store lacks read from the server once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountPolicyCompositionTests {
    /// The settings' account-management policy reads the shown account's server: an OAuth server's account actions go
    /// to its page, signing out everywhere on the device list it lists and deactivation on the page itself, which does
    /// not list that action; a legacy server's answer would have made them native.
    @Test func settingsPolicyOfAnOAuthAccountRoutesAccountActionsToItsPage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 200, body: SettingsCompositionTests.managedMetadata)
        let permissions = open.session.settings.serverPermissions

        // Act
        let policy = await permissions.policy(trace: TraceID.random())
        await open.close()

        // Assert
        #expect(policy.signOutEverywhere == .accountManagement(try #require(URL(string: "https://offline.invalid/manage?action=org.matrix.devices_list"))))
        #expect(policy.deactivation == .accountManagement(try #require(URL(string: "https://offline.invalid/manage"))))
        #expect(policy.passwordChange == .accountManagement(try #require(URL(string: "https://offline.invalid/manage"))))
    }
}

/// The answers of a server's `/auth_metadata` the settings tests script.
extension SettingsCompositionTests {
    /// `GET /auth_metadata`.
    static let authMetadataPath = "/_matrix/client/v1/auth_metadata"

    /// A legacy server's answer: it does not serve the endpoint, so it has no OAuth 2.0 API.
    static let noOAuth = #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#
}
