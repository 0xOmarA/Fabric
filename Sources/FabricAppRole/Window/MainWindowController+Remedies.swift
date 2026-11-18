internal import FabricAPI
internal import FabricCore
package import FabricE2EE
internal import FabricPresentation
package import FabricUI
internal import AppKit
internal import os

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
            case .loaded(let overview), .failedKeeping(let overview, _):
                KeyStorageLaunchLine.logOnce(account: session.surface.key.rawValue, identity: overview.identity, recovery: overview.recovery, keys: overview.keyStorage)
                return Self.remedies(identity: overview.identity, recovery: overview.recovery, keys: overview.keyStorage)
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

/// One notice line per account and launch, once the account's security overview is read: whether the account has key
/// storage and whether this Mac holds its keys (the lead's decision of 2026-11-17, so the owner's next log answers for
/// certain why his history waits on other devices). It names no key, no user and no device: only states.
///
/// ```swift
/// KeyStorageLaunchLine.text(identity: .verified, recovery: .loaded(.notConfigured), keys: .noSecretStorage)
/// // "key storage at launch: none; this Mac's keys: not held (noSecretStorage); this Mac: verified"
/// ```
@MainActor
enum KeyStorageLaunchLine {
    /// The accounts whose line this launch wrote.
    private static var written: Set<String> = []

    /// Writes `account`'s line unless this launch wrote it; returns whether it wrote it.
    @discardableResult
    static func logOnce(account: String, identity: OwnIdentityState, recovery: SecretStorageState, keys: CryptoConfigurationVerdict) -> Bool {
        if case .loading = identity {
            return false
        }
        guard written.insert(account).inserted else {
            return false
        }
        Log.ui.notice("\(text(identity: identity, recovery: recovery, keys: keys), privacy: .public)")
        return true
    }

    /// The line.
    static func text(identity: OwnIdentityState, recovery: SecretStorageState, keys: CryptoConfigurationVerdict) -> String {
        let storage =
            switch recovery {
            case .loaded(.configured): "set up"
            case .loaded(.notConfigured): "none"
            case .notLoaded: "not read"
            }
        let held = keys == .consistent ? "held" : "not held"
        let mac =
            switch identity {
            case .verified: "verified"
            case .thisDeviceUnverified: "not verified"
            case .identityChanged: "identity changed"
            case .loading: "loading"
            case .noIdentity: "no identity"
            }
        return "key storage at launch: \(storage); this Mac's keys: \(held) (\(name(of: keys))); this Mac: \(mac)"
    }

    /// The verdict's case name, with nothing it carries.
    static func name(of keys: CryptoConfigurationVerdict) -> String {
        switch keys {
        case .loading: "loading"
        case .consistent: "consistent"
        case .noSecretStorage: "noSecretStorage"
        case .secretEncryptedWithNonDefaultKey: "secretEncryptedWithNonDefaultKey"
        case .crossSigningMissingFromSecretStorage: "crossSigningMissingFromSecretStorage"
        case .backupKeyMissingFromSecretStorage: "backupKeyMissingFromSecretStorage"
        case .backupKeyMismatchesBackupVersion: "backupKeyMismatchesBackupVersion"
        case .backupKeyNotHeld: "backupKeyNotHeld"
        case .publicKeysNotPublished: "publicKeysNotPublished"
        case .privateKeysMismatchPublished: "privateKeysMismatchPublished"
        case .secretAlsoEncryptedUnderOtherKeys: "secretAlsoEncryptedUnderOtherKeys"
        case .backupUntrusted: "backupUntrusted"
        case .backupDisabledByPreference: "backupDisabledByPreference"
        }
    }
}
