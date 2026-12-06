internal import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricStrings
internal import FabricNotify
internal import FabricPresentation
internal import FabricRuntime
internal import SwiftUI

/// Settings › Notifications (DESIGN.md 3.24.5, PN 1.12) in Slack's order: On this Mac (app-wide), then the chosen
/// account's How to notify you, What to notify you about and Keywords, groups 24 pt apart with no hairline as Slack's
/// "Messaging defaults" are (`preferences/003`), then Conversations with their own setting under a hairline, as Slack
/// rules off its exceptions (`preferences/010`). Every row
/// shows what the app read back; while a change is in flight the rows wait, and a change that did not take effect says
/// so under its own row with the inline error line and Try Again (2.11 part 1), never only at the foot of the pane.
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
    let accountPicker: SettingsAccountPopUp?

    /// Serialises setting writes without disabling independent navigation.
    private var writing: Bool { model.state.pending != nil }

    /// Whether the change of the row at `place` is in flight: only that row waits for the server (C-74); a change of
    /// another row made meanwhile waits its turn in the model.
    private func locked(_ place: NotificationNoticePlace) -> Bool {
        model.state.pending.map(NotificationNoticePlace.init) == place
    }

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
                    action: writing ? nil : StateAction(title: NotificationCopy.turnEverythingBackOn) { model.apply(.rule(.disableEverythingOff)) })
                .id(writing)
                errorLine(at: .everythingOff)
            }
            howToNotify(snapshot)
            PrefsGroupGap()
            activitySources(snapshot.activity)
            if full {
                PrefsGroupGap()
                whatToNotify(snapshot)
                PrefsGroupGap()
                PrefsSection(NotificationCopy.keywords, description: NotificationCopy.keywordsDescription) {
                    KeywordArea(keywords: snapshot.keywords, settled: model.state.pending == nil) { edits in model.applyKeywords(edits) }
                        .frame(maxWidth: PreferencesRows.measure, alignment: .leading)
                    errorLine(at: .keywords, top: 6)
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
            if let notice = model.state.notice, notice.place == .pane {
                errorLine(notice).padding(.top, 12)
            }
        }
    }

    private func activitySources(_ sources: ActivitySources) -> some View {
        PrefsSection(L10n.activityInboxSources(), description: L10n.activityInboxSourcesHint()) {
            VStack(alignment: .leading, spacing: 0) {
                activitySwitch(.directMessages, title: L10n.activityInboxIncludeDirect(), sources: sources)
                activitySwitch(.roomPosts, title: L10n.activityInboxIncludeRoomPosts(), sources: sources)
                activitySwitch(.countThreadReplies, title: L10n.activityInboxCountThreads(), sources: sources)
            }
        }
    }

    private func activitySwitch(_ preference: ActivitySourcePreference, title: String, sources: ActivitySources) -> some View {
        let value = Binding(
            get: {
                model.state.shown(preference.value(in: sources)) { change in
                    if case .activity(let key, let enabled) = change, preference == key { return enabled }
                    return nil
                }
            },
            set: { model.apply(.activity(preference, enabled: $0)) })
        return VStack(alignment: .leading, spacing: 0) {
            PrefsCheckboxRow(title, help: nil, isOn: value).disabled(locked(.activity(preference)))
            errorLine(at: .activity(preference))
        }
    }

    /// Shows the write's status or refusal under the row concerned by that write.
    @ViewBuilder
    private func errorLine(at place: NotificationNoticePlace, top: CGFloat = 0) -> some View {
        NotificationSettingFeedback(model: model, place: place, top: top)
    }

    /// `notice` as the inline error line, with Try Again where the change can be applied again.
    private func errorLine(_ notice: NotificationSettingsNotice) -> some View {
        PrefsErrorLine(NotificationCopy.notice(notice), retry: notice.retried == nil ? nil : { model.tryAgain() })
    }

    /// On this Mac: background delivery with the helper's state, its Login Items line, and the system's sounds and
    /// banners.
    private func onThisMac(_ snapshot: NotificationSettingsSnapshot) -> some View {
        PrefsSection(NotificationCopy.onThisMacSection, leads: true) {
            PrefsCheckboxRow(
                NotificationCopy.background, help: Self.backgroundHelp(snapshot.agent),
                isOn: Binding(
                    get: { Self.shown(model.state, snapshot.background) { if case .backgroundDelivery(let value) = $0 { value } else { nil } } == .on },
                    set: { model.apply(.backgroundDelivery($0 ? .on : .off)) })).disabled(locked(.backgroundDelivery))
            if let repair = Self.repair(of: snapshot.agent) {
                PrefsStatusLine(BannerCopy.delivery(repair.problem), button: PrefsButton(BannerCopy.label(of: repair.fix) + "…") { actions.perform(repair.fix) })
                    .padding(.bottom, 10)
            }
            if snapshot.backgroundUnread {
                PrefsText(NotificationCopy.backgroundUnread, role: .prefsDescription, colour: .fixed(.prefsDescriptionText)).padding(.bottom, 10)
            }
            errorLine(at: .backgroundDelivery)
            PrefsStatusLine(NotificationCopy.soundsAndBanners, button: PrefsButton(NotificationCopy.openNotificationSettings) {
                actions.perform(.openNotificationPermissionSettings)
            })
        }
    }

    /// The helper's problem and the fix the line under the checkbox offers for it, when it has one.
    static func repair(of agent: AgentStatusLine) -> (problem: DeliveryProblem, fix: BannerButton)? {
        guard case .unavailable(let problem) = agent, let fix = BannerContent.button(for: problem) else {
            return nil
        }
        return (problem, fix)
    }

    /// Background delivery's help: what it does and the helper's state, which leaves out a problem the line under the
    /// checkbox says with its fix, so the reason is never printed twice (C-75).
    static func backgroundHelp(_ agent: AgentStatusLine) -> String {
        guard repair(of: agent) == nil else {
            return NotificationCopy.backgroundExplanation
        }
        return NotificationCopy.backgroundExplanation + " " + NotificationCopy.helper + ": " + NotificationCopy.agent(agent)
    }

    /// How to notify you: the effective state, with Allow Notifications… beside it while the system has not been asked
    /// (A144), Notifications on this Mac and the preview choice.
    private func howToNotify(_ snapshot: NotificationSettingsSnapshot) -> some View {
        let allow = Self.permissionRequest(snapshot.effective)
        return PrefsSection(NotificationCopy.howToNotify, description: allow == nil ? NotificationCopy.state(snapshot.effective) : nil) {
            if let allow {
                PrefsStatusLine(NotificationCopy.state(snapshot.effective), button: PrefsButton(BannerCopy.label(of: allow)) { actions.perform(allow) })
                    .padding(.bottom, 10)
            }
            PrefsCheckboxRow(
                NotificationCopy.onThisMac,
                isOn: Binding(
                    get: { Self.shown(model.state, snapshot.deviceDelivery) { if case .deviceDelivery(let value) = $0 { value } else { nil } } == .on },
                    set: { model.apply(.deviceDelivery($0 ? .on : .off)) })).disabled(locked(.deviceDelivery))
            errorLine(at: .deviceDelivery)
            PrefsGroupGap()
            PrefsRadioGroup(
                NotificationCopy.privacy,
                options: NotificationPrivacy.allCases.map { PrefsRadioOption(NotificationCopy.privacy($0), help: NotificationCopy.privacyHelp($0)) },
                selection: Binding(
                    get: {
                        let privacy = Self.shown(model.state, snapshot.privacy) { if case .privacy(let value) = $0 { value } else { nil } }
                        return NotificationPrivacy.allCases.firstIndex(of: privacy) ?? 0
                    },
                    set: { model.apply(.privacy(NotificationPrivacy.allCases[$0])) })).disabled(locked(.privacy))
            errorLine(at: .privacy)
        }
    }

    /// What to notify you about: the push-rule rows of PN 1.12.
    private func whatToNotify(_ snapshot: NotificationSettingsSnapshot) -> some View {
        PrefsSection(NotificationCopy.whatToNotify) {
            PrefsRadioGroup(
                NotificationCopy.groupRooms,
                options: [PrefsRadioOption(NotificationCopy.groupRooms(.everyMessage)), PrefsRadioOption(NotificationCopy.groupRooms(.mentionsAndKeywordsOnly))],
                selection: Binding(
                    get: {
                        let rooms = Self.shown(model.state, snapshot.groupRooms) { if case .rule(.groupRooms(let value)) = $0 { value } else { nil } }
                        return rooms == .everyMessage ? 0 : 1
                    },
                    set: { model.apply(.rule(.groupRooms($0 == 0 ? .everyMessage : .mentionsAndKeywordsOnly))) })).disabled(locked(.groupRooms))
            errorLine(at: .groupRooms)
            PrefsCheckboxRow(NotificationCopy.directChats, isOn: rule(snapshot.directChats) { .directChats($0) }).disabled(locked(.directChats))
            errorLine(at: .directChats)
            PrefsCheckboxRow(NotificationCopy.calls, isOn: rule(snapshot.calls) { .calls($0) }).disabled(locked(.calls))
            errorLine(at: .calls)
            PrefsCheckboxRow(NotificationCopy.invites, isOn: rule(snapshot.invites) { .invites($0) }).disabled(locked(.invites))
            errorLine(at: .invites)
        }
    }

    /// Conversations with their own setting: a list card, each row's pop-up and its remove button (Use Account
    /// Default).
    private func exceptions(_ rules: [RoomRuleEntry]) -> some View {
        let items = rules.map { entry in
            let name = entry.name?.revealForDisplay() ?? entry.room.rawValue
            let remove: PrefsListItem.Removal? = writing ? nil : .init(label: NotificationCopy.useAccountDefault(for: name)) {
                model.apply(.rule(.room(entry.room, .defaultSetting)))
            }
            return PrefsListItem(.notification(entry, model: model), removal: remove)
        }
        return PrefsListSection(NotificationCopy.rooms, list: PrefsList(items: items, empty: NotificationCopy.noRooms)) {}
    }

    /// A checkbox bound to a push rule's switch, showing the value asked for while its change is in flight or waiting.
    private func rule(_ current: SettingSwitch, _ change: @escaping (SettingSwitch) -> NotificationSettingChoice) -> Binding<Bool> {
        let state = model.state
        return Binding(
            get: {
                Self.shown(state, current) { asked in
                    [SettingSwitch.on, .off].first { value in asked == .rule(change(value)) }
                } == .on
            },
            set: { model.apply(.rule(change($0 ? .on : .off))) })
    }

    /// The value `state` shows for a row read as `read`: the last change asked for it, else `read`.
    static func shown<Value>(_ state: NotificationSettingsState, _ read: Value, _ pick: (NotificationSettingsChange) -> Value?) -> Value {
        state.shown(read, pick)
    }

    /// The request How to notify you offers beside its sentence: Allow Notifications… while the system has not yet
    /// been asked; System Settings' own page is already offered under On this Mac.
    static func permissionRequest(_ state: EffectiveNotificationState) -> BannerButton? {
        switch state {
        case .onlyWhileOpen(.notificationsNotAuthorized(.notDetermined)), .degraded(.notificationsNotAuthorized(.notDetermined)):
            .requestNotificationPermission
        default:
            nil
        }
    }
}

/// The two pre-snapshot presentations in Settings › Notifications.
nonisolated package enum NotificationPaneReadState: Hashable, Sendable {
    /// Reading the account's settings.
    case loading
    /// The store could not provide the settings.
    case unavailable
}

/// The notification pane's loading or first-read refusal, with account selection still available.
struct NotificationPaneUnavailable: View {
    /// The status supplied by the current account.
    let state: NotificationPaneReadState
    /// Account selection where the Settings window has more than one.
    let accountPicker: SettingsAccountPopUp?
    /// The read remedy, where the store could recover.
    let retry: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    /// The account selector remains above the full-pane read state.
    var body: some View {
        VStack(alignment: .leading, spacing: FabricMetric[.space16]) {
            if let accountPicker { accountPicker }
            NativeFormControl(make: makeState, update: { _ in })
                .frame(maxWidth: .infinity)
                .frame(minHeight: TextStateView.scrollMinimumHeight)
                .id(state)
                .id(appearance)
                .id(retry != nil)
        }
    }

    private var appearance: DesignAppearance {
        switch (scheme, contrast) {
        case (.dark, .increased): .highContrastDark
        case (.dark, _): .dark
        case (_, .increased): .highContrastLight
        default: .light
        }
    }

    private func makeState() -> TextStateView {
        switch state {
        case .loading:
            TextStateView(title: NotificationCopy.reading, body: nil, appearance: appearance)
        case .unavailable:
            TextStateView(title: nil, body: NotificationCopy.unreadable, actions: retry.map { [.tryAgain(perform: $0)] } ?? [], appearance: appearance)
        }
    }
}

/// The shared form progress line with the notification pane's existing type and palette.
struct NotificationProgressLine: View {
    /// The present read or write's spoken status.
    let text: String

    /// The progress sign never disables the pane's independent actions.
    var body: some View {
        FormFeedbackLine(.progress) {
            SlackSpinner(side: FormFeedbackStyle.progressSide)
        } words: {
            PrefsText(text, role: .prefsCaption, colour: .fixed(.metaText))
        } action: {
            EmptyView()
        }
    }
}

/// An operation's local saving state or retry, shown only for the affected notification setting.
struct NotificationSettingFeedback: View {
    /// The account's notifications and writes.
    let model: NotificationSettingsModel
    /// The setting these controls affect.
    let place: NotificationNoticePlace
    /// Additional clearance for a status below a standalone field.
    var top: CGFloat = 0

    /// Keeps correction and retry with the setting that failed.
    var body: some View {
        if model.state.saving(place) {
            FormSectionBody(.settingsNotes) { NotificationProgressLine(text: NotificationCopy.saving) }.padding(.top, top)
        } else if let notice = model.state.notice, notice.place == place {
            FormSectionBody(.settingsNotes) {
                PrefsErrorLine(NotificationCopy.notice(notice), retry: notice.retried == nil ? nil : { model.tryAgain() })
            }.padding(.top, top)
        }
    }
}

/// One conversation of the exceptions card: its glyph, its name and the pop-up of its level.
struct ExceptionRow: View {
    /// The conversation's rule.
    let entry: RoomRuleEntry
    /// Chooses a level.
    let choose: (RoomNotificationSetting) -> Void

    /// The levels, in the pop-up's order.
    private static let levels: [RoomNotificationSetting] = [.allMessages, .mentionsAndKeywords, .mute, .defaultSetting]

    /// The row.
    var body: some View {
        let name = entry.name?.revealForDisplay() ?? L10n.roomTitleUnnamed()
        return FormLabelAccessoryRow(symbol: FabricSymbol.image(SymbolUse(.number, 13)), ink: Color(nsColor: FabricColor.color(.metaText))) {
            PrefsText(name, role: .prefsBody, colour: .fixed(.bodyText))
        } accessory: {
            PopUpButton(
                items: Self.levels.map(NotificationCopy.roomSetting),
                selection: Binding(get: { Self.levels.firstIndex(of: entry.setting) ?? 0 }, set: { choose(Self.levels[$0]) })
            )
            .accessibilityLabel(name)
        }
    }
}

/// The keywords' area (3.24.5): Slack's plain bordered text area (`PrefsTextArea`, `preferences/003`'s "@noah"),
/// never the system's token field. It shows the account's keyword content rules separated by commas; when the person
/// leaves it or presses Return, each new word adds its rule and each word taken out removes its rule
/// (`KeywordEdits`).
struct KeywordArea: View {
    /// The keywords the account's rules hold, as last read.
    let keywords: [String]
    /// Whether no change of the pane is in flight, so the last read holds every edit the area made.
    let settled: Bool
    /// Applies the edits of one commit, in order.
    let change: ([NotificationSettingChoice]) -> Void
    /// The edits the area made and the words it shows.
    @State private var edits: KeywordEdits
    /// The typed text.
    @State private var text: String
    /// Whether the person is typing in the area.
    @State private var editing = false

    /// An area over `keywords`.
    init(keywords: [String], settled: Bool, change: @escaping ([NotificationSettingChoice]) -> Void) {
        self.keywords = keywords
        self.settled = settled
        self.change = change
        _edits = State(initialValue: KeywordEdits(keywords: keywords))
        _text = State(initialValue: KeywordEdits.text(of: keywords))
    }

    /// The area.
    var body: some View {
        PrefsTextArea(NotificationCopy.keywords, text: $text, commit: commit) { editing = $0 }
            .onChange(of: KeywordReading(keywords: keywords, settled: settled, editing: editing)) { _, reading in
                edits.follow(reading.keywords, editing: reading.editing, settled: reading.settled)
                if !reading.editing {
                    text = KeywordEdits.text(of: edits.shown)
                }
            }
    }

    /// Writes what the typed text adds and takes out, then shows the words as the area now knows them.
    private func commit() {
        let made = edits.commit(text)
        if !made.isEmpty {
            change(made)
        }
        text = KeywordEdits.text(of: edits.shown)
    }
}

/// What the keyword area reads from its pane: the account's keywords, whether the pane is settled, whether it types.
private struct KeywordReading: Equatable {
    /// The keywords as last read.
    let keywords: [String]
    /// Whether no change is in flight.
    let settled: Bool
    /// Whether the person types in the area.
    let editing: Bool
}

/// Turns the keyword area's text into rule changes.
///
/// The account's keywords are read again after each write lands, so a read can lag behind the area's own edits
/// that are still in flight. The edits keep those until a read shows them (or, once nothing is in flight and the
/// person stopped typing, until the area shows the account's list again), so deleting a keyword just added removes it
/// and adding one just deleted adds it back.
@MainActor
final class KeywordEdits {
    /// The rules' keywords as the area knows them: the account's, with the area's own additions and removals.
    private(set) var known: [String]
    /// The keywords the area showed after the last change.
    private(set) var shown: [String]
    /// Keywords the area added that no read has shown yet.
    private var added: [String] = []
    /// Keywords the area removed that a read still shows.
    private var removed: Set<String> = []

    /// Edits over `keywords`.
    init(keywords: [String]) {
        known = keywords
        shown = keywords
    }

    /// The area's text for `keywords`: the words separated by a comma and a space.
    static func text(of keywords: [String]) -> String {
        keywords.joined(separator: ", ")
    }

    /// The words of `text`: split at commas and new lines, trimmed, empty ones dropped, each once in its first place.
    static func words(in text: String) -> [String] {
        var words: [String] = []
        for part in text.split(whereSeparator: { $0 == "," || $0.isNewline }) {
            let word = part.trimmingCharacters(in: .whitespaces)
            if !word.isEmpty, !words.contains(word) {
                words.append(word)
            }
        }
        return words
    }

    /// The account's keywords were read again. The area's own edits stay known until a read shows them; while the
    /// person types, the area keeps its text, and a keyword that arrived from another device is known but not shown,
    /// so no commit removes it.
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

    /// The edits `text` makes: each shown word it no longer holds is removed, then each new word is added, in order.
    func commit(_ text: String) -> [NotificationSettingChoice] {
        let words = Self.words(in: text)
        return removed(now: words.filter { shown.contains($0) }) + added(words)
    }

    /// The additions of `words`: each new trimmed word once (a paste of "deploy, outage" adds both).
    func added(_ words: [String]) -> [NotificationSettingChoice] {
        var edits: [NotificationSettingChoice] = []
        for word in words {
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

    /// The removals the area's words `now` make: each known keyword the area showed and no longer does (two words taken
    /// out remove both); only words the area showed count, so a keyword it never showed is never removed.
    func removed(now words: [String]) -> [NotificationSettingChoice] {
        let gone = shown.filter { !words.contains($0) && known.contains($0) }
        shown = words
        known.removeAll { gone.contains($0) }
        added.removeAll { gone.contains($0) }
        removed.formUnion(gone)
        return gone.map(NotificationSettingChoice.removeKeyword)
    }
}
