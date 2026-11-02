internal import FabricPresentation
internal import SwiftUI

/// The room settings form (ES 1.8.1): name, topic, who can join, who can read earlier messages and encryption, saved as
/// the changes the user made, one result line per change. An account not offered room settings (a guest on a server
/// before v1.2, ES 1.4.7) sees them read-only, without Save (DESIGN 3.18.11).
///
/// ```swift
/// RoomSettingsView(model: model)
/// ```
struct RoomSettingsView: View {
    /// The model whose state is shown.
    let model: RoomSettingsModel
    /// The name field; empty until the settings shown have been copied in.
    @State private var name = ""
    /// The topic field.
    @State private var topic = ""
    /// Who can join.
    @State private var joinRule = RoomJoinRule.invite
    /// What new members can read.
    @State private var history = RoomHistory.shared
    /// Whether the room is encrypted.
    @State private var encrypted = false
    /// Whether guests may join.
    @State private var guestsAllowed = false

    /// One screen per state.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(RoomCopy.settingsTitle)
                .font(.title2)
            switch model.state {
            case .editing(let settings):
                switch model.changeAvailability {
                case .offered:
                    fields(current: settings)
                        .onAppear { copy(settings) }
                        .onChange(of: settings) { _, newer in copy(newer) }
                case .needsFullAccount, .notOfferedByServer:
                    readOnly(settings)
                }
            case .confirmingEncryption:
                confirmation
            case .confirmingGuestsOff:
                guestsOffConfirmation
            case .saving(let done, _):
                results(done)
                BusyRow(text: RoomCopy.working, cancelLabel: nil) {}
            case .saved(let all):
                results(all)
                HStack {
                    Spacer()
                    TextButton(title: RoomCopy.done) { model.dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    /// The settings as the fields hold them now.
    private var draft: RoomSettings {
        RoomSettings(name: name, topic: topic, joinRule: joinRule, history: history, encrypted: encrypted, guests: guestsAllowed ? .allowed : .notAllowed)
    }

    /// Copies the settings shown into the fields.
    private func copy(_ settings: RoomSettings) {
        name = settings.name
        topic = settings.topic
        joinRule = settings.joinRule
        history = settings.history
        encrypted = settings.encrypted
        guestsAllowed = settings.guests == .allowed
    }

    /// The fields and the save button.
    private func fields(current: RoomSettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(RoomCopy.nameField, text: $name)
                .accessibilityLabel(RoomCopy.nameField)
            TextField(RoomCopy.topicField, text: $topic)
                .accessibilityLabel(RoomCopy.topicField)
            Picker(selection: $joinRule) {
                ForEach(model.pickableJoinRules(current: current.joinRule), id: \.self) { rule in
                    Text(RoomCopy.joinRule(rule)).tag(rule)
                }
            } label: {
                Text(RoomCopy.joinRuleField)
            }
            Picker(selection: $history) {
                ForEach([RoomHistory.invited, .joined, .shared, .worldReadable], id: \.self) { visibility in
                    Text(RoomCopy.history(visibility)).tag(visibility)
                }
            } label: {
                Text(RoomCopy.historyField)
            }
            Toggle(isOn: $guestsAllowed) {
                Text(RoomCopy.guestsField)
            }
            Toggle(isOn: $encrypted) {
                Text(RoomCopy.encryptionField)
            }
            .disabled(current.encrypted)
            HStack {
                Spacer()
                TextButton(title: RoomCopy.saveButton) { model.save(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == current)
            }
        }
    }

    /// The settings as values, for an account not offered changes.
    private func readOnly(_ settings: RoomSettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(RoomCopy.nameField, value: settings.name)
            LabeledContent(RoomCopy.topicField, value: settings.topic)
            LabeledContent(RoomCopy.joinRuleField, value: RoomCopy.joinRule(settings.joinRule))
            LabeledContent(RoomCopy.historyField, value: RoomCopy.history(settings.history))
            LabeledContent(RoomCopy.guestsField, value: settings.guests == .allowed ? RoomCopy.settingOn : RoomCopy.settingOff)
            LabeledContent(RoomCopy.encryptionField, value: settings.encrypted ? RoomCopy.settingOn : RoomCopy.settingOff)
        }
    }

    /// A guest's confirmation of keeping guests out (ES 1.4.7): Cancel is the default.
    private var guestsOffConfirmation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(GuestCopy.stopAllowingGuestsTitle)
                .font(.headline)
            Text(GuestCopy.stopAllowingGuestsBody)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextButton(title: RoomCopy.cancel) { model.declineGuestsOff() }
                    .keyboardShortcut(.defaultAction)
                Spacer()
                TextButton(title: GuestCopy.stopAllowingGuestsButton) { model.confirmGuestsOff() }
            }
        }
    }

    /// The confirmation of switching encryption on.
    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(RoomCopy.encryptionConfirmTitle)
                .font(.headline)
            Text(RoomCopy.encryptionConfirmBody)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                TextButton(title: RoomCopy.cancel) { model.declineEncryption() }
                Spacer()
                TextButton(title: RoomCopy.encryptionConfirmButton) { model.confirmEncryption() }
            }
        }
    }

    /// One line per change made so far.
    private func results(_ results: [RoomSettingResult]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, result in
                if case .applied? = result.outcome {
                    SuccessRow(text: RoomCopy.result(result))
                } else {
                    NoticeRow(text: RoomCopy.result(result))
                }
            }
        }
    }
}
