package import FabricAccount
package import FabricCore
package import FabricRuntime
internal import os

/// The production sign-in of one process (ES 1.4.3, EI 1.9): EI's `SignInFlows` over the process's one request
/// coordinator, the account's creation through `AccountCreation` with the app's store step (`AppStoreCreation`) and the
/// process's `CreationRecovery`, and the sign-in form's `SignInModel` over both.
///
/// The app's `SignInSurface` builds its model here, and so does the test host's `signIn` control line, so a system test
/// signs in through exactly the model the window shows (PLAN section 0: capability tests through the production
/// composition). Every creation registers in the environment's `LiveCreations`, which the runtime's launch recovery
/// skips, so a sign-in started before the runtime (`--runtime held`) is never undone under it (PLAN W12.5 build note a).
///
/// ```swift
/// let signIn = SignInComposition(environment: environment, authenticator: authenticator, deviceName: "Fabric on Mac") { key in await show(key) }
/// window.showForm(FormHosting.signIn(signIn.model))
/// ```
package struct SignInComposition {
    /// The device name the server lists for a Mac signed in by Fabric.
    package static let deviceName = "Fabric on Mac"

    /// The executor of every sign-in method.
    package let backend: any SignInBackend
    /// Creates the account of an issued session and reports it.
    package let accounts: any AccountCompleting
    /// The sign-in form's model.
    package let model: SignInModel

    /// The sign-in of `environment`'s process, opening browser sheets through `authenticator` and reporting each created
    /// account to `created` before the form shows it signed in.
    package init(
        environment: RuntimeEnvironment, authenticator: any WebAuthenticator, deviceName: String,
        created: @escaping @MainActor (AccountKey) async -> Void
    ) {
        let flows = SignInFlows(
            sender: environment.network.sender, authenticator: authenticator, channel: BuildIdentity.channel,
            estimate: ServerClockEstimate(time: environment.time), time: environment.time)
        let creation = AccountCreation(stores: AppStoreCreation(environment: environment), recovery: environment.creationRecovery)
        let accounts = CreatedAccounts(creation: creation, created: created)
        backend = flows
        self.accounts = accounts
        model = SignInModel(backend: flows, accounts: accounts, deviceName: deviceName)
    }
}

/// The account creation of the sign-in and registration forms: EI's `AccountCreation`, then the composition hears of
/// the new account before the form shows it signed in.
nonisolated private struct CreatedAccounts: AccountCompleting {
    /// The creation.
    let creation: AccountCreation
    /// The composition's handler of a created account.
    let created: @MainActor (AccountKey) async -> Void

    /// Creates the account of `session` and reports it.
    func complete(_ session: SignedInSession) async throws(AccountCreationFailure) -> AccountKey {
        let account = try await creation.complete(session)
        Log.launch.notice("an account was created by sign-in")
        await created(account)
        return account
    }
}
