internal import AppKit
internal import FabricCore
internal import FabricNotify
internal import FabricPresentation
internal import FabricRuntime
internal import SwiftUI

/// Settings › Notifications (DESIGN.md 3.24.5, PN 1.12) in Slack's order: On this Mac (app-wide), then the chosen
/// account's How to notify you, What to notify you about and Keywords, groups 24 pt apart with no hairline as Slack's
/// "Messaging defaults" are (`preferences/003`), then Conversations with their own setting under a hairline, as Slack
/// rules off its exceptions (`preferences/010`). Every row
/// shows what the app read back; while a change is in flight the rows wait, and a change that did not take effect says
/// so under the pane.
///
/// ```swift
/// NotificationSettingsView(model: model, actions: appActions)
/// ```
struct NotificationSettingsView: View {
    /// The model whose state is shown.
    let model: NotificationSettingsModel
    /// Where the helper's fix and the system's notification settings lead.
    let actions: any BannerActions
    /// The Account pop-up, when two or more accounts are signed in.
    let accountPicker: AnyView?

    /// The pane.
    var body: some View {
        let snapshot = model.state.snapshot
        let full = model.availability(of: .pushRules) == .offered
        VStack(alignment: .leading, spacing: 0) {
            onThisMac(snapshot)
            PrefsGroupGap()
            if let accountPicker {
                accountPicker
            }
            if snapshot.everythingOff, full {
                PrefsBannerRow(
                    kind: .warning, text: BannerText(title: NotificationCopy.everythingOff, body: ""),
                    action: StateAction(title: NotificationCopy.turnEverythingBackOn) { model.apply(.rule(.disableEverythingOff)) })
            }
            howToNotify(snapshot)
            if full {
                PrefsGroupGap()
                whatToNotify(snapshot)
                PrefsGroupGap()
                PrefsSection(NotificationCopy.keywords, description: NotificationCopy.keywordsDescription) {
                    KeywordTokenField(keywords: snapshot.keywords, settled: model.state.pending == nil) { edits in model.applyKeywords(edits) }
                        .frame(width: PreferencesRows.measure, height: 28)
                    PrefsText(NotificationCopy.keywordsHelp, role: .prefsHelp, colour: .fixed(.metaText)).padding(.top, 4).padding(.bottom, 10)
                }
                if model.availability(of: .setRoomNotificationLevel) == .offered {
                    PrefsSectionDivider()
                    exceptions(snapshot.roomRules)
                }
            } else {
                PrefsGroupGap()
                PrefsText(NotificationCopy.guestLine, role: .prefsDescription, colour: .fixed(.prefsDescriptionText))
            }
            if let notice = model.state.notice {
                PrefsText(NotificationCopy.notice(notice), role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.top, 12)
            }
        }
        .disabled(model.state.pending != nil)
    }

    /// On this Mac: background delivery with the helper's state, its Login Items line, and the system's sounds and
    /// banners.
    private func onThisMac(_ snapshot: NotificationSettingsSnapshot) -> some View {
        PrefsSection(NotificationCopy.onThisMacSection) {
            PrefsCheckboxRow(
                NotificationCopy.background, help: NotificationCopy.backgroundExplanation + " " + NotificationCopy.helper + ": " + NotificationCopy.agent(snapshot.agent),
                isOn: Binding(get: { snapshot.background == .on }, set: { model.apply(.backgroundDelivery($0 ? .on : .off)) }))
            if case .unavailable(let problem) = snapshot.agent, let fix = BannerContent.button(for: problem) {
                PrefsStatusLine(BannerCopy.delivery(problem), button: PrefsButton(BannerCopy.label(of: fix) + "…") { actions.perform(fix) })
                    .padding(.bottom, 10)
            }
            PrefsStatusLine(NotificationCopy.soundsAndBanners, button: PrefsButton(NotificationCopy.openNotificationSettings) {
                actions.perform(.openNotificationPermissionSettings)
            })
        }
    }

    /// How to notify you: the effective state, Notifications on this Mac and the preview choice.
    private func howToNotify(_ snapshot: NotificationSettingsSnapshot) -> some View {
        PrefsSection(NotificationCopy.howToNotify, description: NotificationCopy.state(snapshot.effective)) {
            PrefsCheckboxRow(
                NotificationCopy.onThisMac, isOn: Binding(get: { snapshot.deviceDelivery == .on }, set: { model.apply(.deviceDelivery($0 ? .on : .off)) }))
            PrefsRadioGroup(
                NotificationCopy.privacy,
                options: NotificationPrivacy.allCases.map { PrefsRadioOption(NotificationCopy.privacy($0), help: NotificationCopy.privacyHelp($0)) },
                selection: Binding(
                    get: { NotificationPrivacy.allCases.firstIndex(of: snapshot.privacy) ?? 0 },
                    set: { model.apply(.privacy(NotificationPrivacy.allCases[$0])) }))
        }
    }

    /// What to notify you about: the push-rule rows of PN 1.12.
    private func whatToNotify(_ snapshot: NotificationSettingsSnapshot) -> some View {
        PrefsSection(NotificationCopy.whatToNotify) {
            PrefsRadioGroup(
                NotificationCopy.groupRooms,
                options: [PrefsRadioOption(NotificationCopy.groupRooms(.everyMessage)), PrefsRadioOption(NotificationCopy.groupRooms(.mentionsAndKeywordsOnly))],
                selection: Binding(
                    get: { snapshot.groupRooms == .everyMessage ? 0 : 1 },
                    set: { model.apply(.rule(.groupRooms($0 == 0 ? .everyMessage : .mentionsAndKeywordsOnly))) }))
            PrefsCheckboxRow(NotificationCopy.directChats, isOn: rule(snapshot.directChats) { .directChats($0) })
            PrefsCheckboxRow(NotificationCopy.calls, isOn: rule(snapshot.calls) { .calls($0) })
            PrefsCheckboxRow(NotificationCopy.invites, isOn: rule(snapshot.invites) { .invites($0) })
        }
    }

    /// Conversations with their own setting: a list card, each row's pop-up and its remove button (Use Account
    /// Default).
    private func exceptions(_ rules: [RoomRuleEntry]) -> some View {
        PrefsSection(NotificationCopy.rooms) {
            PrefsListCard(
                rows: rules.map(\.room.rawValue), empty: NotificationCopy.noRooms,
                removal: PrefsRowRemoval(
                    label: { _ in NotificationCopy.useAccountDefault },
                    action: { id in
                        if let entry = rules.first(where: { $0.room.rawValue == id }) {
                            model.apply(.rule(.room(entry.room, .defaultSetting)))
                        }
                    })
            ) { id in
                if let entry = rules.first(where: { $0.room.rawValue == id }) {
                    ExceptionRow(entry: entry) { model.apply(.rule(.room(entry.room, $0))) }
                }
            }
            .padding(.bottom, 10)
        }
    }

    /// A checkbox bound to a push rule's switch.
    private func rule(_ current: SettingSwitch, _ change: @escaping (SettingSwitch) -> NotificationSettingChoice) -> Binding<Bool> {
        Binding(get: { current == .on }, set: { model.apply(.rule(change($0 ? .on : .off))) })
    }
}

/// One conversation of the exceptions card: its glyph, its name and the pop-up of its level.
private struct ExceptionRow: View {
    /// The conversation's rule.
    let entry: RoomRuleEntry
    /// Chooses a level.
    let choose: (RoomNotificationSetting) -> Void

    /// The levels, in the pop-up's order.
    private static let levels: [RoomNotificationSetting] = [.allMessages, .mentionsAndKeywords, .mute, .defaultSetting]

    /// The row.
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: FabricSymbol.image(SymbolUse(.number, 13)) ?? NSImage()).renderingMode(.template)
                .foregroundStyle(Color(nsColor: FabricColor.color(.metaText))).frame(width: 20, height: 20).accessibilityHidden(true)
            PrefsText(entry.name?.revealForDisplay() ?? entry.room.rawValue, role: .prefsBody, colour: .fixed(.bodyText)).lineLimit(1)
            Spacer(minLength: 8)
            PopUpButton(
                items: Self.levels.map(NotificationCopy.roomSetting),
                selection: Binding(get: { Self.levels.firstIndex(of: entry.setting) ?? 0 }, set: { choose(Self.levels[$0]) })
            )
            .fixedSize().accessibilityLabel(entry.name?.revealForDisplay() ?? entry.room.rawValue)
        }
    }
}

/// The keywords' token field (3.24.5): one token per keyword content rule; a comma or Return adds the typed keyword,
/// deleting a token removes its rule.
struct KeywordTokenField: NSViewRepresentable {
    /// The keywords the account's rules hold, as last read.
    let keywords: [String]
    /// Whether no change of the pane is in flight, so the last read holds every edit the field made.
    let settled: Bool
    /// Applies the edits of one token change, in order.
    let change: ([NotificationSettingChoice]) -> Void

    /// The field.
    func makeNSView(context: Context) -> NSTokenField {
        let field = NSTokenField(frame: .zero)
        field.tokenizingCharacterSet = CharacterSet(charactersIn: ",")
        field.controlSize = .large
        field.delegate = context.coordinator
        field.setAccessibilityLabel(NotificationCopy.keywords)
        return field
    }

    /// Shows the keywords unless the person is typing; the coordinator learns the account's keywords either way.
    func updateNSView(_ field: NSTokenField, context: Context) {
        context.coordinator.change = change
        let editing = field.currentEditor() != nil
        context.coordinator.follow(keywords, editing: editing, settled: settled)
        if !editing {
            field.objectValue = context.coordinator.shown
        }
    }

    /// The coordinator that turns token edits into rule changes.
    func makeCoordinator() -> Coordinator {
        Coordinator(keywords: keywords, change: change)
    }

    /// Turns token edits into rule changes.
    ///
    /// The account's keywords are read again after each write lands, so a read can lag behind the field's own edits
    /// that are still in flight. The coordinator keeps those edits until a read shows them (or, once nothing is in
    /// flight and the person stopped typing, until the field shows the account's list again), so deleting a keyword
    /// just added removes it and adding one just deleted adds it back.
    @MainActor
    final class Coordinator: NSObject, NSTokenFieldDelegate {
        /// The edits of a token change.
        var change: ([NotificationSettingChoice]) -> Void
        /// The rules' keywords as the field knows them: the account's, with the field's own additions and removals.
        private(set) var known: [String]
        /// The tokens the field showed after the last change.
        private(set) var shown: [String]
        /// Keywords the field added that no read has shown yet.
        private var added: [String] = []
        /// Keywords the field removed that a read still shows.
        private var removed: Set<String> = []

        /// A coordinator over `keywords`.
        init(keywords: [String], change: @escaping ([NotificationSettingChoice]) -> Void) {
            known = keywords
            shown = keywords
            self.change = change
        }

        /// The account's keywords were read again. The field's own edits stay known until a read shows them; while the
        /// person types, the field keeps its tokens, and a keyword that arrived from another device is known but not
        /// shown, so no keystroke removes it.
        func follow(_ keywords: [String], editing: Bool, settled: Bool) {
            if settled, !editing {
                added = []
                removed = []
            } else {
                added.removeAll { keywords.contains($0) }
                removed = removed.filter { keywords.contains($0) }
            }
            known = keywords.filter { !removed.contains($0) } + added
            if !editing {
                shown = known
            }
        }

        /// New tokens add their keywords, every one of them (a paste of "deploy, outage" adds both).
        func tokenField(_ tokenField: NSTokenField, shouldAdd tokens: [Any], at index: Int) -> [Any] {
            change(added(tokens.compactMap { $0 as? String }))
            return tokens
        }

        /// Tokens the person deleted remove their keywords, every one of them (two selected tokens and Delete remove
        /// both); only tokens the field showed count, so a keyword it never showed is never removed.
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTokenField, let tokens = field.objectValue as? [String] else {
                return
            }
            change(removed(now: tokens))
        }

        /// The additions of `tokens`: each new trimmed word once.
        func added(_ tokens: [String]) -> [NotificationSettingChoice] {
            var edits: [NotificationSettingChoice] = []
            for word in tokens {
                let trimmed = word.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, !known.contains(trimmed) else {
                    continue
                }
                known.append(trimmed)
                shown.append(trimmed)
                removed.remove(trimmed)
                added.append(trimmed)
                edits.append(.addKeyword(trimmed))
            }
            return edits
        }

        /// The removals the field's tokens `now` make: each known keyword the field showed and no longer does.
        func removed(now tokens: [String]) -> [NotificationSettingChoice] {
            let gone = shown.filter { !tokens.contains($0) && known.contains($0) }
            shown = tokens
            known.removeAll { gone.contains($0) }
            added.removeAll { gone.contains($0) }
            removed.formUnion(gone)
            return gone.map(NotificationSettingChoice.removeKeyword)
        }
    }
}
