internal import FabricPresentation
internal import FabricCore
internal import FabricNotify
internal import FabricRuntime
internal import SwiftUI

/// Settings → Notifications (ES 1.8.11, PN 1.12): the account's effective state in words, the switches that change it,
/// keywords, and the background helper's status with the button that fixes it.
///
/// Every control shows the setting the app read back; while a change is in flight the controls wait, and a change that
/// did not take effect says so under the form.
///
/// ```swift
/// NotificationSettingsView(model: model, actions: appActions)
/// ```
struct NotificationSettingsView: View {
    /// The model whose state is shown.
    let model: NotificationSettingsModel
    /// Where the helper's fix leads.
    let actions: any BannerActions
    /// The new keyword.
    @State private var keyword = ""

    /// The pane.
    var body: some View {
        let snapshot = model.state.snapshot
        Form {
            Section {
                Text(NotificationCopy.state(snapshot.effective))
                    .fixedSize(horizontal: false, vertical: true)
                if snapshot.everythingOff {
                    NoticeRow(text: NotificationCopy.everythingOff)
                    button(NotificationCopy.turnEverythingBackOn) { model.apply(.rule(.disableEverythingOff)) }
                        .gated(model.availability(of: .pushRules), .pushRules)
                }
            }
            Section {
                toggle(NotificationCopy.onThisMac, isOn: snapshot.deviceDelivery == .on) { model.apply(.deviceDelivery($0 ? .on : .off)) }
                privacyPicker(snapshot)
                Group {
                    groupPicker(snapshot)
                    toggle(NotificationCopy.directChats, isOn: snapshot.directChats == .on) { model.apply(.rule(.directChats($0 ? .on : .off))) }
                    toggle(NotificationCopy.calls, isOn: snapshot.calls == .on) { model.apply(.rule(.calls($0 ? .on : .off))) }
                    toggle(NotificationCopy.invites, isOn: snapshot.invites == .on) { model.apply(.rule(.invites($0 ? .on : .off))) }
                }
                .gated(model.availability(of: .pushRules), .pushRules)
            }
            Section {
                toggle(NotificationCopy.background, isOn: snapshot.background == .on) { model.apply(.backgroundDelivery($0 ? .on : .off)) }
                Text(NotificationCopy.backgroundExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                helperLine(snapshot.agent)
            }
            Section {
                keywordRows(snapshot.keywords)
                    .gated(model.availability(of: .pushRules), .pushRules)
            } header: {
                Text(NotificationCopy.keywords)
            }
            if !snapshot.roomRules.isEmpty {
                Section {
                    ForEach(snapshot.roomRules, id: \.room) { entry in
                        roomRow(entry)
                    }
                    .gated(model.availability(of: .setRoomNotificationLevel), .setRoomNotificationLevel)
                } header: {
                    Text(NotificationCopy.rooms)
                }
            }
            if let notice = model.state.notice {
                NoticeRow(text: NotificationCopy.notice(notice))
            }
        }
        .formStyle(.grouped)
        .disabled(model.state.pending != nil)
    }

    /// One room with its own setting and the picker that changes it.
    private func roomRow(_ entry: RoomRuleEntry) -> some View {
        Picker(
            selection: Binding(get: { entry.setting }, set: { model.apply(.rule(.room(entry.room, $0))) })
        ) {
            ForEach([RoomNotificationSetting.allMessages, .mentionsAndKeywords, .mute, .defaultSetting], id: \.self) { setting in
                Text(NotificationCopy.roomSetting(setting)).tag(setting)
            }
        } label: {
            Text(entry.name?.revealForDisplay() ?? entry.room.rawValue)
        }
    }

    /// The privacy picker.
    private func privacyPicker(_ snapshot: NotificationSettingsSnapshot) -> some View {
        Picker(
            selection: Binding(get: { snapshot.privacy }, set: { model.apply(.privacy($0)) })
        ) {
            ForEach(NotificationPrivacy.allCases, id: \.self) { level in
                Text(NotificationCopy.privacy(level)).tag(level)
            }
        } label: {
            Text(NotificationCopy.privacy)
        }
    }

    /// The group rooms picker.
    private func groupPicker(_ snapshot: NotificationSettingsSnapshot) -> some View {
        Picker(
            selection: Binding(get: { snapshot.groupRooms }, set: { model.apply(.rule(.groupRooms($0))) })
        ) {
            Text(NotificationCopy.groupRooms(.everyMessage)).tag(GroupRoomsSetting.everyMessage)
            Text(NotificationCopy.groupRooms(.mentionsAndKeywordsOnly)).tag(GroupRoomsSetting.mentionsAndKeywordsOnly)
        } label: {
            Text(NotificationCopy.groupRooms)
        }
    }

    /// The background helper's status and its fix.
    private func helperLine(_ line: AgentStatusLine) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                Text(NotificationCopy.agent(line))
                    .fixedSize(horizontal: false, vertical: true)
            } label: {
                Text(NotificationCopy.helper)
            }
            if case .unavailable(let problem) = line, let fix = BannerContent.button(for: problem) {
                button(BannerCopy.label(of: fix)) { actions.perform(fix) }
            }
        }
    }

    /// The keywords with their remove buttons and the field that adds one.
    @ViewBuilder private func keywordRows(_ keywords: [String]) -> some View {
        ForEach(keywords, id: \.self) { word in
            HStack {
                Text(word)
                Spacer()
                button(NotificationCopy.remove) { model.apply(.rule(.removeKeyword(word))) }
            }
        }
        HStack {
            TextField(NotificationCopy.newKeyword, text: $keyword)
                .accessibilityLabel(NotificationCopy.newKeyword)
                .onSubmit { add() }
            button(NotificationCopy.add) { add() }
                .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    /// Adds the typed keyword.
    private func add() {
        let word = keyword.trimmingCharacters(in: .whitespaces)
        guard !word.isEmpty else {
            return
        }
        model.apply(.rule(.addKeyword(word)))
        keyword = ""
    }

    /// A switch with a text label.
    private func toggle(_ title: String, isOn: Bool, set: @escaping @MainActor (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: set)) {
            Text(title)
        }
    }

    /// A button with a text label.
    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text(title)
        }
    }
}
