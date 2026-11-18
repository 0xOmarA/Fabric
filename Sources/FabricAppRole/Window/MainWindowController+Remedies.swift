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
    /// verified once cross-signed; neither while it is loading or there is no identity. Key storage only once read as
    /// configured and while this Mac's keys are not all held (`consistent`): with them held, the recovery key brings
    /// nothing, and the backup is already read for each missing key.
    package static func remedies(identity: OwnIdentityState, recovery: SecretStorageState, keys: CryptoConfigurationVerdict = .loading) -> UndecryptableRemedies {
        let thisMac: UndecryptableRemedies.ThisMac =
            switch identity {
            case .verified: .verified
            case .thisDeviceUnverified(let options): options.verifiers.isEmpty ? .unknown : .unverified
            case .identityChanged: .unverified
            case .loading, .noIdentity: .unknown
            }
        let keyStorage = if case .loaded(.configured) = recovery, keys != .consistent { true } else { false }
        let noKeyStorage = if case .loaded(.notConfigured) = recovery { true } else { false }
        return UndecryptableRemedies(thisMac: thisMac, keyStorage: keyStorage, noKeyStorage: noKeyStorage)
    }
}
