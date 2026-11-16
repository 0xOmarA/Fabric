internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricRuntime
internal import FabricStrings
internal import FabricUI
internal import Foundation

/// Server Settings' identity server section over one account's `IdentityServerSettings` (DESIGN 3.24.4): its facts for
/// the form, and the pop-up's and sheet's actions. Choosing Ask when needed or the server in use writes nothing;
/// the suggestion and Other…'s address are checked first and written only when they passed; None writes
/// `"base_url": null`. A check's problem shows under the sheet's field, a write that failed under the pop-up.
@MainActor
final class IdentityServerPane {
    /// The account's row.
    private let settings: IdentityServerSettings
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
    init(settings: IdentityServerSettings, form: @escaping () -> AccountFormModel?, tasks: ModelTasks, redraw: @escaping () -> Void) {
        self.settings = settings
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
            failure: failure, termsMissing: termsMissing)
    }

    /// Carries out `action`.
    func perform(_ action: IdentityServerAction) {
        switch action {
        case .choose(.askWhenNeeded), .choose(.current):
            return
        case .choose(.other):
            form()?.showIdentityServerSheet(.entering(problem: nil))
        case .choose(.none):
            failure = nil
            check?.cancel()
            check = nil
            tasks.spawn { [weak self] in
                guard let self else {
                    return
                }
                ended(await settings.turnOff(), typed: nil)
            }
        case .choose(.suggested):
            guard case .offered(_, .some(let suggested)) = settings.offer else {
                return
            }
            run(suggested.baseText, inSheet: false)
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
