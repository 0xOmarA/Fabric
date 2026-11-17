package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricStore
internal import FabricProtocol
internal import os

/// Same-device re-authentication of a soft-logged-out account and its continuity check (EI 1.11, ES 1.4.5;
/// A5). App only, and only while this process owns the account: the new pair goes through the owner's
/// `TokenRefresher`, the account store's one writer.
extension SignInFlows {
    /// Re-authenticates `account` as the same user and device with `method`, then checks continuity: the own
    /// `/keys/query` must list this device with `keys`, the identity keys of the store's Olm account.
    ///
    /// Pass: the pair is stored as the next generation and the registry moves `softLoggedOut → active`, recording how the
    /// account signed in this time (a password, or single sign-on or OAuth without one; DESIGN 3.24.2), so parked work
    /// resumes with the store, the Olm account and the sync position untouched and Change Password asks for the field the
    /// account has now. Fail (the server
    /// dropped or replaced the device): the new session is ended and the account retires with
    /// `deviceRevoked(.keysMissingAfterReauth)`; the store stays byte-identical for salvage. A sign-in as another
    /// user is ended too and changes nothing. Every discarded session is ended with the API that issued it (`logOut(_:)`).
    ///
    /// The new session is this Mac's own device, so nothing else ends it (audit once-and-order-4, A-4; the lead's rule
    /// that a failure that can pass never logs anything out): the continuity check is tried on the app's growing pause
    /// until it is answered or the person cancels, `observer` hearing `.finishing` while it checks and `.retrying` while
    /// it waits to go again; a check the server refuses, a cancelled check and a pair the store could not take drop the
    /// new tokens unused, leaving the device, its keys and the store as they were.
    package func reauthenticate(
        _ account: RegisteredAccount, with method: ReauthMethod, keys: DeviceIdentityKeys, refresher: TokenRefresher,
        registry: AccountRegistry, observer: any SignInFinishObserver = SilentFinish()
    ) async throws(ReauthFailure) -> ReauthOutcome {
        guard case .softLoggedOut = account.stage else {
            throw .notSoftLoggedOut(account.stage)
        }
        let session = try await sameDeviceSession(for: account, with: method, observer: observer)
        guard session.userId == account.userId else {
            await logOut(session)
            throw .differentUser(session.userId)
        }
        await observer.finishing(.finishing)
        switch try await continuity(of: session, expecting: account.deviceId, keys: keys, patience: .untilAnswered, observer: observer) {
        case .intact:
            let generation: CredentialGeneration
            do throws(StoreFailure) {
                generation = try await refresher.adopt(session.tokens, api: session.api)
            } catch {
                Log.identity.error("the re-authenticated pair could not be stored; it is dropped unused and the device is kept")
                throw .store(error)
            }
            try await move(account.key, in: registry, to: .active, signedInBy: session.signIn)
            Log.identity.notice("re-authentication passed the continuity check; the session resumes")
            return .resumed(generation)
        case .broken:
            await logOut(session)
            try await move(account.key, in: registry, to: .retired(.deviceRevoked(.keysMissingAfterReauth)))
            Log.identity.notice("re-authentication failed the continuity check; the store retires")
            return .deviceReplaced
        }
    }

    /// Signs in with `method`, constrained to the account's device: legacy `POST /login` with its `device_id`,
    /// SSO's login token with it, or OAuth with the same `urn:matrix:client:device:` scope. Both legacy logins
    /// ask for a refresh token (owner decision 11), which the refresher adopts with the pair, so the resumed
    /// session renews silently instead of ending at the next expiry.
    private func sameDeviceSession(
        for account: RegisteredAccount, with method: ReauthMethod, observer: any SignInFinishObserver
    ) async throws(ReauthFailure) -> SignedInSession {
        switch method {
        case .password(let password):
            return try await sameDeviceLogin(
                LoginRequest(
                    type: .password, identifier: .user(account.userId.rawValue), password: password,
                    deviceId: account.deviceId, refreshToken: true),
                on: account.homeserver)
        case .sso(let provider):
            let token: String
            do throws(SignInFailure) {
                token = try await ssoLoginToken(on: account.homeserver, provider: provider, intent: .signIn)
            } catch {
                throw .signIn(error)
            }
            await observer.finishing(.finishing)
            return try await sameDeviceLogin(
                LoginRequest(type: .token, token: token, deviceId: account.deviceId, refreshToken: true),
                on: account.homeserver, observer: observer)
        case .oauth(let metadata):
            do throws(OAuthFailure) {
                return try await authorize(
                    metadata: metadata, on: account.homeserver, intent: .signIn, device: account.deviceId, checked: .own(.untilAnswered),
                    observer: observer)
            } catch {
                throw .oauth(error)
            }
        }
    }

    /// `POST /login` with a request that names the account's device.
    private func sameDeviceLogin(
        _ request: LoginRequest, on homeserver: HomeserverURL, observer: any SignInFinishObserver = SilentFinish()
    ) async throws(ReauthFailure) -> SignedInSession {
        do throws(SignInFailure) {
            return try await login(request, on: homeserver, observer: observer)
        } catch {
            throw .signIn(error)
        }
    }

    /// The continuity check: whether the own `/keys/query`, read with the new token, lists `device` with
    /// exactly `keys`. A server that granted another device fails it without a query.
    ///
    /// The query is a finishing request (`finishing`): a failure that can pass sends it again on the app's growing pause,
    /// for as long as `patience` says, `observer` hearing how it goes. A check that cannot be made (a final answer, the
    /// patience spent, the caller cancelled) throws `continuityUnchecked` and ends nothing: the session is this Mac's own
    /// device, and ending it would delete the device and its keys at the server (audits once-and-order-4 A-4 and -5 G-1).
    /// Its tokens are dropped unused.
    func continuity(
        of session: SignedInSession, expecting device: DeviceId, keys: DeviceIdentityKeys, patience: CheckPatience,
        observer: any SignInFinishObserver = SilentFinish()
    ) async throws(ReauthFailure) -> Continuity {
        guard session.deviceId == device else {
            return .broken
        }
        let checked = CheckedDevice.own(patience)
        let response: QueryKeysResponse
        do throws(NetworkFailure) {
            response = try await finishing(
                until: Self.deadline(for: checked, from: finishingDeadline()), tries: Self.tries(for: checked), observer: observer
            ) { () async throws(NetworkFailure) in
                try await sender.send(
                    QueryKeys(request: QueryKeysRequest(deviceKeys: JSONMap([JSONKey(session.userId.rawValue): [device.rawValue]]))),
                    scope: .provisional(ProvisionalCredential(homeserver: session.homeserver, token: session.tokens.access)),
                    options: options()
                ).value
            }
        } catch {
            Log.identity.notice("the continuity check could not be made (\(cases: error.failureClass)); the device is kept and the new tokens are dropped unused")
            throw .continuityUnchecked(error)
        }
        let listed = response.deviceKeys?.entries[JSONKey(session.userId.rawValue)]?.entries[JSONKey(device.rawValue)]
        guard let listed,
            listed.keys[KeyID(algorithm: .ed25519, identifier: device.rawValue)] == keys.ed25519,
            listed.keys[KeyID(algorithm: .curve25519, identifier: device.rawValue)] == keys.curve25519
        else {
            return .broken
        }
        return .intact
    }

    /// Moves `account` from `softLoggedOut` to `stage` in the registry, writing the sign-in's method `signIn` with it when
    /// the account resumes.
    private func move(
        _ account: AccountKey, in registry: AccountRegistry, to stage: AccountStage, signedInBy signIn: SignInMethod? = nil
    ) async throws(ReauthFailure) {
        let outcome: TransitionOutcome
        do throws(RegistryFailure) {
            guard case .found(let row) = try await registry.account(account) else {
                throw RegistryFailure.accountNotFound(account)
            }
            if let signIn {
                outcome = try await registry.transition(account, from: row.sequence, to: stage, signedInBy: signIn)
            } else {
                outcome = try await registry.transition(account, from: row.sequence, to: stage)
            }
        } catch {
            throw .registry(error)
        }
        switch outcome {
        case .applied: return
        case .lostRace(let current): throw .stageChanged(current.stage)
        }
    }

    /// Ends the re-authentication's own session with the API that issued it (EI 1.11): `POST /logout` after a
    /// password or SSO sign-in, RFC 7009 revocation of the access and then the refresh token after an OAuth one,
    /// never the legacy logout for an OAuth token. Best effort, as `discard(_:issuedBy:on:)`.
    func logOut(_ session: SignedInSession) async {
        await discard(session.tokens, issuedBy: session.api, on: session.homeserver)
    }
}

/// How a soft-logged-out account re-authenticates; every method is constrained to the account's device.
package enum ReauthMethod: Sendable, Equatable {
    /// The account password.
    case password(Passphrase)
    /// The homeserver's single sign-on.
    case sso(SSOProvider)
    /// OAuth 2.0 at the authorisation server of this metadata.
    case oauth(AuthServerMetadata)
}

/// The store's own device identity keys, as its Olm account holds them (supplied by the runtime from EI's
/// `olm_account`, which FabricAccount cannot read).
package struct DeviceIdentityKeys: Sendable, Equatable {
    /// The Ed25519 signing key, unpadded Base64.
    package let ed25519: String
    /// The Curve25519 identity key, unpadded Base64.
    package let curve25519: String

    /// Keys of the given values.
    package init(ed25519: String, curve25519: String) {
        self.ed25519 = ed25519
        self.curve25519 = curve25519
    }
}

/// How a re-authentication ended.
package enum ReauthOutcome: Sendable, Equatable {
    /// The continuity check passed; the account is `active` with this credential generation.
    case resumed(CredentialGeneration)
    /// The server dropped or replaced the device; the account retired with `keysMissingAfterReauth`.
    case deviceReplaced
}

/// Whether the device survived the soft logout.
enum Continuity {
    /// Listed with identical keys.
    case intact
    /// Missing, replaced or with other keys.
    case broken
}

/// Why a re-authentication did not end in an outcome. Nothing in the store changes on any of them.
package enum ReauthFailure: Error, Sendable, Equatable {
    /// The account is not soft logged out; it shows this stage.
    case notSoftLoggedOut(AccountStage)
    /// The legacy or SSO sign-in failed.
    case signIn(SignInFailure)
    /// The OAuth sign-in failed.
    case oauth(OAuthFailure)
    /// The user signed in as someone else; that session was ended.
    case differentUser(UserId)
    /// The continuity check could not be made (refused, or cancelled); nothing was ended, the new tokens were dropped
    /// unused, and the account stays soft logged out with its device and keys, so the user can try again.
    case continuityUnchecked(NetworkFailure)
    /// The new pair could not be stored; nothing was ended and the new tokens were dropped unused.
    case store(StoreFailure)
    /// The registry could not record the outcome.
    case registry(RegistryFailure)
    /// Another writer changed the stage first.
    case stageChanged(AccountStage)
}
