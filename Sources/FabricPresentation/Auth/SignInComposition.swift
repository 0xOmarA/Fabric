package import FabricAccount
package import FabricCore
package import FabricRuntime
package import Foundation
internal import os

/// The production sign-in of one process (ES 1.4.3, EI 1.9): EI's `SignInFlows` over the process's one request
/// coordinator, the account's creation through `AccountCreation` with the app's store step (`AppStoreCreation`) and the
/// process's `CreationRecovery`, and the sign-in form's `SignInModel` over both, whose region pop-up starts at the region
/// of the locale the composition is given (DESIGN 3.22.5): the app passes its `InterfaceParts.locale` (the Mac's current
/// locale in production, a fixed one in tests), the test host a fixed one, so no sign-in reads the process's locale.
///
/// The app's `SignInSurface` builds its model here, and so does the test host's `signIn` control line, so a system test
/// signs in through exactly the model the window shows (PLAN section 0: capability tests through the production
/// composition). Every creation registers in the environment's `LiveCreations`, which the runtime's launch recovery
/// skips, so a sign-in started before the runtime (`--runtime held`) is never undone under it (PLAN W12.5 build note a).
///
/// ```swift
/// let signIn = SignInComposition(environment: environment, authenticator: authenticator, deviceName: "Fabric on Mac", locale: parts.locale) { key in await show(key) }
/// window.showForm(FormHosting.signIn(signIn.model, options: parts.displayOptions))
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

    /// The sign-in of `environment`'s process, opening browser sheets through `authenticator`, reading a typed number as
    /// dialled from `locale`'s region until the pop-up says otherwise (none when `locale` names no country), and
    /// reporting each created account to `created` before the form shows it signed in.
    package init(
        environment: RuntimeEnvironment, authenticator: any WebAuthenticator, deviceName: String, locale: Locale,
        created: @escaping @MainActor (AccountKey) async -> Void
    ) {
        let flows = SignInFlows(
            sender: environment.network.sender, authenticator: authenticator, channel: BuildIdentity.channel,
            estimate: ServerClockEstimate(time: environment.time), time: environment.time,
            devices: FileSignInDevices(file: environment.paths.signInDevices))
        let creation = AccountCreation(stores: AppStoreCreation(environment: environment), recovery: environment.creationRecovery)
        let completion = GrantCompletion(creation: creation, registry: environment.registry, queue: environment.guestUpgrades)
        let accounts = CreatedAccounts(completion: completion, created: created)
        backend = flows
        self.accounts = accounts
        model = SignInModel(
            backend: flows, accounts: accounts, deviceName: deviceName, time: environment.time, region: PhoneRegion(locale))
    }
}

/// The account creation of the sign-in and registration forms: EI's `AccountCreation` through `GrantCompletion` (a member
/// sign-in of a stored guest's user replaces the guest, EI 1.9), then the composition hears of the new account before
/// the form shows it signed in.
nonisolated private struct CreatedAccounts: AccountCompleting {
    /// The completion.
    let completion: GrantCompletion
    /// The composition's handler of a created account.
    let created: @MainActor (AccountKey) async -> Void

    /// Creates the account of `grant` and reports it.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        let account = try await completion.complete(grant)
        Log.launch.notice("an account was created by sign-in")
        await created(account)
        return account
    }
}
