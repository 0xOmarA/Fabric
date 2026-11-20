package import FabricAPI
package import FabricAccount
package import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import os

/// A guest's upgrade and its recovery (EI 1.36), app only, in the guest's owner: one attempt or recovery of a guest at a
/// time, in the process's `GuestUpgradeQueue`, together with a member sign-in of the guest's user (`GrantCompletion`).
///
/// The spec defines the request, not its result, and tuwunel does not implement it (T7), so the journal (`guest_upgrade`)
/// checks what the server did instead of assuming it:
///
/// 1. `whoami` with the guest token: only `is_guest: true` lets the attempt go on (any other answer ends it `notOffered`
///    with nothing written); a server that prefers OAuth gets no `/register` either. Then `requested` is committed.
/// 2. `POST /register` with `guest_access_token` through the UIA engine. `M_USER_IN_USE`, `M_GUEST_ACCESS_FORBIDDEN` or
///    `M_FORBIDDEN` before any stage end `notOffered`; an abandoned exchange ends `failed`; both delete the row. An
///    unknown outcome keeps the row and the recovery runs at once.
/// 3. Another user: a separate account. Same user on another device D: `answeredOnAnotherDevice(D)` is committed, then D
///    is created as `replacingGuest`, whose row becomes `active` only in the compare-and-set that retires the guest.
/// 4. Same user and device: `whoami` with the new token (`is_guest: true` ends `notUpgraded`), the continuity check, then
///    the new token as a member's with `credentialsCommitted`, in one transaction of the owner's refresher.
/// 5. The registry's access becomes `member` (`transitionAccess`), and the owners re-compose (`accessChanged`).
///
/// An attempt that ends without an upgrade while the stage is `softLoggedOut(.upgradeInterrupted)` confirms the stored
/// token with `whoami`: 200 returns the stage to `active`, 401 retires the guest `deviceRevoked`.
///
/// Crash points, in order: `guestUpgrade.afterRequested`, `guestUpgrade.afterAnswer`, then on the same device
/// `guestUpgrade.afterCredentialsCommitted` and `guestUpgrade.afterAccessTransition`, on another device
/// `guestUpgrade.beforeAnsweredCommit`, `guestUpgrade.afterAnsweredCommit`, the creation's own points and
/// `guestUpgrade.afterJointTransition`. A `fail` or `halt` rule at any of them ends the attempt there with a local fault,
/// running nothing after the point, so the journal is left exactly as a kill at that instant leaves it.
///
/// ```swift
/// let upgrade = GuestUpgrade(environment: environment, coordinator: coordinator, authenticator: browser)
/// let outcome = await upgrade.attempt(guest, password: password, responder: sheet)
/// ```
package struct GuestUpgrade: Sendable {
    /// The process's environment.
    private let environment: RuntimeEnvironment
    /// The coordinator that owns the guest in this process.
    private let coordinator: OwnershipCoordinator
    /// The sign-in executor of the upgrade's requests.
    private let flows: SignInFlows
    /// The creation of a separate account or of the new device.
    private let creation: FabricAccount.AccountCreation

    /// The upgrade of `environment`'s guests owned by `coordinator`, opening browser stages through `authenticator`.
    package init(environment: RuntimeEnvironment, coordinator: OwnershipCoordinator, authenticator: any WebAuthenticator) {
        self.environment = environment
        self.coordinator = coordinator
        flows = SignInFlows(
            sender: environment.network.sender, authenticator: authenticator, channel: BuildIdentity.channel,
            estimate: ServerClockEstimate(time: environment.time), time: environment.time)
        creation = FabricAccount.AccountCreation(stores: AppStoreCreation(environment: environment), recovery: environment.creationRecovery)
    }

    /// One attempt of `guest` with the password the user chose, answering UIA stages through `responder`.
    package func attempt(_ guest: AccountKey, password: Passphrase, responder: any UIAResponder) async -> GuestUpgradeOutcome {
        let upgrade = self
        return await environment.guestUpgrades.run(for: guest) { await upgrade.attemptInQueue(guest, password: password, responder: responder) }
    }

    /// The journal's recovery (EI 1.36 "Recovery"): run when the app acquires the guest and after an attempt that left its
    /// row; never while another attempt or recovery of the guest runs. Check for an empty journal before claiming the
    /// queue so a guest with no recovery work can still be removed during acquisition. If there is a row or the check
    /// could not read it, recovery reads the current journal once it has the queue.
    package func recover(_ guest: AccountKey) async -> GuestRecoveryOutcome {
        if let runtime = await coordinator.runtime(of: guest),
            let step = try? await runtime.readers.read({ snapshot throws(StoreFailure) in try GuestUpgradeRecord.read(in: snapshot) }).value,
            step == .none
        {
            return .nothingToDo
        }
        let upgrade = self
        return await environment.guestUpgrades.run(for: guest) { await upgrade.recoverInQueue(guest) }
    }

    /// "Finish creating your account" (ES 1.4.7): the same-device password sign-in of an interrupted upgrade, its
    /// continuity check, the member token's commit and the access transition. A refused password asks again.
    package func finish(_ guest: AccountKey, password: Passphrase) async -> GuestFinishOutcome {
        let upgrade = self
        return await environment.guestUpgrades.run(for: guest) { await upgrade.finishInQueue(guest, password: password) }
    }

    /// The attempt, inside the guest's queue.
    ///
    /// A journal row left by an earlier attempt (its answer lost, or the recovery that followed undecided) means the
    /// server may already have upgraded the guest, so `whoami` saying "full" is no refusal then (audit once-and-order-5,
    /// G-2): the recovery runs first and asks what is true, and the attempt reports what it found. Only when the server
    /// says the account is still a guest (the recovery removed the row) does a new attempt start.
    private func attemptInQueue(_ guest: AccountKey, password: Passphrase, responder: any UIAResponder) async -> GuestUpgradeOutcome {
        if case .owned(let earlier) = await OwnedGuest.of(guest, coordinator: coordinator, registry: environment.registry, time: environment.time),
            earlier.step != .none
        {
            switch await recoverInQueue(guest) {
            case .upgraded, .finished:
                return .upgraded
            case .needsPassword:
                return .failed(.network(.authentication(.notSignedIn)))
            case .unresolved:
                return .failed(.network(.outcomeUnknown(.connectionLostAfterSend)))
            case .notUpgraded, .nothingToDo:
                break
            }
        }
        let owned: OwnedGuest
        switch await OwnedGuest.of(guest, coordinator: coordinator, registry: environment.registry, time: environment.time) {
        case .owned(let found): owned = found
        case .notAGuest, .notOwned: return .failed(.network(.authentication(.notSignedIn)))
        }
        switch await flows.tokenOwner(owned.token, on: owned.row.homeserver) {
        case .owner(_, _, .guest): break
        case .owner(_, _, .full): return await ended(.notOffered, owned)
        case .rejected(let failure), .failed(let failure): return .failed(.network(failure))
        }
        switch await flows.legacyRegistration(on: owned.row.homeserver) {
        case .allowed: break
        case .refused: return await ended(.notOffered, owned)
        case .unread(let failure): return .failed(.network(failure))
        }
        do throws(StoreFailure) {
            try await owned.journal(.write(.requested))
        } catch {
            return .failed(.network(.localFault(.unclassifiedTransportOutcome)))
        }
        if Self.stops(at: "guestUpgrade.afterRequested") {
            return .failed(.network(Self.interruption))
        }
        let answer = await flows.upgradeGuest(
            token: owned.token, user: owned.row.userId, device: owned.row.deviceId, password: password, on: owned.row.homeserver,
            responder: responder)
        if Self.stops(at: "guestUpgrade.afterAnswer") {
            return .failed(.network(Self.interruption))
        }
        switch answer {
        case .notOffered:
            try? await owned.journal(.delete)
            return await ended(.notOffered, owned)
        case .failed(let failure):
            try? await owned.journal(.delete)
            return await ended(.failed(failure), owned)
        case .outcomeUnknown(let failure):
            switch await recoverInQueue(guest) {
            case .upgraded: return .upgraded
            case .finished, .nothingToDo, .needsPassword, .notUpgraded, .unresolved: return .failed(.network(failure))
            }
        case .answered(let session):
            return await apply(session, password: password, to: owned)
        }
    }

    /// Step 3 or 4 for the server's answer.
    private func apply(_ session: SignedInSession, password: Passphrase, to owned: OwnedGuest) async -> GuestUpgradeOutcome {
        guard session.userId == owned.row.userId else {
            try? await owned.journal(.delete)
            do throws(AccountCreationFailure) {
                _ = try await creation.create(for: .member(session))
            } catch {
                Log.identity.error("the separate account the server made could not be created: \(cases: error)")
            }
            return await ended(.separateAccount(session), owned)
        }
        guard session.deviceId == owned.row.deviceId else {
            return await upgradeOnAnotherDevice(session, owned: owned)
        }
        return await upgradeInPlace(session, owned: owned)
    }

    /// Step 3 for another device D.
    private func upgradeOnAnotherDevice(_ session: SignedInSession, owned: OwnedGuest) async -> GuestUpgradeOutcome {
        if Self.stops(at: "guestUpgrade.beforeAnsweredCommit") {
            return .failed(.network(Self.interruption))
        }
        do throws(StoreFailure) {
            try await owned.journal(.write(.answeredOnAnotherDevice(session.deviceId)))
        } catch {
            return .failed(.network(.localFault(.unclassifiedTransportOutcome)))
        }
        if Self.stops(at: "guestUpgrade.afterAnsweredCommit") {
            return .failed(.network(Self.interruption))
        }
        do throws(AccountCreationFailure) {
            _ = try await creation.create(for: .replacingGuest(session, owned.row.key))
            if Self.stops(at: "guestUpgrade.afterJointTransition") {
                return .failed(.network(Self.interruption))
            }
            Log.identity.notice("the guest's upgrade landed on another device; the new account replaced the guest")
            return .upgradedOnNewDevice(session)
        } catch {
            Log.identity.error("the new device's account could not be created: \(cases: error)")
        }
        switch await recoverInQueue(owned.row.key) {
        case .upgraded, .finished: return .upgraded
        case .nothingToDo, .needsPassword, .notUpgraded, .unresolved: return .failed(.network(.localFault(.unclassifiedTransportOutcome)))
        }
    }

    /// Step 4 and 5 on the guest's own device.
    private func upgradeInPlace(_ session: SignedInSession, owned: OwnedGuest) async -> GuestUpgradeOutcome {
        switch await flows.tokenOwner(session.tokens.access, on: session.homeserver) {
        case .owner(_, _, .guest):
            do throws(StoreFailure) {
                _ = try await owned.refresher.adoptUpgrade(session.tokens, api: session.api, access: .guest, journal: .delete)
            } catch {
                return .failed(.network(.localFault(.unclassifiedTransportOutcome)))
            }
            return await ended(.notUpgraded, owned)
        case .owner(_, _, .full):
            break
        case .rejected(let failure), .failed(let failure):
            return .failed(.network(failure))
        }
        switch await commitMember(session, owned: owned) {
        case .committed: return .upgraded
        case .continuityFailed: return .continuityFailed
        case .notCommitted(let failure): return .failed(.network(failure))
        }
    }

    /// The continuity check, the member token's commit with `credentialsCommitted`, and the access transition (EI 1.36
    /// steps 4 and 5).
    private func commitMember(_ session: SignedInSession, owned: OwnedGuest) async -> MemberCommit {
        switch await flows.upgradedDeviceContinues(session, device: owned.row.deviceId, keys: owned.keys) {
        case .intact:
            break
        case .broken:
            if session.tokens.access != owned.token {
                await flows.discardUpgradeSession(session)
            }
            try? await owned.journal(.delete)
            _ = try? await AccountRetirement(registry: environment.registry).retire(owned.row.key, reason: .deviceRevoked(.keysMissingAfterReauth))
            return .continuityFailed
        case .unchecked:
            return .notCommitted(.localFault(.unclassifiedTransportOutcome))
        }
        do throws(StoreFailure) {
            _ = try await owned.refresher.adoptUpgrade(session.tokens, api: session.api, access: .member, journal: .write(.credentialsCommitted))
        } catch {
            return .notCommitted(.localFault(.unclassifiedTransportOutcome))
        }
        if Self.stops(at: "guestUpgrade.afterCredentialsCommitted") {
            return .notCommitted(Self.interruption)
        }
        guard await transitionToMember(owned.row.key) else {
            return .notCommitted(.localFault(.unclassifiedTransportOutcome))
        }
        if Self.stops(at: "guestUpgrade.afterAccessTransition") {
            return .notCommitted(Self.interruption)
        }
        Log.identity.notice("the guest was upgraded in place")
        return .committed
    }

    /// Step 5: the registry's access compare-and-set, re-read after a lost race.
    private func transitionToMember(_ guest: AccountKey) async -> Bool {
        for _ in 0..<3 {
            do throws(RegistryFailure) {
                guard case .found(let row) = try await environment.registry.account(guest) else {
                    return false
                }
                if case .member = row.access {
                    return true
                }
                switch try await environment.registry.transitionAccess(guest, from: row.sequence, to: .member) {
                case .applied: return true
                case .lostRace: continue
                }
            } catch {
                Log.identity.error("the upgraded guest's access could not be recorded: \(cases: error)")
                return false
            }
        }
        return false
    }

    /// The end of an attempt without an upgrade: a stage `softLoggedOut(.upgradeInterrupted)` confirms the stored token.
    private func ended(_ outcome: GuestUpgradeOutcome, _ owned: OwnedGuest) async -> GuestUpgradeOutcome {
        await confirmStoredToken(owned.row.key)
        return outcome
    }

    /// Confirms the stored guest token of an interrupted guest with `whoami`: 200 returns the stage to `active`, 401
    /// retires the guest `deviceRevoked`.
    private func confirmStoredToken(_ guest: AccountKey) async {
        guard case .owned(let owned) = await OwnedGuest.of(guest, coordinator: coordinator, registry: environment.registry, time: environment.time),
            case .softLoggedOut(.upgradeInterrupted) = owned.row.stage
        else {
            return
        }
        switch await flows.tokenOwner(owned.token, on: owned.row.homeserver) {
        case .owner:
            _ = try? await environment.registry.transition(guest, from: owned.row.sequence, to: .active)
        case .rejected:
            _ = try? await environment.registry.transition(guest, from: owned.row.sequence, to: .retired(.deviceRevoked(.hardLogout)))
        case .failed:
            break
        }
    }

    /// The recovery, inside the guest's queue (EI 1.36's table).
    private func recoverInQueue(_ guest: AccountKey) async -> GuestRecoveryOutcome {
        guard case .owned(let owned) = await OwnedGuest.of(guest, coordinator: coordinator, registry: environment.registry, time: environment.time) else {
            return .nothingToDo
        }
        switch owned.step {
        case .none:
            return .nothingToDo
        case .found(.credentialsCommitted):
            return await transitionToMember(guest) ? .upgraded : .unresolved
        case .found(.requested):
            return await recoverRequested(owned)
        case .found(.answeredOnAnotherDevice):
            return await recoverAnotherDevice(owned)
        }
    }

    /// A `requested` row: `whoami` with the stored token decides.
    private func recoverRequested(_ owned: OwnedGuest) async -> GuestRecoveryOutcome {
        switch await flows.tokenOwner(owned.token, on: owned.row.homeserver) {
        case .owner(_, _, .guest):
            try? await owned.journal(.delete)
            await returnToActive(owned.row.key)
            return .notUpgraded
        case .owner(_, _, .full):
            let session = SignedInSession(
                homeserver: owned.row.homeserver, userId: owned.row.userId, deviceId: owned.row.deviceId, api: .legacy,
                tokens: IssuedTokens(access: owned.token, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)),
                signIn: .password)
            switch await commitMember(session, owned: owned) {
            case .committed: return .upgraded
            case .continuityFailed, .notCommitted: return .unresolved
            }
        case .rejected:
            await interrupt(owned.row.key)
            return .needsPassword
        case .failed:
            return .unresolved
        }
    }

    /// An `answeredOnAnotherDevice(D)` row: D's row that replaces the guest is resolved by its own commit point.
    private func recoverAnotherDevice(_ owned: OwnedGuest) async -> GuestRecoveryOutcome {
        let replacing: RegisteredAccount?
        do throws(RegistryFailure) {
            replacing = try await environment.registry.accounts().first { $0.replaces == .replacing(owned.row.key) }
        } catch {
            return .unresolved
        }
        if let replacing {
            switch replacing.stage {
            case .creating:
                switch await environment.creationRecovery.resolve(replacing.key) {
                case .finished: return .finished
                case .undone, .notCreating: break
                case .left, .failed: return .unresolved
                }
            case .active, .softLoggedOut, .retired, .loggingOut, .unknown:
                return .finished
            }
        }
        do throws(StoreFailure) {
            try await owned.journal(.write(.requested))
        } catch {
            return .unresolved
        }
        guard case .owned(let reread) = await OwnedGuest.of(owned.row.key, coordinator: coordinator, registry: environment.registry, time: environment.time) else {
            return .unresolved
        }
        return await recoverRequested(reread)
    }

    /// "Finish creating your account", inside the guest's queue.
    private func finishInQueue(_ guest: AccountKey, password: Passphrase) async -> GuestFinishOutcome {
        guard case .owned(let owned) = await OwnedGuest.of(guest, coordinator: coordinator, registry: environment.registry, time: environment.time) else {
            return .unavailable
        }
        let session: SignedInSession
        do throws(SignInFailure) {
            session = try await flows.finishUpgradeSignIn(user: owned.row.userId, device: owned.row.deviceId, password: password, on: owned.row.homeserver)
        } catch {
            if case .wrongCredentials = error {
                return .passwordRefused
            }
            return .failed(error)
        }
        if case .none = owned.step {
            try? await owned.journal(.write(.requested))
        }
        switch await commitMember(session, owned: owned) {
        case .committed: return .finished
        case .continuityFailed: return .continuityFailed
        case .notCommitted(let failure): return .failed(.network(failure))
        }
    }

    /// Moves a `softLoggedOut(.upgradeInterrupted)` guest back to `active` (the rejection was not the upgrade's).
    private func returnToActive(_ guest: AccountKey) async {
        guard case .found(let row) = try? await environment.registry.account(guest), case .softLoggedOut(.upgradeInterrupted) = row.stage else {
            return
        }
        _ = try? await environment.registry.transition(guest, from: row.sequence, to: .active)
    }

    /// Moves an `active` guest to `softLoggedOut(.upgradeInterrupted)`: the server replaced its token.
    private func interrupt(_ guest: AccountKey) async {
        guard case .found(let row) = try? await environment.registry.account(guest), case .active = row.stage else {
            return
        }
        _ = try? await environment.registry.transition(guest, from: row.sequence, to: .softLoggedOut(.upgradeInterrupted))
    }

    /// Reaches the upgrade's crash point `name`; true when an armed `fail` or `halt` rule asks the attempt to stop
    /// there, as a kill at that instant would: nothing after the point runs, and whatever the journal holds is left
    /// to the recovery.
    private static func stops(at name: String) -> Bool {
        CrashPoint(name).reach() == .fail
    }

    /// What an attempt stopped at a crash point reports: a local fault, like the attempt's other local failures, which
    /// leaves the journal row for the recovery.
    private static let interruption = NetworkFailure.localFault(.unclassifiedTransportOutcome)
}

/// How one upgrade attempt ended (EI 1.36; shown by ES 1.4.7).
package enum GuestUpgradeOutcome: Sendable, Equatable {
    /// Same user, same device: the account is now a member in place.
    case upgraded
    /// Same user, another device: that device is signed in as a new account, the guest store retires.
    case upgradedOnNewDevice(SignedInSession)
    /// The server made another user: it is added as a separate account, the guest is unchanged.
    case separateAccount(SignedInSession)
    /// The server does not upgrade guests; nothing changed.
    case notOffered
    /// The server answered for the same user and device, but `whoami` with the answered token says `is_guest: true`.
    case notUpgraded
    /// The server upgraded, but its own `/keys/query` does not list this device with its keys: the new token was logged
    /// out and the store retires `deviceRevoked(.keysMissingAfterReauth)`; the sheet offers a new session (ES 1.4.7).
    case continuityFailed
    /// The user abandoned the exchange, or it failed before any request that could complete it was sent; nothing changed.
    case failed(SignInFailure)
}

/// What a recovery of the journal did.
package enum GuestRecoveryOutcome: Sendable, Equatable {
    /// The store holds no journal row.
    case nothingToDo
    /// The server had upgraded in place: the account is a member now.
    case upgraded
    /// The new device's creation was finished: it replaced the guest.
    case finished
    /// The server had not upgraded: the row is gone.
    case notUpgraded
    /// The server replaced the token: the same-device password sign-in finishes it.
    case needsPassword
    /// Nothing could be decided now; the next acquisition or removal reads again.
    case unresolved
}

/// How "Finish creating your account" ended.
package enum GuestFinishOutcome: Sendable, Equatable {
    /// The account is a member on its own device.
    case finished
    /// The password was refused; the sheet asks again.
    case passwordRefused
    /// The device was not continued; the store retires.
    case continuityFailed
    /// The guest is not owned in this process now.
    case unavailable
    /// The sign-in failed otherwise.
    case failed(SignInFailure)
}

/// What a commit of a member token did.
private enum MemberCommit {
    /// The token is a member's and so is the registry row.
    case committed
    /// The device's keys are not what the server lists.
    case continuityFailed
    /// Nothing was committed.
    case notCommitted(NetworkFailure)
}

/// A guest this process owns, with what the upgrade reads from its owner: the row, the stored token, the journal step,
/// the device's identity keys and the owner's refresher.
struct OwnedGuest: Sendable {
    /// The registry row.
    let row: RegisteredAccount
    /// The stored access token.
    let token: AccessToken
    /// The journal step.
    let step: GuestUpgradeLookup
    /// The store's device identity keys.
    let keys: DeviceIdentityKeys
    /// The owner's token refresher.
    let refresher: TokenRefresher
    /// The owner's writer.
    let writer: FencedWriter
    /// The process's clocks: the `now` of the upgrade's transactions (backbone 3.7).
    let time: TimeSource

    /// `guest` as owned in this process, writing with `time`'s continuous clock.
    static func of(_ guest: AccountKey, coordinator: OwnershipCoordinator, registry: AccountRegistry, time: TimeSource) async -> OwnedGuestLookup {
        guard case .found(let row) = try? await registry.account(guest) else {
            return .notOwned
        }
        guard case .guest = row.access else {
            return .notAGuest
        }
        guard let runtime = await coordinator.runtime(of: guest), case .running(let refresher) = runtime.refresher else {
            return .notOwned
        }
        let writer = runtime.writer
        do {
            let read = try await writer.write(.job(JobName("guest.upgrade"), TraceID.random()), context: Self.context(time)) { txn throws(StoreFailure) in
                guard case .found(let credentials) = try CredentialsRecord.read(in: txn), case .found(let account) = try OlmAccountStore.account(in: txn) else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "a guest store without credentials or an Olm account"))
                }
                let keys = account.identityKeys
                return GuestStoreRead(
                    token: credentials.access, step: try GuestUpgradeRecord.read(in: txn),
                    keys: DeviceIdentityKeys(ed25519: keys.ed25519, curve25519: keys.curve25519))
            }.value
            return .owned(OwnedGuest(row: row, token: read.token, step: read.step, keys: read.keys, refresher: refresher, writer: writer, time: time))
        } catch {
            return .notOwned
        }
    }

    /// Changes the journal in one fenced transaction.
    func journal(_ change: GuestUpgradeJournalChange) async throws(StoreFailure) {
        _ = try await writer.write(.job(JobName("guest.upgrade"), TraceID.random()), context: Self.context(time)) { txn throws(StoreFailure) in
            switch change {
            case .write(let step): try GuestUpgradeRecord.write(step, in: &txn)
            case .delete: try GuestUpgradeRecord.delete(in: &txn)
            }
        }
    }

    /// The commit context of the upgrade's transactions, stamped with `time`'s continuous clock as every other commit of
    /// the process is (CR-W6-4), so a test's manual clock stamps them too.
    private static func context(_ time: TimeSource) -> CommitContext {
        let now = time.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// What the store gave the upgrade.
private struct GuestStoreRead: Sendable {
    /// The access token.
    let token: AccessToken
    /// The journal step.
    let step: GuestUpgradeLookup
    /// The device's identity keys.
    let keys: DeviceIdentityKeys
}

/// Whether a guest is owned here.
enum OwnedGuestLookup: Sendable {
    /// Owned.
    case owned(OwnedGuest)
    /// The row is not a guest's (any more).
    case notAGuest
    /// No owner in this process, or no row.
    case notOwned
}
