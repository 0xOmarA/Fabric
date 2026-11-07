import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestServer
import Foundation

/// The corpus parts made only in scenes of their own (`RowPart.coverage`'s `ownScene`): row 19's "This Mac isn't
/// verified", which needs Noor's identity published before Fabric signs in, and row 21's sign-in variants, each a
/// scene's own sign-in. Each records its parts and expectations and settles until Fabric's store and registry hold
/// them. Row 20's large account is W14.17b's, built once per process on `DesignCorpusTemplate` (CR-W14-63).
extension DesignCorpus {
    /// Row 19: another device of Noor's, her first one on `example.org`, uploads its keys and publishes her cross-signing
    /// identity, signing itself, before Fabric signs in; Fabric's device then finds an identity that has not verified it.
    static func publishNoorsIdentity(in scene: DesignScene) async throws {
        let other = try InProcessPeer(connection: scene.worlds.org.server, account: scene.noorAccount)
        try await other.uploadKeys(oneTimeKeys: oneTimeKeys)
        try await other.publishCrossSigning()
    }

    /// Row 19's unverified Mac, once Fabric signed in after `publishNoorsIdentity(in:)`: Fabric reads an identity that has
    /// not verified its device, and it stays so once the composition rests, since only the user can verify it (a state
    /// passed through on the way to a silent bootstrap is not this one).
    func seedUnverifiedMac() async throws -> CorpusManifest {
        manifest.expect(.ownDeviceUnverified, for: .health)
        manifest.made(.macNotVerified)
        let settled = try await settledOwnScene("row 19's unverified Mac in Fabric's store")
        await scene.rest()
        return settled
    }

    /// Row 21's `variant`, once the scene signed in through it: the registry holds the account, owned by the runtime.
    func seedSignIn(_ variant: SignInVariant) async throws -> CorpusManifest {
        manifest.expect(.account(session.surface.account.userId), for: .signInVariants)
        manifest.made(variant.part)
        return try await settledOwnScene("row 21's \(variant) account owned")
    }

    /// Settles until Fabric meets every expectation of the manifest; the manifest.
    private func settledOwnScene(_ what: String) async throws -> CorpusManifest {
        let manifest = manifest
        let session = session
        let scene = scene
        do {
            try await scene.settle(what) { (try? await CorpusPresence.unmet(manifest, in: session, scene: scene).isEmpty) ?? false }
        } catch DesignSceneFailure.rested {
            throw CorpusFailure.unmet("\(try await CorpusPresence.unmet(manifest, in: session, scene: scene))")
        }
        return manifest
    }
}
