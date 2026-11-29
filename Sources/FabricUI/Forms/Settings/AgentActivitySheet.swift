package import FabricComponents
package import FabricCore
internal import FabricStrings
package import Foundation
package import SwiftUI

/// The words of the activity sheet (DESIGN.md 3.24.13, AA 11).
nonisolated package enum AgentActivityCopy {
    /// The sheet's title.
    package static var title: String { L10n.agentsActivityTitle() }
    /// The App pop-up's label.
    package static var app: String { L10n.agentsActivityApp() }
    /// The App pop-up's first item.
    package static var allApps: String { L10n.agentsAllApps() }
    /// The Time column.
    package static var time: String { L10n.agentsColumnTime() }
    /// The Account column.
    package static var account: String { L10n.agentsColumnAccount() }
    /// The Action column.
    package static var action: String { L10n.agentsColumnAction() }
    /// The Conversation column.
    package static var conversation: String { L10n.agentsColumnConversation() }
    /// The Result column.
    package static var result: String { L10n.agentsColumnResult() }
    /// Reads the next older page.
    package static var showMore: String { L10n.agentsShowMore() }
    /// The search field's label.
    package static var search: String { L10n.agentsActivitySearch() }
    /// While the search reads older activity.
    package static var searching: String { L10n.agentsActivitySearching() }
    /// No row of the whole log holds `words`.
    package static func noMatch(_ words: String) -> String { L10n.agentsActivityNoMatch(words: words) }
    /// No row read so far holds `words`; Show More reads further.
    package static func noMatchSoFar(_ words: String) -> String { L10n.agentsActivityNoMatchSoFar(words: words) }
    /// A row's Show in Conversation (DESIGN 3.24.13).
    package static var showInConversation: String { L10n.agentsShowInConversation() }
    /// Closes the sheet.
    package static var done: String { L10n.agentsDone() }
    /// Nothing recorded.
    package static var empty: String { L10n.agentsNoActivity() }
    /// The log being read.
    package static var reading: String { L10n.agentsActivityReading() }
    /// The log could not be read.
    package static var unreadable: String { L10n.agentsActivityUnreadable() }
    /// The row where older activity was lost to a reset of the agent's file.
    package static var historyReset: String { L10n.agentsHistoryReset() }
    /// The app of a row whose app is gone.
    package static var removedApp: String { L10n.agentsRemovedApp() }
    /// The app or conversation of a row whose name could not be read: not a removed app, not no conversation.
    package static var couldNotRead: String { L10n.agentsCouldNotRead() }
    /// The account of a row whose account is gone.
    package static var removedAccount: String { L10n.agentsRemovedAccount() }
    /// The time of a row recorded without one.
    package static var noTime: String { L10n.agentsNoTime() }
    /// The account of a row that used none.
    package static var noAccount: String { L10n.agentsNoAccount() }
    /// The conversation of a row that involved none.
    package static var noConversation: String { L10n.agentsNoConversation() }

    /// The type of the table's values and of its headings: 13 pt, a Mac table's size, so six columns hold their words in
    /// the sheet's 672 pt (N28L-23: in 15 pt four of them were cut).
    package static let valueRole = TextRole.prefsCaption
    /// The type of the table's headings.
    package static let headingRole = TextRole.sheetCardLabel

    /// A row's time in the table: the date in figures with the year, and the time of day, which fit the Time column
    /// (N28L-23: 'Dec 29, 202…' lost the year and the time); VoiceOver reads the long form.
    package static func cellTime(_ date: Date, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: locale, timeZone: .current))
    }

    /// Whether the table shows the Account column: only while its rows name more than one account, a row that used none
    /// not counting.
    package static func showsAccount(_ entries: [AgentActivityEntry]) -> Bool {
        Set(entries.filter { !$0.isReset && $0.account != noAccount }.map(\.account)).count > 1
    }

    /// The ink of a cell of `kind`: headings in body text, values in description text, and a conversation the row opens
    /// in link ink, so it reads as what it does (C-279).
    package static func ink(_ kind: FormActivityCell) -> ColourRole {
        switch kind {
        case .heading: .bodyText
        case .value: .prefsDescriptionText
        case .link: .link
        }
    }

    /// What VoiceOver reads for one row: every column, labelled, in the table's order.
    package static func spoken(_ entry: AgentActivityEntry, locale: Locale) -> String {
        if entry.isReset {
            return historyReset
        }
        let when = entry.at.map { AgentsCopy.time($0, locale: locale) } ?? noTime
        return [
            "\(time): \(when)", "\(app): \(entry.app)", "\(action): \(entry.action)", "\(account): \(entry.account)",
            "\(conversation): \(entry.conversation)", "\(result): \(entry.result)",
        ]
        .joined(separator: ", ")
    }
}

/// Where an activity row's conversation is: the account that recorded it and the room, so Show in Conversation opens
/// that account's conversation (C-279).
nonisolated package struct AgentActivityPlace: Sendable, Hashable {
    /// The account the app acted as.
    package let account: AccountKey
    /// The conversation.
    package let room: RoomId

    /// A place of its parts.
    package init(account: AccountKey, room: RoomId) {
        self.account = account
        self.room = room
    }
}

/// One row of the activity sheet, its every column already in words: the log holds references only, and the app
/// renders names from the account store at display time (AA 11), so no message text or secret ever reaches a row.
nonisolated package struct AgentActivityEntry: Sendable, Hashable, Identifiable {
    /// The row's seq in the log.
    package let id: Int64
    /// When, on the account's homeserver clock; `nil` when recorded without a time.
    package let at: Date?
    /// The app's measured name.
    package let app: String
    /// The account's user ID.
    package let account: String
    /// What the app did, in words.
    package let action: String
    /// The conversation's name.
    package let conversation: String
    /// How it ended, in words.
    package let result: String
    /// Whether this is the row that says older activity was lost.
    package let isReset: Bool
    /// The conversation the row names, for Show in Conversation (C-279); nil when it names none or it could not be read.
    package var place: AgentActivityPlace?

    /// A row of its parts.
    package init(id: Int64, at: Date?, app: String, account: String, action: String, conversation: String, result: String) {
        self.id = id
        self.at = at
        self.app = app
        self.account = account
        self.action = action
        self.conversation = conversation
        self.result = result
        isReset = false
    }

    /// The row that says older activity was lost when the agent's file was reset (AA 11).
    package static func reset(id: Int64) -> AgentActivityEntry {
        AgentActivityEntry(id: id)
    }

    /// The reset row.
    private init(id: Int64) {
        self.id = id
        at = nil
        app = ""
        account = ""
        action = ""
        conversation = ""
        result = ""
        isReset = true
    }
}

/// An app the activity sheet's App pop-up offers.
nonisolated package struct AgentActivityApp: Sendable, Hashable {
    /// The app's key (`AgentAppRow.id`).
    package let id: String
    /// Its name.
    package let name: String

    /// An app of its parts.
    package init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// The activity sheet's rows.
nonisolated package enum AgentActivityRows: Sendable, Hashable {
    /// Being read.
    case reading
    /// Newest first; `more` while older rows remain for Show More.
    case listed([AgentActivityEntry], more: Bool)
    /// The log could not be read.
    case unreadable
}

/// What the activity sheet shows (DESIGN.md 3.24.13): the app it is filtered to, the apps its pop-up offers, and the
/// rows read so far.
nonisolated package struct AgentActivityFacts: Sendable, Hashable {
    /// The app shown, by its key; `nil` for every app.
    package var filter: String?
    /// The apps the pop-up offers after All Apps.
    package var apps: [AgentActivityApp]
    /// The rows.
    package var rows: AgentActivityRows
    /// Whether Show More is retrieving a page for these entries.
    package var loadingMore = false
    /// Whether adding a page failed; the currently displayed entries and cursor remain usable.
    package var failedMore = false
    /// The search field's words: the table shows only the rows whose cells hold every word (C-278).
    package var search = ""
    /// The older pages the search has read by itself since its words last changed.
    package var searchedPages = 0

    /// The most older pages a search reads by itself before it leaves Show More to the person.
    package static let searchPageLimit = 10

    /// Facts of their parts.
    package init(filter: String?, apps: [AgentActivityApp], rows: AgentActivityRows) {
        self.filter = filter
        self.apps = apps
        self.rows = rows
    }

    /// The cursor of the visible filter's current page, only while that page can be extended.
    package var cursorForMore: Int64? {
        guard !loadingMore, case .listed(let entries, more: true) = rows else { return nil }
        return entries.last?.id
    }

    /// The rows listed, none while they are read or cannot be.
    package var entries: [AgentActivityEntry] {
        guard case .listed(let entries, _) = rows else {
            return []
        }
        return entries
    }

    /// The rows the table shows: every listed row whose cells hold all of the search's words.
    package var shown: [AgentActivityEntry] {
        let words = search.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            return entries
        }
        return entries.filter { entry in
            !entry.isReset && words.allSatisfy { word in
                [entry.app, entry.account, entry.action, entry.conversation, entry.result].contains { $0.localizedStandardContains(word) }
            }
        }
    }

    /// Whether the search should read the next older page by itself: it has words, no row read so far holds them,
    /// older rows remain, and it has read fewer than `searchPageLimit` pages since its words changed.
    package var searchReadsOlder: Bool {
        !search.trimmingCharacters(in: .whitespaces).isEmpty && shown.isEmpty && cursorForMore != nil && searchedPages < Self.searchPageLimit
    }
}

/// The selected app's section of Settings › Agents (DESIGN.md 3.24.13): titled with its name, "Signed by", the Access
/// pop-up and its accounts while it holds a verified grant, when it was approved, when it was last used, Show
/// Activity…, and Remove…, whose alert asks first.
package struct AgentAppSection: View {
    /// The app's row.
    let app: AgentAppRow
    /// What the section shows of it.
    let detail: AgentAppDetail
    /// Whether the last change could not be written.
    let failed: Bool
    /// Carries out the section's actions.
    let perform: (AgentsAction) -> Void
    /// The person's locale, for the times.
    @Environment(\.locale) private var locale

    /// The section of `app`.
    package init(app: AgentAppRow, detail: AgentAppDetail, failed: Bool, perform: @escaping (AgentsAction) -> Void) {
        self.app = app
        self.detail = detail
        self.failed = failed
        self.perform = perform
    }

    /// The section.
    package var body: some View {
        PrefsSection(app.name) {
            PrefsValueRow(AgentsCopy.signedBy, value: detail.signer)
            if let scope = detail.scope {
                PrefsPopUpRow(
                    AgentsCopy.access, items: AgentsCopy.scopes,
                    selection: Binding(get: { scope == .readAndSend ? 1 : 0 }, set: { index in
                        let chosen: AgentScope = index == 1 ? .readAndSend : .readOnly
                        if chosen != scope {
                            perform(.setScope(app.id, chosen))
                        }
                    }))
                PrefsValueRow(AgentsCopy.accounts, value: detail.accounts.joined(separator: ", "))
                if scope == .readAndSend {
                    ForEach(AgentAsk.allCases, id: \.self) { kind in
                        PrefsCheckboxRow(
                            kind.title, isOn: Binding(get: { !detail.notAsked.contains(kind) }, set: { on in perform(.setAsk(app.id, kind, on)) }))
                    }
                    PrefsText(AgentsCopy.asksHelp, role: .prefsHelp, colour: .fixed(.metaText)).padding(.bottom, 6)
                }
                PrefsValueRow(AgentsCopy.approved, value: detail.approved.map { AgentsCopy.time($0, locale: locale) } ?? AgentsCopy.timeNotKnown)
                if let pushes = detail.pushes {
                    PrefsCheckboxRow(
                        AgentsCopy.pushEvents, help: AgentsCopy.pushEventsHelp,
                        isOn: Binding(get: { pushes != .off }, set: { on in perform(.setPushes(app.id, on ? .referencesOnly : .off)) }))
                    PrefsCheckboxRow(
                        AgentsCopy.pushNames,
                        isOn: Binding(get: { pushes == .withNamesAndText }, set: { on in perform(.setPushes(app.id, on ? .withNamesAndText : .referencesOnly)) })
                    )
                    .disabled(pushes == .off)
                }
            }
            PrefsValueRow(AgentsCopy.lastUsed, value: AgentsCopy.lastUse(of: detail, locale: locale))
            PrefsText(AgentsCopy.activity, role: .prefsLabel, colour: .fixed(.bodyText)).padding(.bottom, 6)
            PrefsButtonRow([
                PrefsButton(AgentsCopy.showActivity) { perform(.showActivity(app.id)) },
                PrefsButton(AgentsCopy.remove) { perform(.ask(.remove(app.id, name: app.name))) },
            ])
            if failed {
                PrefsStatusLine(AgentsCopy.changeFailed).padding(.bottom, 10)
            }
        }
    }
}

/// The activity sheet (DESIGN.md 3.24.13, AA 11): a [C67] sheet 720 pt wide holding the App pop-up and a table of what
/// apps did (Time, App, Account while the rows name more than one, Action, Conversation, Result), newest first, Show More for older rows, Clear
/// History… at the footer's leading edge, whose alert asks first, and Done. Each row is one VoiceOver element that
/// reads every column with its heading.
package struct AgentActivitySheet: View {
    /// The pane's model.
    let model: AgentsPaneModel
    /// The person's locale, for the times.
    @Environment(\.locale) private var locale
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast

    /// The sheet of `model`'s activity facts.
    package init(model: AgentsPaneModel) {
        self.model = model
    }

    /// The sheet.
    package var body: some View {
        let facts = model.facts.activity ?? AgentActivityFacts(filter: nil, apps: [], rows: .reading)
        let apps = filterOptions(facts)
        FormSheet(
            AgentActivityCopy.title, size: .wideTable,
            leading: AnyView(
                Button(AgentsCopy.clearHistory) { model.perform(.ask(.clearHistory)) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                    .accessibilityLabel(AgentsCopy.clearHistory).disabled(facts.entries.allSatisfy(\.isReset))),
            close: { model.perform(.closeActivity) }, shortcuts: shortcutActions(facts)
        ) {
            PrefsPopUpRow(AgentActivityCopy.app, items: [AgentActivityCopy.allApps] + apps.map(\.name), selection: filter(facts.filter, apps: apps))
            PrefsTextInput(AgentActivityCopy.search, text: Binding(get: { facts.search }, set: { model.perform(.searchActivity($0)) }))
            FormActivityViewport {
                table(facts)
                if model.facts.changeFailed {
                    PrefsStatusLine(AgentsCopy.changeFailed)
                }
            }
        } footer: {
            Button(AgentActivityCopy.done) { model.perform(.closeActivity) }.buttonStyle(PrefsButtonStyle()).fixedSize().keyboardShortcut(.defaultAction)
                .accessibilityLabel(AgentActivityCopy.done)
        }
        .agentsConfirmation(model) { $0 == .clearHistory }
    }

    /// Commands of the controls that the current activity page offers.
    private func shortcutActions(_ facts: AgentActivityFacts) -> [SheetShortcutAction] {
        let canClear = !facts.entries.allSatisfy(\.isReset)
        let common = [
            SheetShortcutAction(SearchCallFileShortcuts.closeActivityHistory) { model.perform(.closeActivity) },
            SheetShortcutAction(SearchCallFileShortcuts.clearActivityHistory, enabled: canClear) { model.perform(.ask(.clearHistory)) },
        ]
        switch facts.rows {
        case .reading:
            return common
        case .unreadable:
            return common + [SheetShortcutAction(SearchCallFileShortcuts.retryActivityHistory) { model.perform(.filterActivity(facts.filter)) }]
        case .listed(let entries, let more) where more && !entries.isEmpty:
            return common + [SheetShortcutAction(SearchCallFileShortcuts.loadOlderActivity) { model.perform(.moreActivity) }]
        case .listed:
            return common
        }
    }

    /// The current filter stays named while its app list is still arriving or the selected app was removed.
    private func filterOptions(_ facts: AgentActivityFacts) -> [AgentActivityApp] {
        guard let selected = facts.filter, !facts.apps.contains(where: { $0.id == selected }) else { return facts.apps }
        let knownName: String?
        if case .listed(let known) = model.facts.apps {
            knownName = known.first(where: { $0.id == selected })?.name
        } else {
            knownName = nil
        }
        return facts.apps + [AgentActivityApp(id: selected, name: knownName ?? AgentActivityCopy.removedApp)]
    }

    /// The App pop-up's binding: All Apps first, then the currently available identities.
    private func filter(_ selected: String?, apps: [AgentActivityApp]) -> Binding<Int> {
        Binding(get: {
            selected.flatMap { id in apps.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        }, set: { index in
            let chosen = index == 0 ? nil : apps[safe: index - 1]?.id
            if chosen != selected {
                model.perform(.filterActivity(chosen))
            }
        })
    }

    /// The table, or the line in its place.
    @ViewBuilder private func table(_ facts: AgentActivityFacts) -> some View {
        switch facts.rows {
        case .reading:
            PrefsStatusLine(AgentActivityCopy.reading)
        case .unreadable:
            PrefsStatusLine(AgentActivityCopy.unreadable, button: PrefsButton(AgentsCopy.tryAgain) { model.perform(.filterActivity(facts.filter)) })
        case .listed(let listed, let more):
            let entries = facts.shown
            let words = facts.search.trimmingCharacters(in: .whitespaces)
            if listed.isEmpty {
                PrefsEmptyWell(AgentActivityCopy.empty)
            } else if entries.isEmpty, !words.isEmpty {
                if facts.loadingMore {
                    PrefsStatusLine(AgentActivityCopy.searching)
                } else if more {
                    PrefsStatusLine(AgentActivityCopy.noMatchSoFar(words), button: PrefsButton(AgentActivityCopy.showMore) { model.perform(.moreActivity) })
                } else {
                    PrefsEmptyWell(AgentActivityCopy.noMatch(words))
                }
            } else {
                FormActivityTable(
                    headings: [AgentActivityCopy.time, AgentActivityCopy.app, AgentActivityCopy.account, AgentActivityCopy.action,
                               AgentActivityCopy.conversation, AgentActivityCopy.result],
                    rows: entries, rule: Color(nsColor: FabricColor.color(.fixed(.hairline), contrast: contrast)), hasMore: more,
                    values: values, accessibleRow: { AgentActivityCopy.spoken($0, locale: locale) },
                    open: { entry in entry.place.map { place in { model.perform(.showInConversation(place)) } } },
                    openTitle: AgentActivityCopy.showInConversation, showsAccount: AgentActivityCopy.showsAccount(listed)
                ) { text, kind in
                    PrefsText(text, role: kind == .heading ? AgentActivityCopy.headingRole : AgentActivityCopy.valueRole,
                              colour: .fixed(AgentActivityCopy.ink(kind)))
                } reset: {
                    PrefsText(AgentActivityCopy.historyReset, role: AgentActivityCopy.valueRole, colour: .fixed(.prefsDescriptionText))
                } more: {
                    Button(AgentActivityCopy.showMore) { model.perform(.moreActivity) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                        .accessibilityLabel(AgentActivityCopy.showMore).disabled(facts.loadingMore)
                    if facts.loadingMore {
                        PrefsStatusLine(AgentActivityCopy.reading)
                    } else if facts.failedMore {
                        PrefsStatusLine(AgentActivityCopy.unreadable)
                    }
                }
            }
        }
    }

    /// Ordinary entries have six cells. Reset rows use the table's one-line note.
    private func values(_ entry: AgentActivityEntry) -> [String]? {
        guard !entry.isReset else { return nil }
        return [entry.at.map { AgentActivityCopy.cellTime($0, locale: locale) } ?? AgentActivityCopy.noTime,
                entry.app, entry.account, entry.action, entry.conversation, entry.result]
    }
}

/// The alerts of Settings › Agents' destructive changes.
extension View {
    /// The alert of the confirmation shown now when `shows` accepts it ([C68]): its title and message, Cancel (the
    /// default, also Escape) and the destructive button, which writes the change.
    func agentsConfirmation(_ model: AgentsPaneModel, shows: @escaping (AgentsConfirmation) -> Bool) -> some View {
        let shown = model.facts.confirming.flatMap { shows($0) ? $0 : nil }
        return alert(
            shown.map(AgentsConfirmationText.init).map(\.title) ?? "",
            isPresented: Binding(get: { model.facts.confirming.map(shows) ?? false }, set: { presented in
                if !presented, model.facts.confirming.map(shows) == true {
                    model.perform(.cancelConfirmation)
                }
            }),
            presenting: shown
        ) { confirmation in
            let text = AgentsConfirmationText(confirmation)
            Button(AgentsCopy.cancel, role: .cancel) { model.perform(.cancelConfirmation) }.accessibilityLabel(AgentsCopy.cancel)
            Button(text.confirm, role: .destructive) { model.perform(.confirm(confirmation)) }.accessibilityLabel(text.confirm)
        } message: { confirmation in
            Text(AgentsConfirmationText(confirmation).message)
        }
    }
}

/// The words of a confirmation's alert.
nonisolated package struct AgentsConfirmationText: Sendable, Hashable {
    /// The title.
    package let title: String
    /// The message.
    package let message: String
    /// The destructive button.
    package let confirm: String

    /// The words of `confirmation`.
    package init(_ confirmation: AgentsConfirmation) {
        switch confirmation {
        case .remove(_, let name):
            title = AgentsCopy.removeTitle(name)
            message = AgentsCopy.removeMessage
            confirm = AgentsCopy.removeConfirm
        case .clearHistory:
            title = AgentsCopy.clearTitle
            message = AgentsCopy.clearMessage
            confirm = AgentsCopy.clearConfirm
        case .forgetAll:
            title = AgentsCopy.forgetAllTitle
            message = AgentsCopy.forgetAllMessage
            confirm = AgentsCopy.forgetAllConfirm
        }
    }
}

/// Reading an index that may be out of range.
extension Array {
    /// The element at `index`, `nil` outside the array.
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
