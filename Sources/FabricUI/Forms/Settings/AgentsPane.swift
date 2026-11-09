internal import AppKit
package import SwiftUI

/// The sentences of Settings › Agents (3.24.13).
nonisolated package enum AgentsCopy {
    /// Agent access.
    package static let agentAccess = "Agent access"
    /// The checkbox.
    package static let letApps = "Let apps on this Mac use Fabric"
    /// Its help.
    package static let letAppsHelp =
        "Apps you approve can read your conversations and, if you allow it, send messages as you, also while Fabric is closed. Messages they read leave this Mac."
    /// The line under the checkbox while access is off.
    package static let turnOn = "Turn on agent access to let apps connect."
    /// Set up.
    package static let setUp = "Set up"
    /// The set-up targets, in the pop-up's order.
    package static let targets = ["Claude Code", "Claude Code with Live Events", "Claude Desktop", "Other App"]
    /// Copy Setup.
    package static let copySetup = "Copy Setup"
    /// Apps.
    package static let apps = "Apps"
    /// The empty card.
    package static let noApps = "No apps yet. Use Set Up to connect one."
    /// The card when the apps could not be read.
    package static let appsUnreadable = "Fabric couldn't read the apps that use it."
    /// The line under the checkbox when the preference could not be read.
    package static let accessUnreadable = "Fabric couldn't read whether agent access is on."
    /// The line under the checkbox when a change could not be kept.
    package static let accessFailed = "Fabric couldn't change agent access."
    /// Try Again.
    package static let tryAgain = "Try Again"
    /// The card while the apps are read.
    package static let appsReading = "Reading the apps that use Fabric…"
    /// A pending request's status.
    package static let waiting = "Waiting for you"
    /// A damaged request's name.
    package static let damagedRequest = "Damaged request"
    /// A damaged request's status.
    package static let damagedRequestStatus = "Fabric can't tell which app sent this request."
    /// An approved app that may read.
    package static let canRead = "Can read"
    /// An approved app that may read and send.
    package static let canReadAndSend = "Can read and send"
    /// A refused app.
    package static let notAllowed = "Not allowed"
    /// An app whose approval does not verify.
    package static let approvalDamaged = "Approval damaged"
    /// An approved app that holds no grant in effect.
    package static let noAccess = "No access"
    /// An approved app whose grants cannot be checked while an account's key cannot be read.
    package static let cantCheck = "Can't check now"
    /// The line under the card when a notice's request is no longer waiting.
    package static let requestGone = "This request is no longer waiting."
    /// The approval card's access pop-up (AA 4.5).
    package static let access = "Access"
    /// The access pop-up's items, Read Only first.
    package static let scopes = ["Read Only", "Read and Send"]
    /// The line under the card when a request waits but no agent of this build has published its catalog, so Fabric
    /// cannot say what the app would be allowed to do and offers no approval (AA 4.3).
    package static let agentNotStarted = "Fabric's agent hasn't started yet."
    /// The encrypted-conversations option, on by default (AA 4.2).
    package static let includeEncrypted = "Include encrypted conversations"
    /// The confirmation before a first message to someone new (AA 4.2), shown under Read and Send.
    package static let askNewPeople = "Ask before messaging someone new"
    /// The confirmation before a join (AA 4.2), shown under Read and Send.
    package static let askJoining = "Ask before joining conversations"
    /// The acknowledgement a host warning needs before Allow (AA 4.5).
    package static let understand = "I understand"
    /// The footnote every approval shows (AA 4.5).
    package static let approvalFootnote =
        "Messages this app reads, including encrypted ones, are sent to the app and the AI service it uses, and may be stored there. Anything people write in your conversations can try to steer it."
    /// The default button, also Escape (AA 4.5).
    package static let dontAllow = "Don't Allow"
    /// Grants the access chosen.
    package static let allow = "Allow"
    /// The answer could not be written.
    package static let approvalFailed = "Fabric couldn't save your answer. Try again."

    /// Opens the selected request's approval sheet.
    package static let review = "Review\u{2026}"

    /// The approval's title (AA 4.5), naming the measured app.
    package static func approvalTitle(_ name: String) -> String {
        "Allow \u{201C}\(name)\u{201D} to use Fabric?"
    }

    /// The request's code, matching the client's message (AA 4.5).
    package static func requestLine(_ code: String) -> String {
        "Request \(code)"
    }

    /// The help line naming the helper.
    package static func uses(_ path: String) -> String {
        "Uses \(path)"
    }

    /// The setup Copy Setup copies for the target at `index` of `targets` (agent access 3.9), with this bundle's helper.
    package static func setup(target index: Int, helperPath: String) -> String {
        switch index {
        case 0: "claude mcp add --scope user fabric -- \"\(helperPath)\""
        case 1: "claude mcp add --scope user fabric-live -- \"\(helperPath)\" --claude-channel"
        case 2: "{\"mcpServers\": {\"fabric\": {\"command\": \"\(helperPath)\"}}}"
        default: helperPath
        }
    }
}

/// An app in the Agents pane's card (3.24.13): its name and its status line, and for a pending request its code.
nonisolated package struct AgentAppRow: Sendable, Hashable {
    /// What identifies the row in the card: the client's key or a request's code.
    package let id: String
    /// The app's name, as Fabric measured it.
    package let name: String
    /// Its status line.
    package let status: String
    /// A pending request's code ("K7Q-42F").
    package let request: String?

    /// A row of its parts.
    package init(id: String, name: String, status: String, request: String? = nil) {
        self.id = id
        self.name = name
        self.status = status
        self.request = request
    }
}

/// Whether agent access is on, as this Mac's preference reads.
nonisolated package enum AgentAccessState: Sendable, Hashable {
    /// Being read.
    case reading
    /// On or off.
    case known(Bool)
    /// The preference could not be read.
    case unreadable
}

/// The apps card's content.
nonisolated package enum AgentAppsState: Sendable, Hashable {
    /// Being read.
    case reading
    /// The apps, pending requests first.
    case listed([AgentAppRow])
    /// The apps could not be read.
    case unreadable
}

/// What the Agents pane shows (3.24.13).
nonisolated package struct AgentsFacts: Sendable, Equatable {
    /// Whether agent access is on.
    package var access: AgentAccessState
    /// Whether the last change of agent access could not be kept (the checkbox shows the stored value).
    package var accessWriteFailed: Bool
    /// The apps.
    package var apps: AgentAppsState
    /// The request a notice named, which the card selects.
    package var selectedRequest: String?
    /// This bundle's helper path, which Copy Setup writes into the set-up.
    package var helperPath: String
    /// The approval sheet shown now (AA 4.5), `nil` while none is.
    package var approval: AgentApproval?
    /// Whether the last answer on the approval sheet could not be written (the sheet stays, saying so).
    package var approvalFailed: Bool
    /// Whether the last Review… found the request waiting with no catalog published by the agent, so no approval is
    /// offered (AA 4.3).
    package var agentNotStarted: Bool

    /// Facts of their parts.
    package init(
        access: AgentAccessState, accessWriteFailed: Bool = false, apps: AgentAppsState, selectedRequest: String? = nil, helperPath: String,
        approval: AgentApproval? = nil, approvalFailed: Bool = false, agentNotStarted: Bool = false
    ) {
        self.access = access
        self.accessWriteFailed = accessWriteFailed
        self.apps = apps
        self.selectedRequest = selectedRequest
        self.helperPath = helperPath
        self.approval = approval
        self.approvalFailed = approvalFailed
        self.agentNotStarted = agentNotStarted
    }

    /// Whether the sections under the checkbox are live: only while access is known to be on.
    package var enabled: Bool {
        access == .known(true)
    }

    /// The number of requests waiting, which the pane list's Agents row counts.
    package var pendingRequests: Int {
        guard case .listed(let rows) = apps else {
            return 0
        }
        return rows.filter { $0.request != nil }.count
    }
}

/// What the Agents pane's rows do.
nonisolated package enum AgentsAction: Sendable, Hashable {
    /// Turns agent access on or off.
    case enable(Bool)
    /// Reads the preference and the apps again.
    case reread
    /// Copies the set-up of the target at an index of `AgentsCopy.targets`.
    case copySetup(Int)
    /// Review…: opens the approval sheet of the pending request with this code (AA 4.5).
    case review(String)
    /// Allow on the approval sheet of the request with this code, with what the person chose.
    case allow(String, AgentApprovalChoice)
    /// Don't Allow (also Escape) on the approval sheet of the request with this code.
    case deny(String)
}

/// One pending request's approval sheet as Fabric draws it (AA 4.5; DESIGN.md 3.24.13): every line comes from the
/// request Fabric measured and verified, never from what the client declares about itself.
nonisolated package struct AgentApproval: Sendable, Hashable {
    /// The request's code ("K7Q-42F"), which the client's message names too.
    package let code: String
    /// The title: "Allow “Claude Code” to use Fabric?", or Fabric's own for unsigned code.
    package let title: String
    /// The secondary lines under the title, in order: an unsigned program's path, the signer line, the declared name
    /// when it differs.
    package let lines: [String]
    /// The warning for the client's kind, `nil` for an application started by macOS.
    package let warning: String?
    /// Whether Allow waits for "I understand" (every host kind but an application, and every unsigned program).
    package let needsAcknowledgement: Bool
    /// The accounts the request was verified on, one checkbox each.
    package let accounts: [AgentApprovalAccount]
    /// What Read Only lets the app do: one clause per class the running agent's catalog offers there (AA 4.2, 4.5);
    /// `nil` for a catalog that offers nothing at Read Only.
    package let readOnlySentence: String?
    /// What Read and Send lets the app do, generated the same way.
    package let readAndSendSentence: String?

    /// An approval of its parts.
    package init(
        code: String, title: String, lines: [String], warning: String?, needsAcknowledgement: Bool, accounts: [AgentApprovalAccount],
        readOnlySentence: String?, readAndSendSentence: String?
    ) {
        self.code = code
        self.title = title
        self.lines = lines
        self.warning = warning
        self.needsAcknowledgement = needsAcknowledgement
        self.accounts = accounts
        self.readOnlySentence = readOnlySentence
        self.readAndSendSentence = readAndSendSentence
    }

    /// The sentence of the scope `choice` has chosen.
    package func sentence(for choice: AgentApprovalChoice) -> String? {
        choice.readAndSend ? readAndSendSentence : readOnlySentence
    }

    /// The sheet's starting choice (AA 4.5): Read Only, every account on, encrypted conversations included, both
    /// confirmations off and nothing acknowledged, so Allow alone never grants more than reading.
    package var initialChoice: AgentApprovalChoice {
        AgentApprovalChoice(
            readAndSend: false, accounts: Set(accounts.map(\.id)), includeEncrypted: true, askNewPeople: false, askJoining: false, understood: false)
    }
}

/// One account of an approval sheet.
nonisolated package struct AgentApprovalAccount: Sendable, Hashable {
    /// The account's key.
    package let id: String
    /// Its user ID, as its checkbox names it.
    package let name: String

    /// An account of its parts.
    package init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// What the person chose on an approval sheet.
nonisolated package struct AgentApprovalChoice: Sendable, Hashable {
    /// The Access pop-up: Read and Send when on, Read Only when off.
    package var readAndSend: Bool
    /// The accounts checked, by key.
    package var accounts: Set<String>
    /// "Include encrypted conversations".
    package var includeEncrypted: Bool
    /// "Ask before messaging someone new" (only under Read and Send).
    package var askNewPeople: Bool
    /// "Ask before joining conversations" (only under Read and Send).
    package var askJoining: Bool
    /// "I understand".
    package var understood: Bool

    /// A choice of its parts.
    package init(readAndSend: Bool, accounts: Set<String>, includeEncrypted: Bool, askNewPeople: Bool, askJoining: Bool, understood: Bool) {
        self.readAndSend = readAndSend
        self.accounts = accounts
        self.includeEncrypted = includeEncrypted
        self.askNewPeople = askNewPeople
        self.askJoining = askJoining
        self.understood = understood
    }

    /// Whether Allow is enabled for `approval`: an account is checked and, where the kind warns, "I understand" is on.
    package func canAllow(_ approval: AgentApproval) -> Bool {
        !accounts.isEmpty && (understood || !approval.needsAcknowledgement)
    }
}

/// The Agents pane's model.
package final class AgentsPaneModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The facts.
    private var storedFacts: AgentsFacts
    /// Carries out an action.
    package let perform: (AgentsAction) -> Void

    /// A model over `facts`.
    package init(facts: AgentsFacts, perform: @escaping (AgentsAction) -> Void) {
        storedFacts = facts
        self.perform = perform
    }

    /// The facts shown.
    package var facts: AgentsFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// The composition read new facts; turning access on or off shows at once.
    package func show(_ facts: AgentsFacts) {
        guard facts != storedFacts else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.facts) {
            storedFacts = facts
        }
    }
}

/// Settings › Agents (3.24.13): agent access, set up, and the apps card; with access off every section below is dimmed
/// and inert. A request a notice named is the card's chosen row.
struct AgentsPane: View {
    /// The pane's model.
    let model: AgentsPaneModel
    /// The chosen set-up target.
    @State private var target = 0
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The pane.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(AgentsCopy.agentAccess) {
                PrefsCheckboxRow(AgentsCopy.letApps, help: AgentsCopy.letAppsHelp, isOn: Binding(get: { facts.enabled }, set: { model.perform(.enable($0)) }))
                    .disabled(facts.access == .reading)
                if facts.accessWriteFailed || facts.access == .unreadable {
                    PrefsStatusLine(
                        facts.accessWriteFailed ? AgentsCopy.accessFailed : AgentsCopy.accessUnreadable,
                        button: PrefsButton(AgentsCopy.tryAgain) { model.perform(.reread) }
                    )
                    .padding(.bottom, 10)
                } else if facts.access == .known(false) {
                    PrefsText(AgentsCopy.turnOn, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.bottom, 10)
                }
            }
            Group {
                PrefsSectionDivider()
                PrefsSection(AgentsCopy.setUp) {
                    HStack(alignment: .center, spacing: 8) {
                        PopUpButton(items: AgentsCopy.targets, selection: $target).controlSize(.large).frame(minWidth: 240, alignment: .leading).fixedSize()
                            .accessibilityLabel(AgentsCopy.setUp)
                        Button(AgentsCopy.copySetup) { model.perform(.copySetup(target)) }.buttonStyle(PrefsButtonStyle()).accessibilityLabel(AgentsCopy.copySetup)
                    }
                    PrefsText(AgentsCopy.uses(facts.helperPath), role: .prefsHelp, colour: .fixed(.metaText)).lineLimit(1).truncationMode(.middle)
                        .padding(.top, 4).padding(.bottom, 10)
                }
                PrefsSectionDivider()
                PrefsSection(AgentsCopy.apps) {
                    apps(facts)
                }
            }
            .opacity(facts.enabled ? 1 : 0.5)
            .disabled(!facts.enabled)
        }
        .sheet(item: Binding(get: { model.facts.approval }, set: { shown in
            if shown == nil, let code = model.facts.approval?.code {
                model.perform(.deny(code))
            }
        })) { approval in
            AgentApprovalSheet(approval: approval, failed: model.facts.approvalFailed, perform: model.perform)
        }
    }

    /// The apps card, or the line in its place.
    @ViewBuilder private func apps(_ facts: AgentsFacts) -> some View {
        switch facts.apps {
        case .reading:
            PrefsStatusLine(AgentsCopy.appsReading).padding(.bottom, 10)
        case .unreadable:
            PrefsStatusLine(AgentsCopy.appsUnreadable, button: PrefsButton(AgentsCopy.tryAgain) { model.perform(.reread) }).padding(.bottom, 10)
        case .listed(let rows):
            PrefsListCard(rows: rows.map(\.id), empty: AgentsCopy.noApps) { id in
                if let app = rows.first(where: { $0.id == id }) {
                    row(app, chosen: app.request != nil && app.request == facts.selectedRequest)
                }
            }
            .padding(.bottom, 10)
            if let code = facts.selectedRequest, !rows.contains(where: { $0.request == code }) {
                PrefsText(AgentsCopy.requestGone, role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 10)
            } else if let code = facts.selectedRequest {
                Button(AgentsCopy.review) { model.perform(.review(code)) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                    .accessibilityLabel(AgentsCopy.review).padding(.bottom, 10)
                if facts.agentNotStarted {
                    PrefsText(AgentsCopy.agentNotStarted, role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 10)
                }
            }
        }
    }

    /// One app: its name over its status, the chosen row tinted.
    private func row(_ app: AgentAppRow, chosen: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PrefsText(app.name, role: .prefsLabel, colour: .fixed(.bodyText))
            PrefsText(app.status, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous).fill(chosen ? Color(nsColor: FabricColor.color(.fixed(.selectedCardTint), contrast: contrast)) : .clear)
                .padding(.horizontal, -6).padding(.vertical, 2)
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The approval sheet of a pending request (AA 4.5; DESIGN.md 3.24.13): the measured app's title and signer lines, the
/// request's code, the kind's warning with "I understand", the Access pop-up (Read Only first) with its sentence, one
/// checkbox per account, "Include encrypted conversations", the two confirmations only under Read and Send, the
/// footnote, and Don't Allow (the default button and Escape) before Allow, so Return never grants.
private struct AgentApprovalSheet: View {
    /// The request's approval.
    let approval: AgentApproval
    /// Whether the last answer could not be written.
    let failed: Bool
    /// Carries out Allow or Don't Allow.
    let perform: (AgentsAction) -> Void
    /// What the person chose so far.
    @State private var choice: AgentApprovalChoice?

    /// The sheet.
    var body: some View {
        let current = choice ?? approval.initialChoice
        PrefsSheet(approval.title, close: { perform(.deny(approval.code)) }) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(approval.lines, id: \.self) { line in
                    PrefsText(line, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                }
                PrefsText(AgentsCopy.requestLine(approval.code), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
                if let warning = approval.warning {
                    PrefsText(warning, role: .prefsBody, colour: .fixed(.bodyText)).padding(.top, 6)
                }
                if approval.needsAcknowledgement {
                    PrefsCheckboxRow(AgentsCopy.understand, isOn: binding(current, \.understood))
                }
                HStack(spacing: 8) {
                    PrefsText(AgentsCopy.access, role: .prefsLabel, colour: .fixed(.bodyText))
                    PopUpButton(items: AgentsCopy.scopes, selection: Binding(get: { current.readAndSend ? 1 : 0 }, set: { index in
                        var next = current
                        next.readAndSend = index == 1
                        choice = next
                    })).fixedSize().accessibilityLabel(AgentsCopy.access)
                }
                .padding(.top, 6)
                if let sentence = approval.sentence(for: current) {
                    PrefsText(sentence, role: .prefsHelp, colour: .fixed(.metaText))
                }
                ForEach(approval.accounts, id: \.id) { account in
                    PrefsCheckboxRow(account.name, isOn: Binding(get: { current.accounts.contains(account.id) }, set: { on in
                        var next = current
                        if on {
                            next.accounts.insert(account.id)
                        } else {
                            next.accounts.remove(account.id)
                        }
                        choice = next
                    }))
                }
                PrefsCheckboxRow(AgentsCopy.includeEncrypted, isOn: binding(current, \.includeEncrypted))
                if current.readAndSend {
                    PrefsCheckboxRow(AgentsCopy.askNewPeople, isOn: binding(current, \.askNewPeople))
                    PrefsCheckboxRow(AgentsCopy.askJoining, isOn: binding(current, \.askJoining))
                }
                PrefsText(AgentsCopy.approvalFootnote, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 6)
                if failed {
                    PrefsStatusLine(AgentsCopy.approvalFailed)
                }
            }
        } footer: {
            Button(AgentsCopy.dontAllow) { perform(.deny(approval.code)) }.buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.defaultAction)
                .accessibilityLabel(AgentsCopy.dontAllow)
            Button(AgentsCopy.allow) { perform(.allow(approval.code, current)) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                .accessibilityLabel(AgentsCopy.allow).disabled(!current.canAllow(approval))
        }
    }

    /// A checkbox's binding to one flag of the choice.
    private func binding(_ current: AgentApprovalChoice, _ flag: WritableKeyPath<AgentApprovalChoice, Bool>) -> Binding<Bool> {
        Binding(get: { current[keyPath: flag] }, set: { on in
            var next = current
            next[keyPath: flag] = on
            choice = next
        })
    }
}

extension AgentApproval: Identifiable {
    /// The request's code.
    package var id: String {
        code
    }
}

extension SettingsPaneViews {
    /// Agents.
    package static func agents(_ model: AgentsPaneModel) -> AnyView {
        AnyView(AgentsPane(model: model))
    }
}
