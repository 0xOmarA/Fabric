internal import AppKit
internal import FabricComponents
internal import FabricStrings
internal import Foundation
internal import SwiftUI

/// The current identity server stays selected until the account's addresses have been read.
nonisolated package enum IdentityAddressCheck: Sendable, Equatable {
    /// No server change needs an address check.
    case idle
    /// The account's existing addresses are being read.
    case checking
    /// Those addresses could not be read. The current server is retained and the check can be retried.
    case unreadable
}

/// The status of the choice while the account's addresses are being read.
nonisolated package enum IdentityAddressCheckCopy {
    /// The current choice is kept while gathering the facts.
    package static let checking = "Checking which addresses people can find…"
    /// Explains why the current server is still selected.
    package static let unreadable = "Fabric couldn’t check which addresses people can find. Your identity server hasn’t changed."
}

/// What Server Settings' identity server section shows (DESIGN 3.24.4), read by the composition from the account's
/// `m.identity_server` and its homeserver's discovery. The section is absent when the form's `identityServer` is nil.
nonisolated package struct IdentityServerFacts: Sendable, Equatable {
    /// The account's choice.
    package var current: IdentityServerShown
    /// The server the homeserver's discovery suggests, when it is not the one in use.
    package var suggestion: IdentityServerSuggestion?
    /// The line under the pop-up when the last choice could not be saved.
    package var failure: String?
    /// Whether the server in use has terms the user has not accepted: Accept Terms… shows, and inviting by email waits
    /// for them.
    package var termsMissing: Bool
    /// The check for the pending server change.
    package var addressCheck: IdentityAddressCheck

    /// Facts of their parts.
    package init(
        current: IdentityServerShown, suggestion: IdentityServerSuggestion?, failure: String? = nil, termsMissing: Bool = false,
        addressCheck: IdentityAddressCheck = .idle
    ) {
        self.current = current
        self.suggestion = suggestion
        self.failure = failure
        self.termsMissing = termsMissing
        self.addressCheck = addressCheck
    }

    /// The pop-up's entries: Ask when needed (only while nothing is chosen), the server in use, the suggestion under
    /// its "Suggested by" header, None, a separator, then Other….
    package var entries: [IdentityServerEntry] {
        var entries: [IdentityServerEntry] = []
        switch current {
        case .askWhenNeeded: entries.append(.item(.askWhenNeeded, L10n.identityServerAskWhenNeeded()))
        case .server(let name): entries.append(.item(.current, name))
        case .unusable: entries.append(.item(.current, L10n.identityServerUnusable()))
        case .none: break
        }
        if let suggestion {
            entries.append(.header(L10n.identityServerSuggestedBy(server: suggestion.by)))
            entries.append(.item(.suggested, suggestion.server))
        }
        entries.append(.item(.none, L10n.identityServerNone()))
        entries.append(.separator)
        entries.append(.item(.other, L10n.identityServerOther()))
        return entries
    }

    /// The item checked in the pop-up.
    package var checked: IdentityServerItem {
        switch current {
        case .askWhenNeeded: .askWhenNeeded
        case .server, .unusable: .current
        case .none: .none
        }
    }
}

/// The account's identity server choice as the section names it.
nonisolated package enum IdentityServerShown: Sendable, Equatable {
    /// Not chosen yet.
    case askWhenNeeded
    /// This server, by its name ("id.example.org").
    case server(String)
    /// None.
    case none
    /// A setting that names no usable server.
    case unusable
}

/// The homeserver's suggestion.
nonisolated package struct IdentityServerSuggestion: Sendable, Equatable {
    /// The suggested server's name.
    package let server: String
    /// The homeserver's name, which suggests it.
    package let by: String

    /// `server`, suggested by `by`.
    package init(server: String, by: String) {
        self.server = server
        self.by = by
    }
}

/// One entry of the identity server pop-up.
nonisolated package enum IdentityServerEntry: Sendable, Equatable {
    /// A choice with its title.
    case item(IdentityServerItem, String)
    /// A section header (`NSMenuItem.sectionHeader`), never chosen.
    case header(String)
    /// A separator.
    case separator
}

/// A choice of the identity server pop-up.
nonisolated package enum IdentityServerItem: Sendable, Hashable {
    /// Ask when needed: writes nothing.
    case askWhenNeeded
    /// The server in use: writes nothing.
    case current
    /// The suggested server: checked, then written.
    case suggested
    /// None: writes `"base_url": null`.
    case none
    /// Other…: opens the address sheet.
    case other
}

/// What the identity server section and its sheet ask the composition to do.
nonisolated package enum IdentityServerAction: Sendable, Hashable {
    /// The user chose an item of the pop-up.
    case choose(IdentityServerItem)
    /// Checks the old server's addresses again before applying the selected change.
    case retryAddressCheck
    /// The sheet's Use with the typed address.
    case use(String)
    /// The sheet's Cancel or close ×; Cancel stops a check that runs.
    case closeSheet
    /// Accept Terms…: puts the server's missing terms to the user.
    case acceptTerms
    /// The terms sheet's Agree.
    case agreeTerms
    /// The terms sheet's Not Now or close ×.
    case declineTerms
    /// The question before leaving an identity server that finds the account: Continue, stopping people from finding the
    /// account by each of these addresses there first, then switching as chosen.
    case leave(stopping: [String])
    /// The question's Cancel or close ×: nothing is stopped and the identity server stays.
    case stay
}

/// The question before the account leaves an identity server that may find it by its addresses (DESIGN 3.24.4): None,
/// the suggestion or Other… would leave the person findable there, with the boxes that stop it gone once another server
/// is chosen, so Fabric asks first and offers to stop each.
nonisolated package struct IdentityServerLeaveState: Sendable, Hashable {
    /// The server the account leaves.
    package let server: String
    /// The addresses it may find the account by, in the account's order.
    package let addresses: [String]
    /// The addresses whose stop succeeded during this question.
    package var stopped: Set<String>
    /// Whether the stops run.
    package var stopping: Bool
    /// What went wrong with the last stop, when one failed: nothing was switched.
    package var problem: String?

    /// A question about `addresses` at `server`.
    package init(server: String, addresses: [String], stopped: Set<String> = [], stopping: Bool = false, problem: String? = nil) {
        self.server = server
        self.addresses = addresses
        self.stopped = stopped
        self.stopping = stopping
        self.problem = problem
    }

    /// The addresses that still offer the stop action.
    package var pendingAddresses: [String] {
        addresses.filter { !stopped.contains($0) }
    }
}

/// Where the identity server sheet stands.
nonisolated package enum IdentityServerSheetState: Sendable, Hashable {
    /// The address field, with the last check's problem.
    case entering(problem: String?)
    /// The typed server is being checked.
    case checking
}

/// The identity server section of Server Settings (3.24.4): its description, the pop-up without a label of its own,
/// the statement of what the identity server learns, and the line when a choice could not be saved.
struct IdentityServerSection: View {
    /// The form.
    let model: AccountFormModel
    /// The section's facts.
    let facts: IdentityServerFacts

    /// The section.
    var body: some View {
        PrefsSection(L10n.identityServerTitle(), description: L10n.identityServerDescription()) {
            LabeledFormRow(
                style: .select, label: nil as EmptyView?,
                help: PrefsText(L10n.identityServerLearns(), role: .prefsHelp, colour: .fixed(.metaText))
            ) {
                IdentityServerPopUp(entries: facts.entries, checked: facts.checked) { model.perform(.identityServer(.choose($0))) }
                    .accessibilityLabel(L10n.identityServerTitle())
            }
            switch facts.addressCheck {
            case .idle:
                EmptyView()
            case .checking:
                FormFeedbackLine(.progress) {
                    SlackSpinner().frame(width: FormFeedbackStyle.progressSide, height: FormFeedbackStyle.progressSide)
                } words: {
                    PrefsText(IdentityAddressCheckCopy.checking, role: .prefsHelp, colour: .fixed(.metaText))
                } action: {
                    EmptyView()
                }
            case .unreadable:
                PrefsStatusLine(IdentityAddressCheckCopy.unreadable, button: PrefsButton(AccountFormCopy.tryAgain) {
                    model.perform(.identityServer(.retryAddressCheck))
                })
            }
            if facts.termsMissing {
                PrefsText(L10n.identityServerTermsMissing(), role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.bottom, 8)
                PrefsButtonRow([PrefsButton(L10n.identityServerAcceptTerms(), reach: .others) { model.perform(.identityServer(.acceptTerms)) }]).padding(.bottom, 10)
            }
            if let failure = facts.failure {
                PrefsErrorLine(failure).padding(.bottom, 10)
            }
        }
    }
}

/// The identity server pop-up: Slack's select (`PrefsSelectButton`) whose menu carries a section header and a
/// separator, which the plain item list of `PopUpButton` cannot. A long server name truncates in the middle, with the
/// whole name as the tooltip.
struct IdentityServerPopUp: NSViewRepresentable {
    /// The entries.
    let entries: [IdentityServerEntry]
    /// The checked item.
    let checked: IdentityServerItem
    /// Called with the chosen item.
    let choose: (IdentityServerItem) -> Void

    /// The select.
    func makeNSView(context: Context) -> PrefsSelectButton {
        let button = PrefsSelectButton()
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        (button.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        return button
    }

    /// Rebuilds the menu when the entries changed and checks the chosen item.
    func updateNSView(_ button: PrefsSelectButton, context: Context) {
        button.contrast = context.environment.fabricContrast
        context.coordinator.choose = choose
        if context.coordinator.entries != entries {
            context.coordinator.entries = entries
            button.removeAllItems()
            for (index, entry) in entries.enumerated() {
                switch entry {
                case .item(_, let title):
                    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                    item.tag = index
                    button.menu?.addItem(item)
                case .header(let title):
                    button.menu?.addItem(NSMenuItem.sectionHeader(title: title))
                case .separator:
                    button.menu?.addItem(.separator())
                }
            }
            button.invalidateIntrinsicContentSize()
        }
        if let index = entries.firstIndex(where: { if case .item(let item, _) = $0 { item == checked } else { false } }) {
            button.selectItem(withTag: index)
            button.toolTip = button.titleOfSelectedItem
        }
        button.needsDisplay = true
    }

    /// As wide as the widest item, at least 240 pt and at most the measure; 36 pt tall.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PrefsSelectButton, context: Context) -> CGSize? {
        CGSize(width: PopUpButton.width(fitting: nsView.intrinsicContentSize.width), height: PrefsSelectButton.height)
    }

    /// The coordinator that reports the choice.
    func makeCoordinator() -> Coordinator {
        Coordinator(choose: choose)
    }

    /// Reports the chosen item.
    @MainActor
    final class Coordinator: NSObject {
        /// Called with the chosen item.
        var choose: (IdentityServerItem) -> Void
        /// The entries the menu shows.
        var entries: [IdentityServerEntry] = []

        /// A coordinator calling `choose`.
        init(choose: @escaping (IdentityServerItem) -> Void) {
            self.choose = choose
        }

        /// The person chose an item.
        @objc func changed(_ sender: NSPopUpButton) {
            guard let tag = sender.selectedItem?.tag, entries.indices.contains(tag), case .item(let item, _) = entries[tag] else {
                return
            }
            choose(item)
        }
    }
}

/// The Identity Server sheet (3.24.4, [C67], 420 pt): one address field, Cancel and Use; while the server is checked,
/// "Checking…" with a small spinner at the leading end of the button row, the field and Use disabled, and Cancel stops
/// the check. The check's problem shows under the field.
struct IdentityServerSheet: View {
    /// The form.
    let model: AccountFormModel
    /// The typed address.
    @State private var address = ""

    /// The sheet.
    var body: some View {
        let state = model.identityServerSheet ?? .entering(problem: nil)
        let checking = state == .checking
        FormSheet(L10n.identityServerSheetTitle(), size: .compact, leading: checking ? AnyView(progress) : nil, close: close) {
            PrefsTextInput(L10n.identityServerAddressPlaceholder(), text: $address).disabled(checking)
            if case .entering(.some(let problem)) = state {
                PrefsErrorLine(problem)
            }
        } footer: {
            Button(AccountFormCopy.cancel, action: close).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(AccountFormCopy.cancel)
            Button(L10n.identityServerUse()) { model.perform(.identityServer(.use(address))) }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize()
                .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.identityServerUse())
                .disabled(checking || address.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    /// "Checking…" with its spinner.
    private var progress: some View {
        FormFeedbackLine(.progress) {
            SlackSpinner()
        } words: {
            PrefsText(L10n.identityServerChecking(), role: .prefsHelp, colour: .fixed(.metaText))
        } action: {
            EmptyView()
        }
    }

    /// Cancel and the close ×.
    private func close() {
        model.perform(.identityServer(.closeSheet))
    }
}

/// The sheet Server Settings show: the terms sheet while the identity server's terms are asked (over the Identity
/// Server sheet when its check asked), else the Identity Server sheet.
struct IdentityServerSheets: View {
    /// The form.
    let model: AccountFormModel

    /// The sheet.
    var body: some View {
        if let leave = model.identityServerLeave {
            IdentityServerLeaveSheet(model: model, state: leave)
        } else if let terms = model.termsSheet {
            IdentityTermsSheet(
                terms: terms, agree: { model.perform(.identityServer(.agreeTerms)) }, decline: { model.perform(.identityServer(.declineTerms)) }
            )
            .id(terms)
        } else {
            IdentityServerSheet(model: model)
        }
    }
}

/// The question before leaving an identity server that may find the account (3.24.4, [C67], 420 pt): the addresses it
/// may find the account by, each with a box, checked, that stops it there first; Continue stops the checked ones, then
/// switches; a stop that fails says so and nothing switches; Cancel changes nothing.
struct IdentityServerLeaveSheet: View {
    /// The form.
    let model: AccountFormModel
    /// The question.
    let state: IdentityServerLeaveState
    /// The addresses whose box the person unchecked.
    @State private var kept: Set<String> = []

    /// The sheet.
    var body: some View {
        FormSheet(L10n.identityServerLeaveTitle(), size: .compact, allowsClose: !state.stopping, close: close) {
            PrefsText(L10n.identityServerLeaveBody(server: state.server), role: .prefsBody, colour: .fixed(.bodyText))
            VStack(alignment: .leading, spacing: PrefsRadioGroup.spacing) {
                ForEach(state.addresses, id: \.self) { address in
                    if state.stopped.contains(address) {
                        PrefsText(Self.stopCompleted(address), role: .prefsBody, colour: .fixed(.metaText))
                    } else {
                        PrefsChoiceLine(
                            kind: .checkbox, title: L10n.identityServerLeaveStop(address: address), help: nil, isOn: !kept.contains(address),
                            titleColour: .fixed(.bodyText), helpColour: .fixed(.metaText)
                        ) { toggle(address) }
                    }
                }
            }
            .disabled(state.stopping)
            if state.stopping {
                FormFeedbackLine(.progress) {
                    SlackSpinner()
                } words: {
                    PrefsText("Stopping discovery…", role: .prefsBody, colour: .fixed(.bodyText))
                } action: {
                    EmptyView()
                }
            }
            if let problem = state.problem {
                PrefsErrorLine(problem)
            }
        } footer: {
            Button(AccountFormCopy.cancel, action: close).buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.cancelAction)
                .accessibilityLabel(AccountFormCopy.cancel).disabled(state.stopping)
            Button(AccountFormCopy.continueTitle) { model.perform(.identityServer(.leave(stopping: state.pendingAddresses.filter { !kept.contains($0) }))) }
                .buttonStyle(PrefsButtonStyle(.primary)).firstClick(.others).fixedSize().keyboardShortcut(.defaultAction)
                .accessibilityLabel(AccountFormCopy.continueTitle).disabled(state.stopping)
        }
    }

    /// A completed stop has a status line and no remaining choice.
    private static func stopCompleted(_ address: String) -> String {
        "Discovery stopped for \(address)."
    }

    /// Checks or unchecks `address`'s box.
    private func toggle(_ address: String) {
        if kept.contains(address) {
            kept.remove(address)
        } else {
            kept.insert(address)
        }
    }

    /// Cancel: nothing changes.
    private func close() {
        model.perform(.identityServer(.stay))
    }
}
