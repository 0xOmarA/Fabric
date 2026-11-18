import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// Row 1's two further Fabric accounts (DESIGN.md 5.2): `@noor:example.net` on another server and `@noorh:example.org`
/// on the same one, registered on their worlds and signed in through a production `SignInSurface` over the scene's
/// process, with the scene's browser, frames and locale, as the window's Add Account does. The surface is built inside a
/// scene operation (`DesignScene.addSignIn()`), so its sign-in and the account's creation are work the scene's rest
/// waits for. The registry then lists three accounts, each owned by the runtime.
extension DesignCorpus {
    /// The further accounts.
    static let furtherAccounts = [FurtherAccount(localpart: "noor", server: DesignWorlds.other), FurtherAccount(localpart: "noorh", server: DesignWorlds.home)]

    /// Registers and signs in each further account, settling until its surface shows it signed in and the runtime owns
    /// it.
    func signInFurtherAccounts() async throws {
        guard let process = scene.composition.process else {
            throw CorpusFailure.fabric("no process")
        }
        for account in Self.furtherAccounts {
            guard let world = scene.worlds.world(named: account.server) else {
                throw CorpusFailure.world("no world \(account.server)")
            }
            let password = "corpus-\(account.localpart)-\(account.server)-password"
            _ = try world.routes.register(account.localpart, password: password, displayName: CorpusPerson.noor.displayName)
            let surface = try await scene.addSignIn()
            let model = surface.model
            model.submitServer(world.baseURL)
            try await scene.settleMethods(of: model, "\(account.server)'s sign-in methods for \(account.localpart)")
            model.signIn(user: "@\(account.localpart):\(account.server)", password: password)
            try await scene.settle("@\(account.localpart):\(account.server) created") {
                if case .signedIn = model.state { true } else { false }
            }
            guard case .signedIn(let key) = model.state else {
                throw CorpusFailure.fabric("@\(account.localpart):\(account.server) not signed in: \(model.state)")
            }
            let coordinator = process.runtime.coordinator
            try await scene.settle("@\(account.localpart):\(account.server) owned") {
                if case .owning = await coordinator.state(of: key) { true } else { false }
            }
            manifest.expect(.account(try UserId("@\(account.localpart):\(account.server)")), for: .cast)
        }
        manifest.made(.furtherAccounts)
    }
}

/// One of row 1's further accounts: its localpart and the world it is registered on.
struct FurtherAccount: Sendable {
    /// The localpart.
    let localpart: String
    /// The world's server name.
    let server: String
}
