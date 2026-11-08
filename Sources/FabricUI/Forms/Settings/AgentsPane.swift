internal import AppKit
internal import Observation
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

    /// The help line naming the helper.
    package static func uses(_ path: String) -> String {
        "Uses \(path)"
    }
}

/// An app in the Agents pane's card: its name and its status line ("Can read", "Waiting for you", …).
nonisolated package struct AgentAppRow: Sendable, Hashable {
    /// The app's name, as Fabric measured it.
    package let name: String
    /// Its status line.
    package let status: String

    /// A row of its parts.
    package init(name: String, status: String) {
        self.name = name
        self.status = status
    }
}

/// What the Agents pane shows (3.24.13).
nonisolated package struct AgentsFacts: Sendable, Equatable {
    /// Whether agent access is on.
    package var enabled: Bool
    /// The apps, pending requests first.
    package var apps: [AgentAppRow]
    /// This bundle's helper path, which Copy Setup writes into the set-up.
    package var helperPath: String

    /// Facts of their parts.
    package init(enabled: Bool, apps: [AgentAppRow], helperPath: String) {
        self.enabled = enabled
        self.apps = apps
        self.helperPath = helperPath
    }
}

/// What the Agents pane's rows do.
nonisolated package enum AgentsAction: Sendable, Hashable {
    /// Turns agent access on or off.
    case enable(Bool)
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
/// and inert.
struct AgentsPane: View {
    /// The pane's model.
    let model: AgentsPaneModel
    /// The chosen set-up target.
    @State private var target = 0

    /// The pane.
    var body: some View {
        let facts = model.facts
        VStack(alignment: .leading, spacing: 0) {
            PrefsSection(AgentsCopy.agentAccess) {
                PrefsCheckboxRow(AgentsCopy.letApps, help: AgentsCopy.letAppsHelp, isOn: Binding(get: { facts.enabled }, set: { model.perform(.enable($0)) }))
                if !facts.enabled {
                    PrefsText(AgentsCopy.turnOn, role: .prefsDescription, colour: .fixed(.metaText)).padding(.bottom, 10)
                }
            }
            Group {
                PrefsSectionDivider()
                PrefsSection(AgentsCopy.setUp) {
                    HStack(alignment: .center, spacing: 8) {
                        PopUpButton(items: AgentsCopy.targets, selection: $target).controlSize(.large).frame(minWidth: 240, alignment: .leading).fixedSize()
                            .accessibilityLabel(AgentsCopy.setUp)
                        Button(AgentsCopy.copySetup) { model.perform(.copySetup(target)) }.controlSize(.large).accessibilityLabel(AgentsCopy.copySetup)
                    }
                    PrefsText(AgentsCopy.uses(facts.helperPath), role: .prefsHelp, colour: .fixed(.metaText)).lineLimit(1).truncationMode(.middle)
                        .padding(.top, 4).padding(.bottom, 10)
                }
                PrefsSectionDivider()
                PrefsSection(AgentsCopy.apps) {
                    PrefsListCard(rows: facts.apps.map(\.name), empty: AgentsCopy.noApps) { name in
                        if let app = facts.apps.first(where: { $0.name == name }) {
                            VStack(alignment: .leading, spacing: 0) {
                                PrefsText(app.name, role: .prefsLabel, colour: .fixed(.bodyText))
                                PrefsText(app.status, role: .prefsDescription, colour: .fixed(.metaText))
                            }
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
            .opacity(facts.enabled ? 1 : 0.5)
            .disabled(!facts.enabled)
        }
    }
}

extension SettingsPaneViews {
    /// Agents.
    package static func agents(_ model: AgentsPaneModel) -> AnyView {
        AnyView(AgentsPane(model: model))
    }
}
