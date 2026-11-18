internal import FabricAPI
package import FabricE2EE
internal import FabricPresentation
package import FabricUI
internal import AppKit

/// What the shown account has that could bring the key of a message this Mac cannot decrypt, which the timeline's
/// unreadable rows and the Mentions list's name at once (`UndecryptableText`): this Mac's standing and whether the account has key storage, read
/// from the account's security overview and followed as it changes. A guest has neither remedy.
///
/// The overview's reads (the account's keys, key storage, verification flows, devices) are not on the launch's fixed
/// list of statements before the first frame (ES-B1), so the window follows them only once the launch's first frame is
/// drawn (`launchFrameDrawn()`), and an account shown later at once; until then an unreadable row names no remedy
/// (`.unknown`).
extension MainWindowController {
    /// Follows `session`'s security overview while it is the shown account's, telling the timeline its remedies; before
    /// the launch's first frame is drawn it does nothing.
    func followUndecryptableRemedies(of session: AccountSession) {
        guard launchFrameShown, self.session === session else {
            return
        }
        let security = session.settings.security
        let capabilities = session.capabilities
        let remedies = withObservationTracking {
            () -> UndecryptableRemedies in
            guard capabilities.current.tokenAccess == .member else {
                return .unknown
            }
            switch security.content {
            case .loaded(let overview), .failedKeeping(let overview, _): return Self.remedies(identity: overview.identity, recovery: overview.recovery, keys: overview.keyStorage)
            case .loading, .failed: return .unknown
            }
        } onChange: { [weak self, weak session] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak session] in
                    guard let self, let session else {
                        return
                    }
                    self.followUndecryptableRemedies(of: session)
                }
            }
        }
        timeline.undecryptableRemedies = remedies
        mentionsList?.undecryptableRemedies = remedies
    }

    /// The remedies of an account whose identity reads `identity`, whose key storage reads `recovery` and whose keys this
    /// Mac holds as `keys` says: this Mac can be verified while another device can verify it or its identity changed;
    /// verified once cross-signed; neither while it is loading or there is no identity. Key storage is a remedy only where
    /// the recovery key brings message keys: recovery set up and the verdict `backupKeyNotHeld` (a trusted backup whose
    /// key is in key storage and not held here), the one the foot's line uses too. Any other verdict (no backup key in
    /// storage, an untrusted or turned-off backup, a key that opens no version, the identity's repairs, still loading)
    /// would offer Restore from Recovery Key… for a restore that brings nothing (the review of 2026-11-18,
    /// .build/reviews/unreadable-remedies-on-sso.md, finding 1).
    package static func remedies(identity: OwnIdentityState, recovery: SecretStorageState, keys: CryptoConfigurationVerdict = .loading) -> UndecryptableRemedies {
        let thisMac: UndecryptableRemedies.ThisMac =
            switch identity {
            case .verified: .verified
            case .thisDeviceUnverified(let options): options.verifiers.isEmpty ? .unknown : .unverified
            case .identityChanged: .unverified
            case .loading, .noIdentity: .unknown
            }
        let keyStorage = if case .loaded(.configured) = recovery, keys == .backupKeyNotHeld { true } else { false }
        let noKeyStorage = if case .loaded(.notConfigured) = recovery { true } else { false }
        return UndecryptableRemedies(thisMac: thisMac, keyStorage: keyStorage, noKeyStorage: noKeyStorage)
    }
}
