package import FabricAccount
package import FabricCore
internal import Observation

/// The sheet of a retired session, the device-revoked case first (ES 1.4.2, 1.8.11; C59).
///
/// It offers three things: sign in again (a new device, whose store salvages the old inbound sessions, EI 1.11),
/// keep the old store for history (dismiss), or remove it. Removal takes two steps, a request and a confirmation,
/// and only the confirmation constructs the `DestructiveConsent` the logout journal needs (backbone 5.4). Dismissing
/// the sheet, closing it with Escape or asking to sign in again constructs nothing and calls nothing, so the store
/// and the Keychain stay byte-identical (`dismissingDeviceRevokedSheetDeletesNothing`). This file is on
/// `scripts/consent-allowlist.txt` for that one construction (lint L5).
///
/// ```swift
/// sheet.requestRemoval()          // shows the confirmation
/// await sheet.confirmRemoval()    // the consent exists only here
/// sheet.dismiss()                 // keeps everything
/// ```
package final class RetiredSessionSheet: Observable {
    /// The retired account.
    package let account: AccountKey
    /// Where a confirmed removal goes.
    private let removal: any SessionRemoval
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The sheet's step.
    private var storedStep = RetiredSheetStep.offering

    /// The sheet of `account`.
    package init(account: AccountKey, removal: any SessionRemoval) {
        self.account = account
        self.removal = removal
    }

    /// The sheet's step.
    package var step: RetiredSheetStep {
        registrar.access(self, keyPath: \.step)
        return storedStep
    }

    /// The choices the sheet shows at its first step.
    package var choices: [RetiredSessionChoice] {
        [.signInWithNewDevice, .keepForHistory, .removeLocalData]
    }

    /// Closes the sheet keeping the store for history; nothing is constructed or called.
    package func dismiss() {
        guard case .offering = storedStep else {
            return
        }
        move(to: .closed(.keptForHistory))
    }

    /// Closes the sheet asking for a sign-in with a new device; the old store stays as it is.
    package func signInAgain() {
        guard case .offering = storedStep else {
            return
        }
        move(to: .closed(.signInRequested))
    }

    /// Shows the removal confirmation.
    package func requestRemoval() {
        guard case .offering = storedStep else {
            return
        }
        move(to: .confirmingRemoval)
    }

    /// Leaves the confirmation without removing anything.
    package func cancelRemoval() {
        guard case .confirmingRemoval = storedStep else {
            return
        }
        move(to: .offering)
    }

    /// The user confirmed the removal: the only construction of the consent, handed to the logout journal.
    package func confirmRemoval() async {
        guard case .confirmingRemoval = storedStep else {
            return
        }
        move(to: .removing)
        let consent = DestructiveConsent(confirming: .account(account))
        do throws(LogoutStartFailure) {
            try await removal.removeRetiredSession(account, consent: consent)
            move(to: .closed(.removalStarted))
        } catch {
            move(to: .removalFailed(error))
        }
    }

    /// Moves to `step`.
    private func move(to step: RetiredSheetStep) {
        registrar.withMutation(of: self, keyPath: \.step) {
            storedStep = step
        }
    }
}

/// The steps of the retired-session sheet.
package enum RetiredSheetStep: Equatable {
    /// The three choices are shown.
    case offering
    /// The removal confirmation is shown.
    case confirmingRemoval
    /// The confirmed removal is being started.
    case removing
    /// The journal refused to start; nothing was removed.
    case removalFailed(LogoutStartFailure)
    /// The sheet closed.
    case closed(RetiredSheetClosure)
}

/// How the retired-session sheet closed.
package enum RetiredSheetClosure: Equatable {
    /// Dismissed; the store stays for history.
    case keptForHistory
    /// The user asked to sign in with a new device.
    case signInRequested
    /// The confirmed removal entered the logout journal.
    case removalStarted
}

/// A choice of the retired-session sheet.
package enum RetiredSessionChoice: Equatable {
    /// Sign in again with a new device.
    case signInWithNewDevice
    /// Keep the old store for its history.
    case keepForHistory
    /// Remove the old store (confirmed in a second step).
    case removeLocalData
}

/// Where a confirmed removal of a retired session goes: EI's logout journal, which removes local data under the
/// consent (EI 1.11).
nonisolated package protocol SessionRemoval: Sendable {
    /// Enters the logout journal for `account` with the user's consent.
    func removeRetiredSession(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure)
}

/// The production removal: the process's `RegistryJournalRunner`.
nonisolated package struct JournalSessionRemoval: SessionRemoval {
    /// The logout journal.
    private let journal: RegistryJournalRunner

    /// A removal through `journal`.
    package init(journal: RegistryJournalRunner) {
        self.journal = journal
    }

    /// Enters the journal; the registry row moves to `loggingOut(.stoppingOwners)`.
    package func removeRetiredSession(_ account: AccountKey, consent: DestructiveConsent) async throws(LogoutStartFailure) {
        _ = try await journal.beginLogout(account, consent: consent)
    }
}
