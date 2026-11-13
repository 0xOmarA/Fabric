internal import FabricAccount
internal import FabricAPI
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI
internal import Foundation

/// "Let people find me" on Account Information's email and phone card (DESIGN 3.24.2) over the account's
/// `ContactSettings`: a box per listed address while an identity server is chosen and the homeserver allows binding.
/// Checking a box opens a validation session at the identity server (its terms asked through the terms sheet when it
/// needs them), the confirmation sheet takes the code or waits for the link, and Continue binds the address through the
/// homeserver; unchecking unbinds it at once. After each change the addresses are looked up again.
@MainActor
final class FindMePane {
    /// The account's email and phone backend.
    private let contacts: ContactSettings
    /// The account's form.
    private let form: () -> AccountFormModel?
    /// The pane's background work.
    private let tasks: ModelTasks
    /// Redraws the form.
    private let redraw: () -> Void
    /// The terms sheet's presenter.
    private let terms: IdentityTermsAsk
    /// The validation session the confirmation sheet confirms.
    private var pending: IdentityValidationSession?
    /// Whether a bind or unbind runs.
    private var busy = false
    /// The line under the card after a change failed, until the next one.
    private var failure: String?

    /// The boxes of `contacts` drawn in `form`, redrawn through `redraw`, asking for terms through `terms`.
    init(contacts: ContactSettings, form: @escaping () -> AccountFormModel?, tasks: ModelTasks, terms: IdentityTermsAsk, redraw: @escaping () -> Void) {
        self.contacts = contacts
        self.form = form
        self.tasks = tasks
        self.terms = terms
        self.redraw = redraw
    }

    /// The boxes' facts, or nil while they are not drawn.
    var facts: FindMeFacts? {
        guard case .offered(let server) = contacts.findMe, case .loaded(let list) = contacts.contacts else {
            return nil
        }
        var boxes: [String: FindMeBox] = [:]
        for contact in list {
            boxes[contact.address] =
                switch contacts.findable[contact.address] {
                case .found: .checked
                case .notFound: .unchecked
                case .unknown, .none: .unknown
                }
        }
        return FindMeFacts(server: server.serverName, boxes: boxes, busy: busy, failure: failure)
    }

    /// A box was clicked: `on` starts finding the account by `address`, off stops it.
    func set(_ address: String, on: Bool) {
        guard case .loaded(let list) = contacts.contacts, let contact = list.first(where: { $0.address == address }), case .offered(let server) = contacts.findMe
        else {
            return
        }
        failure = nil
        busy = true
        redraw()
        let contacts = contacts
        let terms = terms
        let country = Locale.current.region?.identifier ?? "US"
        tasks.spawn { [weak self] in
            if on {
                let start = await contacts.startFindMe(contact, country: country, terms: terms)
                self?.started(start, address: address, server: server)
            } else {
                let outcome = await contacts.stopFindMe(contact)
                await self?.ended(outcome)
            }
        }
    }

    /// The confirmation sheet's Continue: submits `code` when one was typed, then binds the address.
    func submit(_ code: String) {
        guard let pending, case .confirming(let address, _, _) = form()?.findMeSheet else {
            return
        }
        form()?.showFindMeSheet(.finishing(address: address))
        let contacts = contacts
        let terms = terms
        let typed = code.trimmingCharacters(in: .whitespaces)
        tasks.spawn { [weak self] in
            let outcome = await contacts.finishFindMe(pending, code: typed.isEmpty ? nil : typed, terms: terms)
            guard let self else {
                return
            }
            if case .wrongCode = outcome {
                form()?.showFindMeSheet(.confirming(address: address, server: pending.server.serverName, problem: L10n.findMeWrongCode()))
                return
            }
            self.pending = nil
            form()?.showFindMeSheet(nil)
            await ended(outcome)
        }
    }

    /// The confirmation sheet's Cancel: binds nothing.
    func cancel() {
        pending = nil
        busy = false
        form()?.showFindMeSheet(nil)
        redraw()
    }

    /// Shows the confirmation sheet for a validation session, or the failure.
    private func started(_ start: FindMeStart, address: String, server: IdentityServerURL) {
        switch start {
        case .validating(let session):
            pending = session
            form()?.showFindMeSheet(.confirming(address: address, server: server.serverName, problem: nil))
        case .notOffered, .identityServerRefused, .ownerUnavailable:
            busy = false
            failure = L10n.findMeFailed()
            redraw()
        }
    }

    /// Ends a bind or unbind: the addresses are looked up again, or the failure is said.
    private func ended(_ outcome: FindMeOutcome) async {
        busy = false
        switch outcome {
        case .done, .cancelled:
            failure = nil
        case .wrongCode, .notOffered, .identityServerRefused, .ownerUnavailable, .ended:
            failure = L10n.findMeFailed()
        }
        redraw()
        await contacts.readFindable()
    }
}
