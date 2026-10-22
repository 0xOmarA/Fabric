import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNet
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import Testing

/// The support document read through the process's own coordinator (`support.yaml`; DC 9.9): the account's directory
/// reader, built as `AccountSurface` builds it, asks `/.well-known/matrix/support` of the hostname of the user's server
/// name, not of the client API base URL the account is registered with, and sends it without the account's token.
///
/// The scene's account is `@me:fabric.test` on the base URL `https://offline.invalid`, the shape of a delegated server;
/// the wire records each URL and credential exactly as the coordinator built them.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(1)))
struct SupportContactsCompositionTests {
    /// The support read goes to `https://fabric.test/.well-known/matrix/support` with no `Authorization`, and the
    /// contacts it answers come back.
    @Test func supportIsReadAnonymouslyFromTheServerNameHost() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 0)
        open.scene.transport.answer(
            .get, "/.well-known/matrix/support", status: 200,
            body: #"{"contacts":[{"email_address":"admin@fabric.test","role":"m.role.admin"}]}"#)
        let sender = try #require(open.composition.process?.environment.network.sender)
        let device = OwnDevice(user: open.account.userId, device: open.account.deviceId, account: open.account.key)
        let reader = DirectoryReader(device: device, sender: sender)

        // Act
        let support = try await reader.supportContacts()
        let urls = open.scene.transport.urls.filter { $0.hasSuffix("/.well-known/matrix/support") }
        let credentials = open.scene.transport.requests(.get, "/.well-known/matrix/support").map(\.authorization)
        await open.close()

        // Assert
        #expect(support.contacts == [SupportContact(role: .administrator, user: nil, email: "admin@fabric.test")])
        #expect(urls == ["https://fabric.test/.well-known/matrix/support"])
        #expect(credentials == [.none])
    }
}
