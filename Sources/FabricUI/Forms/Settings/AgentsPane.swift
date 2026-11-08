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

    /// Facts of their parts.
    package init(access: AgentAccessState, accessWriteFailed: Bool = false, apps: AgentAppsState, selectedRequest: String? = nil, helperPath: String) {
        self.access = access
        self.accessWriteFailed = accessWriteFailed
        self.apps = apps
        self.selectedRequest = selectedRequest
        self.helperPath = helperPath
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

extension SettingsPaneViews {
    /// Agents.
    package static func agents(_ model: AgentsPaneModel) -> AnyView {
        AnyView(AgentsPane(model: model))
    }
}
