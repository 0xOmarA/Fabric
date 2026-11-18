internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricPresentation

/// The guest control lines (EI 1.36, PN 4.4): a guest sign-in through the production sign-in model (`guestSignIn`), the
/// upgrade through the process runtime's `GuestUpgrade` (`upgradeGuest`, `finishGuestUpgrade`), and a guest's removal
/// through `GuestRemoval`, the entry the Accounts pane's model calls (`removeAccount`; the confirmation is answered as
/// `confirmation` without removing anything when `confirm` is false).
///
/// ```
/// {"cmd": "guestSignIn", "args": {"homeserver": "http://127.0.0.1:8448", "name": "Ada"}}
/// {"cmd": "upgradeGuest", "args": {"account": "…", "password": "…", "registrationToken": "…"}}
/// {"cmd": "finishGuestUpgrade", "args": {"account": "…", "password": "…"}}
/// {"cmd": "removeAccount", "args": {"account": "…", "leaveConversations": true, "confirm": true}}
/// ```
extension HostController {
    /// Continues as a guest named `name` at `homeserver`; answers the created account.
    func guestSignIn(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let homeserver = try arguments.required(String.self, "homeserver", of: "guestSignIn")
        let name = (try? arguments.decode(String.self, at: "name")) ?? ""
        switch await HostGuestSignIn.run(homeserver: homeserver, name: name, environment: environment.runtime) {
        case .signedIn(let account): return ["account": .string(account.rawValue)]
        case .stopped(let state): throw .hostFailure("the guest sign-in ended at \(state)")
        }
    }

    /// One upgrade attempt of a guest this host owns; answers the outcome's name.
    func upgradeGuest(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "upgradeGuest")
        let password = try arguments.required(String.self, "password", of: "upgradeGuest")
        let token = try? arguments.decode(String.self, at: "registrationToken")
        let outcome = await runtime.guestUpgrade(authenticator: HostGuestBrowser()).attempt(
            account, password: Passphrase(password), responder: HostUpgradeResponder(token: token))
        return ["outcome": .string(Self.name(of: outcome))]
    }

    /// "Finish creating your account" of an interrupted guest this host owns.
    func finishGuestUpgrade(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let account = try arguments.required(AccountKey.self, "account", of: "finishGuestUpgrade")
        let password = try arguments.required(String.self, "password", of: "finishGuestUpgrade")
        let outcome = await runtime.guestUpgrade(authenticator: HostGuestBrowser()).finish(account, password: Passphrase(password))
        return ["outcome": .string(String(describing: outcome))]
    }

    /// A guest's removal as the Accounts pane runs it (app only): the confirmation it shows, and with `confirm` the
    /// removal itself.
    func removeAccount(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        guard case .app = environment.options.role else {
            throw .hostFailure("only the app removes an account")
        }
        let account = try arguments.required(AccountKey.self, "account", of: "removeAccount")
        let leave = (try? arguments.decode(Bool.self, at: "leaveConversations")) ?? true
        let confirm = (try? arguments.decode(Bool.self, at: "confirm")) ?? true
        let removal = runtime.guestRemoval()
        let confirmation = await removal.confirmation(of: account)
        guard confirm else {
            return ["confirmation": .string(String(describing: confirmation))]
        }
        let outcome = await removal.remove(account, consent: DestructiveConsent(confirming: .account(account)), leaveConversations: leave)
        return ["confirmation": .string(String(describing: confirmation)), "outcome": .string(String(describing: outcome))]
    }

    /// The outcome's case name.
    private static func name(of outcome: GuestUpgradeOutcome) -> String {
        switch outcome {
        case .upgraded: "upgraded"
        case .upgradedOnNewDevice: "upgradedOnNewDevice"
        case .separateAccount: "separateAccount"
        case .notOffered: "notOffered"
        case .notUpgraded: "notUpgraded"
        case .continuityFailed: "continuityFailed"
        case .failed: "failed"
        }
    }
}

/// Drives the production `SignInModel` to a guest sign-in as the user does on the guest page.
@MainActor
enum HostGuestSignIn {
    /// Runs the guest sign-in through a fresh sheet of `environment`'s process.
    static func run(homeserver: String, name: String, environment: RuntimeEnvironment) async -> HostSignInOutcome {
        let signIn = SignInComposition(environment: environment, authenticator: HostGuestBrowser(), deviceName: SignInComposition.deviceName, locale: HostSignIn.locale,
            created: { _ in })
        let model = signIn.model
        model.submitServer(homeserver)
        let methods = await settled(model)
        guard case .choosing(let options, _) = methods, options.guest else {
            return .stopped(String(describing: methods))
        }
        model.continueAsGuest(name: name)
        let end = await settled(model)
        guard case .signedIn(let account) = end else {
            return .stopped(String(describing: end))
        }
        return .signedIn(account)
    }

    /// The model's state once no task of the sheet runs any more.
    private static func settled(_ model: SignInModel) async -> SignInState {
        while true {
            let state = model.state
            switch state {
            case .discovering, .working:
                await model.change(from: state)
            case .askingServer, .confirmingServer, .choosing, .showingDeviceGrant, .registrationRequested, .signedIn:
                return state
            }
        }
    }
}

/// The host has no browser.
private struct HostGuestBrowser: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// Answers the upgrade's UIA stages with the line's registration token, or cancels.
private struct HostUpgradeResponder: UIAResponder {
    /// The token, `nil` to cancel.
    let token: String?

    /// The answer.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        token.map(UIAAnswer.registrationToken) ?? .cancel
    }
}
