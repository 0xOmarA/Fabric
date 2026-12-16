import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation

/// Row 21's sign-in variants (DESIGN.md 5.2), each through the window's sign-in form in a scene of its own: the password
/// (`signIn()`), OAuth 2.0 native through the scripted browser and `example.org`'s own authorisation server, single
/// sign-on with two providers whose pictures the world's media serves, and registration with a token through the
/// model's `m.login.registration_token` stage. Each ends with the window showing the signed-in account. Each calls
/// `atItsForm` once, with the window drawing the variant's own sign-in state just before the step that leaves it (the
/// password form, Continue with example.org, the providers with their pictures, the registration token stage), so a
/// render can draw it (row 21's renders, `CorpusSceneRenders`).
extension DesignScene {
    /// What a sign-in calls with the window drawing its variant's own state.
    typealias SignInFormHook = (SignInSurface) async throws -> Void

    /// The identity providers row 21's single sign-on lists.
    nonisolated static let providers = [
        SignOnProvider(id: "oidc-github", name: "GitHub", brand: "github"), SignOnProvider(id: "oidc-gitlab", name: "GitLab", brand: "gitlab"),
    ]

    /// The account row 21's registration creates.
    nonisolated static let registeredLocalpart = "noor.haddad"

    /// Signs in through `variant`, calling `atItsForm` with the window drawing the variant's own state; the shown
    /// account's session.
    func signIn(_ variant: SignInVariant, atItsForm: SignInFormHook = { _ in }) async throws -> AccountSession {
        switch variant {
        case .password: try await signIn(atItsForm: atItsForm)
        case .oauth: try await signInWithOAuth(atItsForm: atItsForm)
        case .singleSignOn: try await signInWithSingleSignOn(atItsForm: atItsForm)
        case .tokenRegistration: try await registerWithToken(atItsForm: atItsForm)
        }
    }

    /// Launches the app and opens `example.org` on the window's sign-in form, settled until it shows its methods.
    private func openSignInForm() async throws -> SignInSurface {
        launch()
        let composition = composition
        try await settle("the sign-in form") { [milestones] in milestones.index(of: "firstFrame") != nil && composition.signIn != nil }
        guard let form = composition.signIn else {
            throw DesignSceneFailure.noSignInForm
        }
        form.model.submitServer(worlds.org.baseURL)
        try await settle("the server's sign-in methods") {
            if case .choosing = form.model.state { true } else { false }
        }
        return form
    }

    /// Settles until the window shows a signed-in account; its session.
    private func signedIn() async throws -> AccountSession {
        let composition = composition
        try await settle("the signed-in account") { composition.window?.session != nil }
        guard let session = composition.window?.session else {
            throw DesignSceneFailure.notSignedIn
        }
        await finishFirstRunForSignedInScene()
        return session
    }

    /// OAuth 2.0 native: `example.org` describes its authorisation server, the form's Continue in Browser opens the
    /// scripted browser on its authorisation URL, the world grants Noor the device the URL's scope names, and the browser
    /// returns to Fabric's callback with the code and the URL's `state`; Fabric exchanges the code and confirms the device.
    private func signInWithOAuth(atItsForm: SignInFormHook) async throws -> AccountSession {
        worlds.org.routes.offer(.oauth)
        let form = try await openSignInForm()
        guard case .choosing(let options, _) = form.model.state, options.oauth != nil else {
            throw DesignSceneFailure.world("the form offers no OAuth: \(form.model.state)")
        }
        try await atItsForm(form)
        form.model.signInWithOAuth(.signIn)
        let browser = browser
        try await settle("the authorisation page in the browser") { !browser.requests.isEmpty }
        guard let opened = browser.requests.last?.url, let items = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems,
            let scope = items.first(where: { $0.name == "scope" })?.value, let state = items.first(where: { $0.name == "state" })?.value,
            let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
            let code = worlds.org.routes.authorize(try UserId(Self.noor.userID), scope: scope),
            var callback = URLComponents(string: redirect)
        else {
            throw DesignSceneFailure.world("the authorisation request carries no device scope: \(browser.requests)")
        }
        callback.queryItems = [URLQueryItem(name: "code", value: code), URLQueryItem(name: "state", value: state)]
        guard let url = callback.url else {
            throw DesignSceneFailure.world("no callback URL")
        }
        browser.end(.callback(url))
        return try await signedIn()
    }

    /// The pictures row 21's single sign-on providers have, in `providers`' order: GitHub's near-black, GitLab's orange.
    nonisolated static let providerColours = [CorpusColour(red: 36, green: 41, blue: 46), CorpusColour(red: 226, green: 67, blue: 41)]

    /// Single sign-on: `example.org` lists GitHub and GitLab with pictures hosted in its media, the form shows both, the
    /// GitHub button opens the scripted browser on the redirect, and the browser returns to Fabric's callback with a
    /// login token the world issued for Noor, which Fabric's `POST /login` exchanges.
    private func signInWithSingleSignOn(atItsForm: SignInFormHook) async throws -> AccountSession {
        let pictures = Self.providers.enumerated().map { index, provider in
            let bytes = CorpusFileBytes.png(width: 32, height: 32) { _ in Self.providerColours[index] }
            return DesignIdentityProvider(
                id: provider.id, name: provider.name, brand: provider.brand,
                icon: worlds.org.routes.media.hostIcon(bytes, contentType: "image/png", fileName: "\(provider.brand).png"))
        }
        worlds.org.routes.offer(.singleSignOn(pictures))
        let form = try await openSignInForm()
        try await settle("the providers' pictures on the form") {
            guard case .choosing(let options, _) = form.model.state else {
                return false
            }
            return options.singleSignOn.count == pictures.count && options.singleSignOn.allSatisfy { Self.isPicture(options.picture(of: $0)) }
        }
        guard case .choosing(let options, _) = form.model.state, let choice = options.singleSignOn.first else {
            throw DesignSceneFailure.world("the form offers no single sign-on: \(form.model.state)")
        }
        try await atItsForm(form)
        form.model.signIn(singleSignOn: choice)
        let browser = browser
        try await settle("the provider's page in the browser") { !browser.requests.isEmpty }
        guard let opened = browser.requests.last?.url,
            let redirect = URLComponents(url: opened, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "redirectUrl" })?.value,
            var callback = URLComponents(string: redirect)
        else {
            throw DesignSceneFailure.world("the single sign-on request carries no redirect: \(browser.requests)")
        }
        let token = worlds.org.routes.issueLoginToken(for: try UserId(Self.noor.userID))
        callback.queryItems = (callback.queryItems ?? []) + [URLQueryItem(name: "loginToken", value: token)]
        guard let url = callback.url else {
            throw DesignSceneFailure.world("no callback URL")
        }
        browser.end(.callback(url))
        return try await signedIn()
    }

    /// Whether `picture` is a fetched image rather than the name alone or a fetch still running.
    private static func isPicture(_ picture: ProviderPicture) -> Bool {
        if case .picture = picture { true } else { false }
    }

    /// Registration with a token: Create Account on the form, a username and password, and the token the world's
    /// registration-token stage asks for.
    private func registerWithToken(atItsForm: SignInFormHook) async throws -> AccountSession {
        let form = try await openSignInForm()
        try await settle("the server to offer registration") {
            guard case .choosing(let options, _) = form.model.state else { return false }
            return options.registration.offer != nil
        }
        form.model.requestRegistration()
        try await settle("the registration form") { form.registration != nil }
        guard let registration = form.registration else {
            throw DesignSceneFailure.world("no registration form")
        }
        let password = "Q7v!rT2#mPz9$Lw4-corpus"
        registration.register(username: Self.registeredLocalpart, password: password, confirmation: password)
        let stages = registration.stages
        try await settle("the registration token stage") { if case .asking = stages.state { true } else { false } }
        try await atItsForm(form)
        stages.submitRegistrationToken(DesignWorld.registrationToken)
        return try await signedIn()
    }
}

/// One identity provider row 21's single sign-on lists: its ID, the name the form shows and its brand.
struct SignOnProvider: Sendable {
    /// The provider's ID.
    let id: String
    /// The name the form shows.
    let name: String
    /// The brand, which names its picture.
    let brand: String
}
