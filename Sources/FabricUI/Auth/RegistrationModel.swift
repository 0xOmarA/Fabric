package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricPresentation
internal import Foundation

/// Where the legacy registration form stands (ES 1.4.3 "Registration").
nonisolated package enum RegistrationFormState: Sendable, Equatable {
    /// The form is shown, with why the last submission did not go on.
    case filling(RegistrationProblem?)
    /// The server is asked whether the name is free.
    case checkingName
    /// The registration runs, its user stages answered by the sheet.
    case registering
    /// The account exists.
    case completed(AccountKey)
}

/// Why a registration submission did not go on.
nonisolated package enum RegistrationProblem: Sendable, Equatable {
    /// The name field is empty.
    case nameEmpty
    /// The password field is empty.
    case passwordEmpty
    /// The confirmation differs from the password.
    case passwordsDiffer
    /// The server says the name is taken (`M_USER_IN_USE`).
    case nameTaken
    /// The server says the name is not allowed (`M_INVALID_USERNAME`).
    case nameInvalid
    /// The availability check failed for another reason.
    case connection(ConnectionNotice)
    /// The registration ended without an account.
    case failed(SignInNotice)
}

/// The model of the legacy registration form: local checks first, then the availability check, then `POST /register`
/// through the UIA engine with the `UIAStageModel` as its responder, then the account's creation. OAuth servers
/// create accounts in the browser (`SignInModel.signInWithOAuth(.signUp)`), so this form is only for legacy servers.
///
/// ```swift
/// let model = RegistrationModel(backend: flows, accounts: creation, homeserver: server, stages: sheet, deviceName: "Fabric")
/// model.register(username: "ada", password: "secret", confirmation: "secret")
/// ```
package final class RegistrationModel: StateModel<RegistrationFormState> {
    /// Registration and the availability check.
    private let backend: any SignInBackend
    /// Creates the account of a session.
    private let accounts: any AccountCompleting
    /// The server being registered on.
    private let homeserver: HomeserverURL
    /// The sheet that answers the user stages.
    package let stages: UIAStageModel
    /// The device name the server shows in the session list.
    private let deviceName: String?
    /// The task root.
    private let tasks = ModelTasks()

    /// A form registering on `homeserver`.
    package init(
        backend: any SignInBackend, accounts: any AccountCompleting, homeserver: HomeserverURL, stages: UIAStageModel, deviceName: String?
    ) {
        self.backend = backend
        self.accounts = accounts
        self.homeserver = homeserver
        self.stages = stages
        self.deviceName = deviceName
        super.init(.filling(nil))
    }

    /// Submits the form.
    package func register(username: String, password: String, confirmation: String) {
        guard case .filling = state else {
            return
        }
        if let problem = Self.problem(username: username, password: password, confirmation: confirmation) {
            move(to: .filling(problem))
            return
        }
        move(to: .checkingName)
        let backend = backend
        let homeserver = homeserver
        let deviceName = deviceName
        let stages = stages
        let secret = Passphrase(password)
        tasks.spawn { [weak self] in
            if let problem = await Self.availability(of: username, on: homeserver, backend: backend) {
                self?.move(to: .filling(problem))
                return
            }
            self?.move(to: .registering)
            let result = await Self.registered(username, secret, on: homeserver, deviceName: deviceName, stages: stages, backend: backend)
            await self?.finished(result)
        }
    }

    /// Leaves the form: the exchange in progress is cancelled and the form is shown again.
    package func cancel() {
        tasks.cancelAll()
        stages.cancel()
        move(to: .filling(nil))
    }

    /// The local problem of a submission, if any.
    private static func problem(username: String, password: String, confirmation: String) -> RegistrationProblem? {
        if username.trimmingCharacters(in: .whitespaces).isEmpty {
            return .nameEmpty
        }
        if password.isEmpty {
            return .passwordEmpty
        }
        return password == confirmation ? nil : .passwordsDiffer
    }

    /// The server's verdict on a name: a problem, or none when it is free.
    private static func availability(of username: String, on homeserver: HomeserverURL, backend: any SignInBackend) async -> RegistrationProblem? {
        do throws(NetworkFailure) {
            _ = try await backend.usernameIsAvailable(username, on: homeserver)
            return nil
        } catch {
            switch error {
            case .rejected(.userInUse, _): return .nameTaken
            case .rejected(.invalidUsername, _): return .nameInvalid
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
                .protocolViolation, .cancelled, .localFault:
                return .connection(ConnectionNotice(error))
            }
        }
    }

    /// Registers and returns the session or the problem.
    private static func registered(
        _ username: String, _ password: Passphrase, on homeserver: HomeserverURL, deviceName: String?, stages: UIAStageModel,
        backend: any SignInBackend
    ) async -> RegistrationResult {
        do throws(SignInFailure) {
            return .session(
                try await backend.register(
                    username: username, password: password, on: homeserver, deviceName: deviceName, responder: stages))
        } catch {
            return .failed(SignInNotice(error))
        }
    }

    /// Applies the end of the registration: the account's creation or the problem.
    private func finished(_ result: RegistrationResult) async {
        guard case .registering = state else {
            return
        }
        switch result {
        case .failed(let notice):
            move(to: .filling(notice.map(RegistrationProblem.failed)))
        case .session(let session):
            do throws(AccountCreationFailure) {
                move(to: .completed(try await accounts.complete(session)))
            } catch {
                move(to: .filling(.failed(.accountNotCreated(error))))
            }
        }
    }
}

/// How the registration request ended.
private enum RegistrationResult: Sendable {
    /// The server issued a session.
    case session(SignedInSession)
    /// It did not; the notice, absent when the user cancelled.
    case failed(SignInNotice?)
}
