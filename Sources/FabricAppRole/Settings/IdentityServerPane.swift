internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricUI
internal import Foundation
internal import os

/// Server Settings' identity server section over one account's `IdentityServerSettings` (DESIGN 3.24.4): its facts for
/// the form, and the pop-up's and sheet's actions. Choosing Ask when needed or the server in use writes nothing;
/// the suggestion and Other…'s address are checked first and written only when they passed; None writes
/// `"base_url": null`. A check's problem shows under the sheet's field, a write that failed under the pop-up.
///
/// Leaving a server that may find the account by its addresses (None, the suggestion, Other…) asks first (A7): the
/// addresses the server finds the account by, or could not be looked up, each with a box that stops it there before the
/// switch (`ContactSettings.stopFindMe`). A stop that fails is said under the boxes and nothing is switched; Cancel
/// leaves everything as it was. Once another server is chosen, the boxes that would stop it are gone.
@MainActor
final class IdentityServerPane {
    /// The account's row.
    private let settings: IdentityServerSettings
    /// The account's addresses, which the server the account leaves may find it by.
    private let contacts: ContactSettings
    /// The choice the question waits on, while it shows.
    private var leaving: IdentityServerSwitch?
    /// Identifies the one leave question allowed to show progress or switch the server.
    private var leaveGeneration: UInt64 = 0
    /// The requested choice until the check can name the old server's addresses.
    private var checkingChoice: IdentityServerSwitch?
    /// The visible state of the address check under the current selection.
    private var addressCheck: IdentityAddressCheck = .idle
    /// The account's form.
    private let form: () -> AccountFormModel?
    /// The pane's background work.
    private let tasks: ModelTasks
    /// Redraws the form.
    private let redraw: () -> Void
    /// The check that runs, which Cancel stops.
    private var check: ModelTask?
    /// The line under the pop-up after a write that failed, until the next choice.
    private var failure: String?
    /// The terms sheet's presenter, which the identity session asks (the find-me boxes share it).
    let terms: IdentityTermsAsk

    /// The section of `settings` drawn in `form`, redrawn through `redraw`, its work in `tasks`.
    init(
        settings: IdentityServerSettings, contacts: ContactSettings, form: @escaping () -> AccountFormModel?, tasks: ModelTasks,
        redraw: @escaping () -> Void
    ) {
        self.settings = settings
        self.contacts = contacts
        self.form = form
        self.tasks = tasks
        self.redraw = redraw
        terms = IdentityTermsAsk { shown in form()?.showTermsSheet(shown) }
    }

    /// The section's facts, or nil while the row is not offered.
    var facts: IdentityServerFacts? {
        guard case .offered(let choice, let suggested) = settings.offer else {
            return nil
        }
        let current: IdentityServerShown =
            switch choice {
            case .askWhenNeeded: .askWhenNeeded
            case .server(let server): .server(server.serverName)
            case .none: .none
            case .unusable: .unusable
            }
        let termsMissing: Bool = if case .missing = settings.terms { true } else { false }
        return IdentityServerFacts(
            current: current, suggestion: suggested.map { IdentityServerSuggestion(server: $0.serverName, by: settings.homeserverName) },
            failure: failure, termsMissing: termsMissing, addressCheck: addressCheck)
    }

    /// Carries out `action`.
    func perform(_ action: IdentityServerAction) {
        guard form()?.identityServerLeave?.stopping != true else {
            return
        }
        switch action {
        case .choose(.askWhenNeeded), .choose(.current):
            return
        case .choose(.other):
            askBeforeLeaving(then: .other)
        case .choose(.none):
            // A check under way belongs to an earlier choice: it must not write its server after this one.
            check?.cancel()
            check = nil
            askBeforeLeaving(then: .none)
        case .choose(.suggested):
            askBeforeLeaving(then: .suggested)
        case .retryAddressCheck:
            guard addressCheck == .unreadable, let checkingChoice else { return }
            askBeforeLeaving(then: checkingChoice)
        case .leave(let stopping):
            leave(stopping: stopping)
        case .stay:
            abandonLeave()
            form()?.showIdentityServerLeave(nil)
            redraw()
        case .use(let typed):
            form()?.showIdentityServerSheet(.checking)
            run(typed, inSheet: true)
        case .closeSheet:
            terms.cancel()
            check?.cancel()
            check = nil
            form()?.showIdentityServerSheet(nil)
        case .acceptTerms:
            failure = nil
            let settings = settings
            let terms = terms
            tasks.spawn { [weak self] in
                let change = await settings.acceptTerms(interaction: .user(terms))
                self?.ended(change, typed: settings.offer.chosenServer?.baseText)
            }
        case .agreeTerms:
            terms.answer(.accept)
        case .declineTerms:
            terms.answer(.decline)
        }
    }

    /// Drops the active question so its pending work cannot bring it back on account teardown.
    func abandonLeave() {
        leaveGeneration &+= 1
        leaving = nil
        checkingChoice = nil
        addressCheck = .idle
    }

    /// Asks before `next` when the server in use may find the account by an address; otherwise switches at once. The
    /// addresses are read again first, so the question names what the server finds now; one that could not be looked up
    /// is named too, since it may be findable.
    private func askBeforeLeaving(then next: IdentityServerSwitch) {
        abandonLeave()
        form()?.showIdentityServerLeave(nil)
        let generation = leaveGeneration
        failure = nil
        let contacts = contacts
        // Nothing to ask while no server is in use for finding the account: the choice takes effect in this turn, so
        // Other… shows its sheet at once rather than a turn or more later.
        guard case .offered(let server) = contacts.findMe else {
            switchTo(next)
            return
        }
        checkingChoice = next
        addressCheck = .checking
        redraw()
        tasks.spawn { [weak self] in
            await contacts.refresh()
            guard let self, !Task.isCancelled, leaveGeneration == generation else {
                return
            }
            guard case .loaded(let list) = contacts.contacts else {
                addressCheck = .unreadable
                redraw()
                return
            }
            checkingChoice = nil
            addressCheck = .idle
            redraw()
            let addresses = list.map(\.address).filter { address in
                switch contacts.findable[address] {
                case .found, .unknown: true
                case .notFound, .none: false
                }
            }
            guard !addresses.isEmpty else {
                switchTo(next)
                return
            }
            leaving = next
            form()?.showIdentityServerLeave(IdentityServerLeaveState(server: server.serverName, addresses: addresses))
        }
    }

    /// Stops each selected address once, retaining the completed ones if a later stop is refused.
    private func leave(stopping: [String]) {
        guard let next = leaving, var shown = form()?.identityServerLeave, !shown.stopping else {
            return
        }
        let generation = leaveGeneration
        let selected = Set(stopping)
        let pending = shown.pendingAddresses.filter { selected.contains($0) }
        shown.stopping = true
        shown.problem = nil
        form()?.showIdentityServerLeave(shown)
        let contacts = contacts
        tasks.spawn { [weak self] in
            for address in pending {
                guard self?.isCurrentLeave(generation) == true else { return }
                let outcome: FindMeOutcome?
                if case .loaded(let list) = contacts.contacts, let contact = list.first(where: { $0.address == address }) {
                    outcome = await contacts.stopFindMe(contact)
                } else {
                    outcome = nil
                }
                guard self?.isCurrentLeave(generation) == true else { return }
                guard case .done? = outcome else {
                    shown.stopping = false
                    shown.problem = L10n.identityServerLeaveStopFailed(address: address, server: shown.server)
                    self?.form()?.showIdentityServerLeave(shown)
                    await contacts.readFindable()
                    return
                }
                shown.stopped.insert(address)
                self?.form()?.showIdentityServerLeave(shown)
            }
            await contacts.readFindable()
            guard let self, isCurrentLeave(generation) else { return }
            abandonLeave()
            form()?.showIdentityServerLeave(nil)
            switchTo(next)
        }
    }

    /// An answer may update only the original question while it is still stopping addresses.
    private func isCurrentLeave(_ generation: UInt64) -> Bool {
        !Task.isCancelled && leaveGeneration == generation && form()?.identityServerLeave?.stopping == true
    }

    /// Carries out the choice the question waited on, or one that needed no question.
    private func switchTo(_ next: IdentityServerSwitch) {
        switch next {
        case .other:
            form()?.showIdentityServerSheet(.entering(problem: nil))
        case .none:
            check?.cancel()
            check = nil
            tasks.spawn { [weak self] in
                guard let self else {
                    return
                }
                ended(await settings.turnOff(), typed: nil)
            }
        case .suggested:
            guard case .offered(_, .some(let suggested)) = settings.offer else {
                return
            }
            run(suggested.baseText, inSheet: false)
        }
    }

    /// Checks and uses the server `text` names, showing its outcome in the sheet when `inSheet`, else under the pop-up.
    private func run(_ text: String, inSheet: Bool) {
        failure = nil
        // A check under way belongs to an earlier choice: it must not write its server after this one.
        check?.cancel()
        let settings = settings
        let terms = terms
        check = tasks.spawnCancellable { [weak self] in
            let change = await settings.use(text, interaction: .user(terms))
            guard !Task.isCancelled, let self else {
                return
            }
            check = nil
            if inSheet {
                switch change {
                case .changed:
                    form()?.showIdentityServerSheet(nil)
                case .refused(let refusal):
                    form()?.showIdentityServerSheet(.entering(problem: Self.problem(refusal, typed: text)))
                case .notRecorded, .ownerUnavailable:
                    form()?.showIdentityServerSheet(.entering(problem: L10n.identityServerNotSaved()))
                }
            } else {
                ended(change, typed: text)
            }
        }
    }

    /// Shows the outcome of a choice made in the pop-up.
    private func ended(_ change: IdentityServerChange, typed: String?) {
        switch change {
        case .changed: failure = nil
        case .refused(let refusal): failure = Self.problem(refusal, typed: typed ?? "")
        case .notRecorded, .ownerUnavailable: failure = L10n.identityServerNotSaved()
        }
        redraw()
    }

    /// The sentence of a check's `refusal` of the server `typed` names.
    static func problem(_ refusal: IdentityServerCheckFailure, typed: String) -> String {
        let name = URLComponents(string: typed.trimmingCharacters(in: .whitespaces))?.host ?? typed
        switch refusal {
        case .address(.notHTTPS): return L10n.identityServerMustUseHTTPS()
        case .address(.malformed): return L10n.identityServerAddressInvalid()
        case .statusCheck(let failure), .registration(let failure), .hashDetails(let failure):
            if case .rejected = failure {
                return L10n.identityServerNotAnIdentityServer(server: name)
            }
            if case .protocolViolation = failure {
                return L10n.identityServerNotAnIdentityServer(server: name)
            }
            return L10n.identityServerNotResponding(server: name)
        case .noSupportedAlgorithm: return L10n.identityServerNotAnIdentityServer(server: name)
        case .terms: return L10n.identityServerTermsNotAccepted(server: name)
        }
    }
}

/// A choice of the pop-up that leaves the server in use.
private enum IdentityServerSwitch {
    /// None.
    case none
    /// The homeserver's suggestion.
    case suggested
    /// Other…, whose sheet opens.
    case other
}
