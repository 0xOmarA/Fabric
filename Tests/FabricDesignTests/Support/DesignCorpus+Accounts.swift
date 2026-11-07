import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// Row 1's two further Fabric accounts (DESIGN.md 5.2): `@noor:example.net` on another server and `@noorh:example.org`
/// on the same one, registered on their worlds and signed in through a production `SignInSurface` over the scene's
/// process, with the scene's browser, frames and locale, as the window's Add Account does. The registry then lists three
/// accounts, each owned by the runtime.
extension DesignCorpus {
    /// The further accounts: localpart, world and password.
    static let furtherAccounts: [(localpart: String, server: String)] = [("noor", DesignWorlds.other), ("noorh", DesignWorlds.home)]

    /// Registers and signs in each further account, settling until the registry holds it and the runtime owns it.
    func signInFurtherAccounts() async throws {
        guard let process = scene.composition.process, let window = scene.composition.window else {
            throw CorpusFailure.fabric("no process or window")
        }
        for account in Self.furtherAccounts {
            guard let world = scene.worlds.world(named: account.server) else {
                throw CorpusFailure.world("no world \(account.server)")
            }
            let password = "corpus-\(account.localpart)-\(account.server)-password"
            _ = try world.routes.register(account.localpart, password: password, displayName: CorpusPerson.noor.displayName)
            var created: [AccountKey] = []
            let surface = SignInSurface(process: process, sessions: scene.browser, scheduler: window.scheduler, locale: Locale(identifier: "en_US_POSIX")) { key in
                created.append(key)
            }
            surface.model.submitServer(world.baseURL)
            try await scene.settle("\(account.server)'s sign-in methods for \(account.localpart)") {
                if case .choosing = surface.model.state { true } else { false }
            }
            surface.model.signIn(user: "@\(account.localpart):\(account.server)", password: password)
            try await scene.settle("@\(account.localpart):\(account.server) created") { !created.isEmpty }
            let key = created[0]
            let coordinator = process.runtime.coordinator
            try await scene.settle("@\(account.localpart):\(account.server) owned") {
                if case .owning = await coordinator.state(of: key) { true } else { false }
            }
            manifest.expect(.account(try UserId("@\(account.localpart):\(account.server)")), for: .cast)
        }
        manifest.made(.furtherAccounts)
    }
}
