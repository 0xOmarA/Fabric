internal import AppKit
package import Foundation
package import FabricCore
internal import FabricComponents
internal import FabricTextLayout

/// Describes one administration section. The Settings tab owns its native hierarchy and fitting constraints.
@MainActor
package final class RoomSettingsSection {
    /// One control's action, retained with the content that names its subject.
    package final class Command: NSObject {
        /// The visible control title for links, member actions and remedies.
        let title: String
        /// Whether the action changes shared room state on the first click.
        let reach: FirstClickReach
        /// Acts on the captured room, member or setting.
        private let perform: @MainActor () -> Void

        /// Binds the control to its subject before the card is rendered.
        package init(_ title: String, reach: FirstClickReach = .onlyHere, perform: @escaping @MainActor () -> Void) {
            self.title = title
            self.reach = reach
            self.perform = perform
        }

        /// Handles both native activation and the row's accessibility action.
        @objc fileprivate func activate(_ sender: Any?) { perform() }
    }

    /// Feedback may appear within a section or below its card.
    package enum Feedback {
        /// A pending operation with a visible description.
        case progress(String)
        /// A problem with an optional local remedy.
        case problem(String, remedy: Command? = nil)

        /// Constructs the standard status and binds its remedy to this operation.
        fileprivate func makeView() -> NSView {
            switch self {
            case .progress(let description):
                let sentence = FormKit.label(description, font: FormKit.metaFont, ink: .metaText)
                return AppKitFormLayout.submissionProgress(indicator: SlackSpinnerView(), sentence: sentence)
            case .problem(let description, let remedy):
                return FormWeatherLine(
                    description, buttonTitle: remedy?.title, target: remedy, action: remedy.map { _ in #selector(Command.activate(_:)) },
                    reach: remedy?.reach ?? .onlyHere)
            }
        }
    }

    /// The content and controls supported by the administration sheet.
    package enum Row {
        /// A setting's value and optional editing link.
        case value(label: String, value: String, placeholder: Bool = false, line: String? = nil, link: Command? = nil)
        /// A policy and the role that may change it.
        case pair(label: String, value: String, explanation: String?)
        /// A confirmed switch and the change available to this account.
        case toggle(title: String, line: String, isOn: Bool, change: (@MainActor () -> Void)?)
        /// A button that can occupy a whole row.
        case action(symbol: SymbolName?, command: Command)
        /// A named member and action associated with that identity.
        case person(user: String, name: UserText, lines: [String], spoken: String, button: Command?, avatars: (any RoomAvatarImages)?,
                    room: RoomId, progress: String? = nil, role: String? = nil)
        /// Explanatory or empty-state copy.
        case note(String)
        /// An inline status or remedy.
        case feedback(Feedback)
    }

    /// Keeps AppKit's weak action targets alive while the tab displays this section.
    private let commands: [Command]
    /// The tab mounts this fitted section as a unit.
    let view: NSView

    /// Renders one section from its content and the actions allowed by the current state.
    package init(_ title: String, rows: [Row], readOnly: Bool = false, footer: Feedback? = nil, headed: Bool = true) {
        var targets: [Command] = []
        let selector = #selector(Command.activate(_:))
        // A section can list several alternative addresses or servers under one label.
        let labels = rows.compactMap { row -> String? in
            if case .value(let label, _, _, _, _) = row { return label }
            return nil
        }
        let counts = Dictionary(grouping: labels, by: { $0 }).mapValues(\.count)
        let entries = rows.map { row -> RoomSettingsCardLayout.Entry in
            let content: SettingsRow
            let command: Command?
            switch row {
            case .value(let label, let value, let placeholder, let line, let link):
                command = link
                content = .label(label: label, value: value, placeholder: placeholder, line: line, glyph: nil,
                                 link: link.map { ($0.title, selector) }, monospaced: false, repeated: counts[label, default: 0] > 1)
            case .pair(let label, let value, let explanation):
                command = nil
                content = .pair(label: label, value: value, explanation: explanation)
            case .toggle(let title, let line, let isOn, let change):
                command = change.map { Command(title, perform: $0) }
                content = .toggle(title: title, line: line, isOn: isOn, action: command.map { _ in selector })
            case .action(let symbol, let action):
                command = action
                content = .action(symbol: symbol, title: action.title, action: selector)
            case .person(let user, let name, let lines, let spoken, let button, let avatars, let room, let progress, let role):
                command = button
                content = .person(SettingsPersonRow(user: user, name: name, lines: lines, spoken: spoken,
                                                   button: button.map { ($0.title, selector) }, avatars: avatars, room: room, progress: progress, role: role))
            case .note(let text):
                command = nil
                content = .note(text)
            case .feedback(let feedback):
                if case .problem(_, let remedy) = feedback { command = remedy } else { command = nil }
                content = .status(feedback.makeView())
            }
            if let command { targets.append(command) }
            return SettingsCardView.entry(of: content, target: command, reach: command?.reach ?? .onlyHere)
        }
        if case .problem(_, let remedy?) = footer { targets.append(remedy) }
        commands = targets
        let card = SettingsCardView(entries: entries, readOnly: readOnly)
        card.setAccessibilityLabel(title)
        let heading = FormKit.label(title, font: FabricFont.font(size: AppKitSettingsCardSection.titleSize, weight: .bold, design: .standard), ink: .bodyText)
        view = headed ? AppKitSettingsCardSection.make(title: heading, card: card, footer: footer?.makeView()) : card
    }
}
