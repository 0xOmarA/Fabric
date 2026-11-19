internal import FabricAccount
internal import FabricCore
internal import FabricStore
internal import os

/// What a press on a sign-out notice's button does (EI 1.11, H-4): Stop Trying on a sign-out Fabric keeps trying ends
/// the attempt and destroys its kept tokens; Dismiss on a notice that only informs removes it.
enum SignOutNoticeActions {
    /// Acts on `account`'s notice as it was drawn (`kind`), through the process's logout journal.
    static func act(on account: AccountKey, kind: SignOutNoticeKind, journal: RegistryJournalRunner) async {
        switch kind {
        case .stillTrying:
            switch await journal.stopTrying(account) {
            case .stopped, .notTrying:
                return
            case .notNow(let wait):
                Log.identity.error("Stop Trying could not end the server logout now: \(cases: wait)")
            }
        case .gaveUp, .couldNotTry, .notFromThisMac:
            do throws(StoreFailure) {
                try await journal.dismissNotice(account)
            } catch {
                Log.identity.error("the sign-out notice could not be dismissed: \(cases: error)")
            }
        }
    }
}
