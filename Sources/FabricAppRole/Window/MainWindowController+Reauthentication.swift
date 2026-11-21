internal import FabricPresentation
internal import AppKit
package import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricRuntime
internal import FabricStore
package import FabricUI
internal import os

/// Re-authentication of the shown account after a soft logout (ES 1.4.5, EI 1.11): the banner's Sign In Again opens
/// FabricUI's re-authentication sheet, a sign-in page in a sheet on the main window (DESIGN 3.22.10), over EI's
/// executor, bound to the account's own user and device (`FlowsReauthentication`
/// with the store's device identity keys for the continuity check and the owner's token refresher, the one writer of the
/// new pair, waited for while the coordinator re-acquires the soft-logged-out account), offering every method the
/// homeserver's discovery lists. Nothing is deleted by any outcome; the sheet closes
/// once the session resumed, the device was replaced, or another process already resumed it, and whenever the user
/// closes it (its ×, Escape or Cancel), which leaves the account soft logged out with its banner.
extension MainWindowController {
    /// Opens the re-authentication sheet of the shown account, once it is prepared; the account's scope holds the
    /// preparation, so an account that leaves meanwhile gets no sheet and no message.
    package func presentReauthentication() {
        guard let session, let reauthentication = processParts?.reauthentication else {
            return
        }
        let surface = session.surface
        let prepare = reauthenticationPreparation
        let revision = accountPresentationRevision
        session.ui.spawn { [weak self] ui in
            let prepared = await prepare(surface, reauthentication)
            guard let self, self.accountPresentationRevision == revision, self.session?.ui === ui else {
                return
            }
            switch prepared {
            case .ready(let model):
                let controller = FormHosting.reauthentication(
                    model, options: self.parts.displayOptions, account: surface.account.userId.rawValue
                ) { [weak self, weak model] in
                    guard let self, case .reauthentication(let shown) = self.form?.kind, shown === model else {
                        return
                    }
                    self.closeForm()
                }
                self.present(.reauthentication(model), in: ui, controller: controller)
                guard case .reauthentication(let shown) = self.form?.kind, shown === model else {
                    return
                }
                self.statistics.reauthenticationSheets += 1
                self.follow(model)
            case .notNeeded:
                ui.inform(AppCopy.reauthenticationNotNeeded, on: self.window)
            case .unavailable:
                ui.inform(AppCopy.reauthenticationUnavailable, on: self.window)
            }
        }
    }

    /// The sheet's model for `surface`'s account, or why none can be offered now.
    static func prepareReauthentication(of surface: AccountSurface, with parts: ReauthenticationParts) async -> ReauthenticationPreparation {
        let row: RegisteredAccount
        do throws(RegistryFailure) {
            guard case .found(let found) = try await parts.registry.account(surface.key) else {
                return .notNeeded
            }
            row = found
        } catch {
            Log.ui.error("the registry could not be read for re-authentication: \(cases: error)")
            return .unavailable
        }
        guard case .softLoggedOut = row.stage else {
            return .notNeeded
        }
        guard let runtime = await surface.owner.runtime(), case .running(let refresher) = runtime.refresher else {
            return .unavailable
        }
        let keys: DeviceIdentityKeys
        do {
            let read = try await surface.readers.read { snapshot throws(StoreFailure) -> DeviceIdentityKeys? in
                guard case .found(let account) = try OlmAccountStore.account(in: snapshot) else {
                    return nil
                }
                let keys = account.identityKeys
                return DeviceIdentityKeys(ed25519: keys.ed25519, curve25519: keys.curve25519)
            }.value
            guard let read else {
                return .unavailable
            }
            keys = read
        } catch {
            Log.ui.error("the device keys could not be read for re-authentication: \(cases: error)")
            return .unavailable
        }
        guard case .ready(let profile) = await parts.flows.discover(.url(row.homeserver)) else {
            return .unavailable
        }
        let backend = FlowsReauthentication(flows: parts.flows, account: row, keys: keys, refresher: refresher, registry: parts.registry)
        return .ready(ReauthenticationModel(backend: backend, options: SignInOptions(profile)))
    }

    /// Closes the sheet once `model` reached an end that leaves nothing to do.
    private func follow(_ model: ReauthenticationModel) {
        let state = withObservationTracking {
            model.state
        } onChange: { [weak self, weak model] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak model] in
                    guard let self, let model else {
                        return
                    }
                    self.follow(model)
                }
            }
        }
        switch state {
        case .choosing, .working, .checking:
            return
        case .resumed, .deviceReplaced, .notNeeded:
            guard case .reauthentication(let shown) = form?.kind, shown === model else {
                return
            }
            closeForm()
        }
    }
}

/// What re-authentication runs through: EI's sign-in executor (its browser stages through the window's web
/// authenticator, whose callbacks the composition hands over) and the registry.
package struct ReauthenticationParts {
    /// The executor.
    package let flows: SignInFlows
    /// The browser sheet of OAuth and single sign-on.
    package let authenticator: SystemWebAuthenticator
    /// The registry, which moves `softLoggedOut` to `active`.
    package let registry: AccountRegistry

    /// Parts of their values.
    package init(flows: SignInFlows, authenticator: SystemWebAuthenticator, registry: AccountRegistry) {
        self.flows = flows
        self.authenticator = authenticator
        self.registry = registry
    }
}

/// What preparing the sheet found.
package enum ReauthenticationPreparation {
    /// The sheet's model.
    case ready(ReauthenticationModel)
    /// The account is not soft logged out (any more).
    case notNeeded
    /// The account's owner, device keys or homeserver cannot be reached now.
    case unavailable
}
