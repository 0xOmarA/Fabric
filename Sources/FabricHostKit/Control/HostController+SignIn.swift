internal import FabricAccount
internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricPresentation
internal import Foundation

/// The `signIn` control line: the user's password sign-in through the production sign-in model, the one the app's
/// window shows (`SignInComposition`, ES 1.4.3, EI 1.9). Discovery, the password login and the account's creation
/// (`AccountCreation` with the app's store step, its crash points and `CreationRecovery` after a failure) run exactly as
/// they do in the app, so a system test reaches account creation and its recovery only through production code.
///
/// ```
/// {"cmd": "signIn", "args": {"homeserver": "http://127.0.0.1:8448", "user": "alice", "password": "…"}}
/// ← {"id": 3, "ok": true, "result": {"account": "<32 hex digits>"}}
/// ```
///
/// The line works while the runtime is held (`--runtime held`), as a sign-in the user starts before the runtime has
/// started; the new account is then owned once the runtime runs. A sign-in that ends anywhere but signed in is answered
/// with the sign-in sheet's state, its notice included.
extension HostController {
    /// Signs in `user` with `password` at `homeserver`; answers the created account.
    func signIn(_ arguments: JSONView) async throws(ControlFailure) -> JSONValue {
        let homeserver = try arguments.required(String.self, "homeserver", of: "signIn")
        let user = try arguments.required(String.self, "user", of: "signIn")
        let password = try arguments.required(String.self, "password", of: "signIn")
        let runtime = environment.runtime
        let outcome = await HostSignIn.run(
            HostSignInRequest(homeserver: homeserver, user: user, password: password), environment: runtime)
        switch outcome {
        case .signedIn(let account): return ["account": .string(account.rawValue)]
        case .stopped(let state): throw .hostFailure("the sign-in ended at \(state)")
        }
    }
}

/// What a `signIn` line asks for.
struct HostSignInRequest: Sendable {
    /// What the user types in the server field.
    let homeserver: String
    /// The user name or ID.
    let user: String
    /// The password.
    let password: String
}

/// How a `signIn` line's sign-in ended.
enum HostSignInOutcome: Sendable {
    /// The account exists.
    case signedIn(AccountKey)
    /// The sheet stopped in this state (its description).
    case stopped(String)
}

/// Drives the production `SignInModel` as the user does in the sheet: the server field, then the password method.
@MainActor
enum HostSignIn {
    /// The locale of the host's sign-in sheets, whose region pop-up starts at its United States: fixed, so a system test's
    /// sign-in never depends on the locale of the Mac it runs on.
    static let locale = Locale(identifier: "en_US_POSIX")

    /// Runs `request` through a fresh sheet of `environment`'s process.
    static func run(_ request: HostSignInRequest, environment: RuntimeEnvironment) async -> HostSignInOutcome {
        let signIn = SignInComposition(
            environment: environment, authenticator: HostWebAuthenticator(), deviceName: SignInComposition.deviceName, locale: locale,
            created: { _ in })
        let model = signIn.model
        model.submitServer(request.homeserver)
        let methods = await settled(model)
        guard case .choosing(let options, _) = methods, options.password else {
            return .stopped(String(describing: methods))
        }
        model.signIn(user: request.user, password: request.password)
        let end = await settled(model)
        guard case .signedIn(let account) = end else {
            return .stopped(String(describing: end))
        }
        return .signedIn(account)
    }

    /// The model's state once no task of the sheet runs any more (discovery and sign-in attempts end in another state).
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

/// The host has no browser: every browser sheet is unavailable, so only the password method can sign in.
@MainActor
private struct HostWebAuthenticator: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}
