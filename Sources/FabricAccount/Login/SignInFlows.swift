package import FabricAPI
package import FabricCore
internal import os

/// The sign-in executor of the app (EI 1.9, ES 1.4.3, ES 5.2): discovery, password and login-token sign-in,
/// legacy SSO, OAuth 2.0 with the authorisation-code and device grants, legacy registration and login-token
/// generation through the UIA engine, and the same-device re-authentication of a soft-logged-out account.
///
/// EI's component map calls it `LoginFlows`; FabricAPI already names the `GET /login` wire model `LoginFlows`,
/// which this module imports, so the executor is `SignInFlows`. It runs only in the app, before a store
/// exists (backbone 4.1's exception): every request goes through the one `RequestSender` (Law 13) with
/// `.anonymous` scope, or `.provisional` for a token no store holds yet, and fails at once when offline so the
/// sheet never hangs. Every answer's `Date` header feeds the homeserver-clock estimate, so the new tokens'
/// schedule is on the server's clock and the Mac's clock is never consulted (auth report A6).
///
/// ```swift
/// let flows = SignInFlows(sender: coordinator, authenticator: browser, channel: BuildIdentity.channel, estimate: estimate, time: .system)
/// guard case .ready(let profile) = await flows.discover(.serverName(name)) else { return }
/// let session = try await flows.signIn(user: .user("alice"), password: password, on: profile.baseURL)
/// ```
package actor SignInFlows {
    /// The coordinator.
    let sender: any RequestSender
    /// The browser sheet.
    let authenticator: any WebAuthenticator
    /// The build channel, whose bundle identifier is the callback scheme.
    let channel: Channel
    /// This process's estimate of the homeserver clock.
    let estimate: ServerClockEstimate
    /// The continuous clock the device grant polls on.
    let clock: OpenedClock
    /// The activity discovery's parallel requests are counted in.
    let activity: Activity
    /// The jitter of the pauses before a finishing request goes again (backbone 4.6); tests fix it.
    let jitter: JitterSource
    /// The versions each homeserver advertised in this executor's discoveries, which decide the names of the Matrix scope
    /// tokens an OAuth sign-in asks it for (`MatrixScopeNames`).
    var advertised: [HomeserverURL: SupportedVersions] = [:]
    /// The device ID each server's next sign-in asks for, kept until a sign-in there finished with it (`SignInDeviceMemory`).
    let devices: any SignInDeviceMemory

    /// An executor over `sender` that opens `authenticator` for browser stages, pauses its retries with `jitter` and keeps
    /// each server's attempt device in `devices`.
    package init(
        sender: any RequestSender, authenticator: any WebAuthenticator, channel: Channel, estimate: ServerClockEstimate,
        time: TimeSource, jitter: JitterSource = .random, devices: any SignInDeviceMemory = HeldSignInDevices()
    ) {
        self.devices = devices
        self.sender = sender
        self.authenticator = authenticator
        self.channel = channel
        self.estimate = estimate
        clock = .continuous(of: time)
        activity = time.activity
        self.jitter = jitter
    }

    /// How often the browser sheet opens for one OAuth or SSO attempt before callbacks that are not the attempt's
    /// end it.
    static let maximumPresentations = 3

    /// The device ID an attempt on `homeserver` asks for, chosen before the attempt's first request: the one an earlier
    /// attempt there chose and no sign-in there has finished with (whose session the server may hold although its answer
    /// was lost), or a fresh one, kept before it is used.
    func attemptDevice(on homeserver: HomeserverURL) throws(OAuthFailure) -> DeviceId {
        if let kept = devices.device(on: homeserver) {
            return kept
        }
        let fresh = try Self.freshDeviceId()
        devices.remember(fresh, on: homeserver)
        return fresh
    }

    /// A sign-in on `homeserver` that asked for `device` finished: when that is the device kept for the server, it is
    /// forgotten, and the next attempt there chooses a fresh one. Another device (the account's own, signing in again)
    /// leaves the kept one alone.
    func finished(with device: DeviceId?, on homeserver: HomeserverURL) {
        if let device, devices.device(on: homeserver) == device {
            devices.forget(on: homeserver)
        }
    }

    /// Options of a sign-in request: a user waits, and an offline Mac fails at once instead of hanging the sheet.
    func options() -> SendOptions {
        SendOptions(priority: .userInitiated, whenOffline: .failImmediately, trace: .random())
    }

    /// Options of a sign-in read.
    func readOptions() -> ReadOptions {
        ReadOptions(base: options())
    }

    /// Ends a session this executor obtained but does not keep, the tokens `api` issued, with that same API: the
    /// request of the journal's server logout (`ServerLogoutRequest`: `POST /logout` for legacy, RFC 7009
    /// revocation of the access and then the refresh token for OAuth; EI 1.9, 1.11). Best effort: a failure is
    /// logged and leaves a server device that the sessions list offers for removal.
    func discard(_ tokens: IssuedTokens, issuedBy api: CredentialAPI, on homeserver: HomeserverURL) async {
        let answer = await ServerLogoutRequest(sender: sender).end(
            EndableSession(api: api, tokens: tokens), at: homeserver, options: options())
        switch answer {
        case .ended:
            return
        case .expired:
            Log.identity.notice("the server found a discarded sign-in session's new token expired; the session was not ended")
        case .refused(let status):
            Log.identity.notice("the server refused to end a discarded sign-in session: status \(status, privacy: .public)")
        case .failed(let failure):
            Log.identity.notice(
                "could not end a discarded sign-in session: \(cases: failure.failureClass)")
        }
    }

    /// The names of the Matrix scope tokens to ask `homeserver` for: as the versions its discovery advertised say, the
    /// stable names when no discovery of it ran here (the specification's current names).
    func scopeNames(on homeserver: HomeserverURL) -> MatrixScopeNames {
        advertised[homeserver].map(MatrixScopeNames.asked(of:)) ?? .stable
    }

    /// The issue instant of tokens in `received`: its `Date` header, which also feeds the estimate, or the
    /// estimate itself when the answer carried none (EI 1.10 step 3).
    func issueInstant<Value>(of received: Received<Value>) -> Knowledge<ServerInstant> {
        estimate.observe(received.serverDate)
        switch received.serverDate {
        case .known: return received.serverDate
        case .confirmedAbsent, .unknown, .unavailable: return estimate.now
        }
    }
}
