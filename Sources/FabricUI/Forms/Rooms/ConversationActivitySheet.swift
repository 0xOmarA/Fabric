internal import AppKit
internal import FabricComponents
internal import FabricStrings
package import FabricSync
package import SwiftUI

/// Where the Activity sheet's save stands.
nonisolated package enum ConversationActivityPhase: Sendable, Hashable {
    /// The person chooses.
    case editing
    /// Save Changes could not be recorded on this Mac: the sheet keeps the choices and says so with Try Again.
    case failed
}

/// A conversation's Activity sheet (DESIGN 3.8.8.5): the conversation's choice for each kind of activity line, as
/// stored and as the person changed it in the sheet, with what Settings holds for each kind now, so "Same as Settings
/// (Shown)" names Settings' current choice and follows a change of Settings made while the sheet is open.
@MainActor
package final class ConversationActivityModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The choices as the account stores them, with Settings'.
    private var storedChoices: ConversationChoicesShown
    /// The person's changes in the sheet, by kind.
    private var storedEdits: [ActivityLineKind: ActivityLineChoice] = [:]
    /// Where the save stands.
    private var storedPhase = ConversationActivityPhase.editing
    /// Records the changes; the composition closes the sheet once they are recorded, or reports a failure.
    private let save: ([ActivityLineKind: ActivityLineOverride?]) -> Void

    /// The sheet over `choices`, saving through `save`.
    package init(choices: ConversationChoicesShown, save: @escaping ([ActivityLineKind: ActivityLineOverride?]) -> Void) {
        storedChoices = choices
        self.save = save
    }

    /// The stored choices with Settings'.
    package var choices: ConversationChoicesShown {
        registrar.access(self, keyPath: \.choices)
        return storedChoices
    }

    /// Where the save stands.
    package var phase: ConversationActivityPhase {
        registrar.access(self, keyPath: \.phase)
        return storedPhase
    }

    /// The choice the sheet shows for `kind`: the person's change, else the stored one.
    package func choice(of kind: ActivityLineKind) -> ActivityLineChoice {
        registrar.access(self, keyPath: \.choices)
        return storedEdits[kind] ?? ActivityLineChoice(storedChoices.overrides[kind])
    }

    /// The person chose `choice` for `kind`.
    package func choose(_ choice: ActivityLineChoice, for kind: ActivityLineKind) {
        registrar.withMutation(of: self, keyPath: \.choices) {
            storedEdits[kind] = choice
        }
    }

    /// Reset to Settings: every kind back to Same as Settings (saved with Save Changes).
    package func reset() {
        registrar.withMutation(of: self, keyPath: \.choices) {
            for kind in ActivityLineKind.allCases {
                storedEdits[kind] = .sameAsSettings
            }
        }
    }

    /// Whether Reset to Settings has something to do: a kind the sheet shows as other than Same as Settings.
    package var differsFromSettings: Bool {
        ActivityLineKind.allCases.contains { choice(of: $0) != .sameAsSettings }
    }

    /// The kinds whose shown choice differs from the stored one, with the override each stores (`nil` follows Settings).
    package var changes: [ActivityLineKind: ActivityLineOverride?] {
        registrar.access(self, keyPath: \.choices)
        var changes: [ActivityLineKind: ActivityLineOverride?] = [:]
        for (kind, edit) in storedEdits where edit != ActivityLineChoice(storedChoices.overrides[kind]) {
            changes[kind] = edit.override
        }
        return changes
    }

    /// Whether the rows may change: not when a newer version of Fabric wrote the choices.
    package var isEditable: Bool {
        choices.origin == .readable
    }

    /// Save Changes.
    package func saveChanges() {
        let changes = changes
        guard !changes.isEmpty, isEditable else {
            return
        }
        save(changes)
    }

    /// The account's choices changed (here, in Settings or on another Mac): the sheet shows them, keeping the person's
    /// changes.
    package func show(_ choices: ConversationChoicesShown) {
        guard choices != storedChoices else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.choices) {
            storedChoices = choices
        }
    }

    /// Save Changes could not be recorded.
    package func failed() {
        registrar.withMutation(of: self, keyPath: \.phase) {
            storedPhase = .failed
        }
    }
}

/// What a conversation's Activity sheet and row read: Settings' choice and the conversation's override of each kind.
nonisolated package struct ConversationChoicesShown: Sendable, Hashable {
    /// Every kind shown and none overridden.
    package static let standard = ConversationChoicesShown(settings: [:], overrides: [:], origin: .readable)

    /// Settings' choice of each kind (a kind absent shows).
    package let settings: [ActivityLineKind: ActivityLineSetting]
    /// The conversation's overrides.
    package let overrides: [ActivityLineKind: ActivityLineOverride]
    /// Whether this build may change the conversation's choices.
    package let origin: ActivityLinesOrigin

    /// Choices from their parts.
    package init(settings: [ActivityLineKind: ActivityLineSetting], overrides: [ActivityLineKind: ActivityLineOverride], origin: ActivityLinesOrigin) {
        self.settings = settings
        self.overrides = overrides
        self.origin = origin
    }

    /// The choices `settings` and `conversation` hold.
    package init(settings: ActivityLineSettings, conversation: ConversationActivityLines) {
        self.init(
            settings: Dictionary(uniqueKeysWithValues: ActivityLineKind.allCases.map { ($0, settings.setting(of: $0)) }),
            overrides: conversation.overrides, origin: conversation.origin)
    }

    /// Settings' choice of `kind`.
    package func setting(of kind: ActivityLineKind) -> ActivityLineSetting {
        settings[kind] ?? .show
    }

    /// The Activity row's value: Same as Settings, or Set for this conversation once any kind is overridden.
    package var rowValue: String {
        overrides.isEmpty ? L10n.detailsActivitySameAsSettings() : L10n.detailsActivitySetHere()
    }
}

/// The Activity sheet (DESIGN 3.8.8.5) in Slack's dialog (`FormSheet`, C67, 520 pt): the title "Activity in this
/// conversation" with the close ×, one sentence, one pop-up row per kind of activity line ("Same as Settings (Shown)",
/// "Always Show", "Always Hide"), Reset to Settings, then Cancel and Save Changes. Choices made here are the account's
/// and nobody else sees them, so no button refuses a first click. A document a newer version of Fabric wrote shows
/// read-only with a line saying why.
struct ConversationActivityView: View {
    /// The sheet's model.
    let model: ConversationActivityModel
    /// Closes the sheet.
    let close: () -> Void

    /// The sheet.
    var body: some View {
        FormSheet(L10n.activitySheetTitle(), size: .standard, close: close) {
            PrefsText(L10n.activitySheetLine(), role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            PrefsText("Example · Maya joined the conversation", role: .prefsHelp, colour: .fixed(.metaText))
            VStack(alignment: .leading, spacing: 12) {
                ForEach(ActivityLineKind.allCases, id: \.self) { kind in
                    PrefsPopUpRow(
                        ActivityLineCopy.label(kind),
                        items: ActivityLineChoice.allCases.map { ActivityLineCopy.choice($0, settings: model.choices.setting(of: kind)) },
                        selection: Binding(
                            get: { model.choice(of: kind).rawValue },
                            set: { index in
                                if let choice = ActivityLineChoice(rawValue: index) {
                                    model.choose(choice, for: kind)
                                }
                            }))
                }
            }
            .disabled(!model.isEditable)
            if !model.isEditable {
                PrefsText(ActivityLineCopy.newerVersion, role: .prefsHelp, colour: .fixed(.metaText))
            }
            Button(L10n.activityResetToSettings()) { model.reset() }.buttonStyle(PrefsButtonStyle(.standard)).firstClick(.onlyHere).fixedSize()
                .accessibilityLabel(L10n.activityResetToSettings()).disabled(!model.isEditable || !model.differsFromSettings)
            if model.phase == .failed {
                PrefsErrorLine(L10n.activitySaveFailed()) { model.saveChanges() }
            }
        } footer: {
            Button(L10n.activityCancel(), action: close).buttonStyle(PrefsButtonStyle(.standard)).firstClick(.onlyHere).fixedSize()
                .accessibilityLabel(L10n.activityCancel()).keyboardShortcut(.cancelAction)
            Button(L10n.activitySave()) { model.saveChanges() }.buttonStyle(PrefsButtonStyle(.primary)).firstClick(.onlyHere).fixedSize()
                .accessibilityLabel(L10n.activitySave()).keyboardShortcut(.defaultAction).disabled(!model.isEditable || model.changes.isEmpty)
        }
    }
}
