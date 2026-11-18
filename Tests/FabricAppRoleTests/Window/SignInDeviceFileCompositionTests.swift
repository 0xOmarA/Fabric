import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The app's sign-in keeps each server's attempt device in its folder's `sign-in-devices.json` (lead's order
/// sign-in-finish-is-single-use): the device an attempt of an earlier run kept, whose end was unknown, is the one the next
/// run's sign-in names, so a session the server made for it is replaced; the file forgets it once that sign-in finished.
/// Weaker oracle for the server: the scene's wire answers discovery and `POST /login` as a homeserver would.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignInDeviceFileCompositionTests {
    /// An earlier run left `KEPTDEVICE` kept for the server; this run's password sign-in through the production
    /// composition names it in `POST /login`, and afterwards the file keeps nothing for the server.
    @Test func theSignInOfALaterRunNamesTheDeviceAnEarlierRunKept() async throws {
        // Arrange
        let scene = try AppScene()
        SignInCompositionTests.scriptHomeserver(on: scene.transport, flows: #"[{"type":"m.login.password"}]"#)
        let homeserver = try HomeserverURL(validating: SignInCompositionTests.server)
        FileSignInDevices(file: scene.paths.signInDevices).remember(try DeviceId("KEPTDEVICE"), on: homeserver)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signIn = try #require(composition.signIn)
        signIn.model.submitServer(SignInCompositionTests.server)
        await scene.settle { if case .discovering = signIn.model.state { false } else { true } }

        // Act
        signIn.model.signIn(user: "me", password: "secret")
        await scene.settle { composition.window?.session != nil || SignInCompositionTests.hasStopped(signIn.model.state) }
        let logins = scene.transport.requests(.post, "/_matrix/client/v3/login")
        let left = FileSignInDevices(file: scene.paths.signInDevices).device(on: homeserver)
        let end = await scene.quit(composition, run: run)

        // Assert
        let named = try logins.map { try JSONDocument.parse($0.body).root.decode(String.self, at: "device_id") }
        #expect(named == ["KEPTDEVICE"])
        #expect(left == nil)
        #expect(end == .quit)
    }
}
