import AppKit
import FabricAccount
import FabricCore
import FabricPresentation
import FabricUI
import Testing

/// The Settings window's navigation and pane list (DESIGN.md 3.24): the fixed order of the list, the account rows
/// following the registry, the chosen account the pop-ups share, restoration of the chosen row and each account's tab,
/// the badges, and the app-wide rows writing each change once.
@MainActor
struct SettingsWindowTests {
    let ava: SettingsAccount
    let ben: SettingsAccount

    @Test func accountChoicesKeepNamesakesAndSessionsDistinct() throws {
        let work = try UserId("@ava.work:example.org")
        let home = try UserId("@ava.home:example.org")
        let other = try UserId("@ava.home:example.net")
        let labels = AccountCaption.list([(work, "Ava"), (work, "Ava"), (home, "Ava"), (other, "Ava"), (ben.userId, "Ben")])
        #expect(labels.map(\.choice) == [
            "Ava (@ava.work) · Session 1", "Ava (@ava.work) · Session 2",
            "Ava (@ava.home:example.org)", "Ava (@ava.home:example.net)", "Ben",
        ])
        #expect(labels[1].address == "@ava.work:example.org · Session 2")
        #expect(AccountCaption.list([(work, "Ava")]).first?.choice == "Ava")
    }

    /// The two accounts.
    init() throws {
        ava = SettingsAccount(
            key: try AccountKey("0123456789abcdef0123456789abcdef"), userId: try UserId("@ava:example.org"), displayName: UserText("Ava Chen"), access: .member)
        ben = SettingsAccount(
            key: try AccountKey("fedcba9876543210fedcba9876543210"), userId: try UserId("@ben:matrix.example.net"), displayName: UserText("Ben Ortiz"),
            access: .member)
    }

    /// The list holds the account rows in the registry's order, then Add Account… (with the hairline at its foot, no row of
    /// its own) and the twelve panes with Agents right after Privacy & Security (`settingsPaneListOrderIsFixed`).
    @Test func settingsPaneListOrderIsFixed() {
        let accounts = [ben, ava]

        let rows = SettingsListRow.rows(accounts: accounts)

        #expect(
            rows == [
                .account(ben.key), .account(ava.key), .addAccount, .pane(.notifications), .pane(.appearance),
                .pane(.messagesAndMedia), .pane(.accessibility), .pane(.shortcuts), .pane(.calls), .pane(.privacyAndSecurity), .pane(.agents), .pane(.storage), .pane(.sync), .pane(.softwareUpdates), .pane(.advanced),
            ])
        #expect(rows.map(\.height) == [32.75, 32.75, 49.75] + Array(repeating: 32.75, count: SettingsPaneKind.allCases.count))
        #expect(rows.filter { $0.selectable == nil } == [.addAccount])
    }

    /// When the chosen account row's account signs out, the window chooses the first remaining account on the tab it
    /// showed last, and Notifications once no account is left (`settingsAccountRowsFollowTheRegistry`).
    @Test func chosenAccountRowGivesWayWhenItsAccountSignsOut() {
        let model = SettingsModel()
        model.showAccounts([ava, ben])
        model.select(.account(ava.key, tab: .devices))
        model.select(.account(ben.key, tab: .serverSettings))

        model.showAccounts([ava])
        let afterBen = model.pane
        model.showAccounts([])
        let afterAva = model.pane

        #expect(afterBen == .account(ava.key, tab: .devices))
        #expect(afterAva == .notifications)
    }

    /// Before the registry answers, the rows are only the open sessions: a kept account row whose session is not open
    /// stays chosen and kept, and gives way only once the registry's own list leaves its account out.
    @Test func keptAccountRowWaitsForTheRegistrysList() {
        let memory = MemorySettingsMemory()
        memory.lastRow = .account(ben.key)
        let model = SettingsModel(memory: memory)

        model.showAccounts([ava], complete: false)
        let beforeTheRegistry = model.pane
        let keptBefore = memory.lastRow
        model.showAccounts([ava], complete: true)
        let afterTheRegistry = model.pane

        #expect(beforeTheRegistry == .account(ben.key, tab: .accountInformation))
        #expect(keptBefore == .account(ben.key))
        #expect(afterTheRegistry == .account(ava.key, tab: .accountInformation))
    }

    /// Opening a pane for a named account chooses that account for the per-account panes; an account row's pane keeps
    /// its own account; Settings… with the shown account opens that account's row on its last tab.
    @Test func openersChooseTheirAccount() {
        let model = SettingsModel()
        model.showAccounts([ava, ben])
        model.select(.account(ben.key, tab: .devices))
        model.select(SettingsPaneRow.pane(.calls))

        model.open(.notifications, account: ava.key)
        let named = model.chosenAccount?.key
        model.open(.account(ben.key, tab: .devices), account: ava.key)
        let row = model.chosenAccount?.key
        model.openAccounts(preferring: ava.key, focus: .statusField)
        let shown = model.pane
        let focus = model.focus

        #expect(named == ava.key)
        #expect(row == ben.key)
        #expect(shown == .account(ava.key, tab: .accountInformation))
        #expect(focus == .statusField)
    }

    /// The chosen row and each account's last tab come back in a new window over the same memory, as after a relaunch.
    @Test func chosenRowAndTabsAreRestored() {
        let memory = MemorySettingsMemory()
        let first = SettingsModel(memory: memory)
        first.showAccounts([ava, ben])
        first.select(.account(ava.key, tab: .serverSettings))
        first.select(.account(ben.key, tab: .devices))

        let second = SettingsModel(memory: memory)
        second.showAccounts([ava, ben])
        second.select(.account(ava.key))

        #expect(second.pane == .account(ava.key, tab: .serverSettings))
        #expect(second.tab(of: ben.key) == .devices)
        #expect(SettingsMemoryCode.row(SettingsMemoryCode.code(of: .pane(.privacyAndSecurity))) == .pane(.privacyAndSecurity))
        #expect(SettingsMemoryCode.row("unknown") == nil)
    }

    /// The Account pop-up appears with two or more accounts, and choosing in it makes that account the window's chosen
    /// account, which both pop-ups and the pane list follow (`perAccountPanesFollowTheAccountPopUp`).
    @Test func accountPopUpChoosesTheWindowsAccount() {
        let model = SettingsModel()
        model.showAccounts([ava])
        let oneAccount = model.showsAccountPopUp
        model.showAccounts([ava, ben])
        model.select(.notifications)

        model.chooseAccount(ben.key)

        #expect(oneAccount == false)
        #expect(model.showsAccountPopUp)
        #expect(model.chosenAccount?.key == ben.key)
        #expect(model.pane == .notifications)
    }

    /// Agents carries the count of pending requests and Privacy & Security a dot while this Mac is unverified; nothing
    /// else carries a badge, and a count of zero or less shows none (`settingsNavBadgesFollowTheirFacts`).
    @Test func navBadgesFollowTheirFacts() {
        let badges = SettingsBadges(pendingAgentRequests: 2, macUnverified: true)
        let none = SettingsBadges(pendingAgentRequests: -1, macUnverified: false)

        let shown = Dictionary(uniqueKeysWithValues: SettingsPaneKind.allCases.compactMap { pane in
            badges.badge(of: pane).map { (pane, $0) }
        })
        let hidden = SettingsPaneKind.allCases.compactMap { none.badge(of: $0) }

        #expect(shown == [.privacyAndSecurity: .dot, .agents: .count(2)])
        #expect(hidden.isEmpty)
        #expect(SettingsCopy.accessibilityLabel(.agents, badge: .count(1)) == "Agents, 1 request waiting")
    }

    /// An app-wide row writes its change once, when it changes, with the values before and after it, and shows it at once;
    /// a value that changed elsewhere (View › Bigger) shows without a write (`settingsWritesApplyAtOnce`).
    @Test func localRowsWriteEachChangeOnce() {
        var written: [(SettingsPreferenceValues, SettingsPreferenceValues)] = []
        let model = SettingsLocalModel(
            values: .standard, actions: SettingsLocalActions(write: { written.append(($0, $1)) }, clearMediaCache: {}, openPrivacySettings: { _ in }))
        var elsewhere = SettingsPreferenceValues.standard
        elsewhere.textScale = .size21

        model.change { $0.downloadLimit = 20_971_520 }
        model.change { $0.downloadLimit = 20_971_520 }
        let shownAtOnce = model.values.downloadLimit
        model.show(elsewhere)

        #expect(written.map(\.0.downloadLimit) == [SettingsPreferenceValues.standard.downloadLimit])
        #expect(written.map(\.1.downloadLimit) == [20_971_520])
        #expect(model.values.textScale == .size21)
        #expect(shownAtOnce == 20_971_520)
    }

    /// The pane list shows the model's rows with the chosen row selected, and Add Account… is never selected.
    @Test func paneListSelectsTheChosenRowOnly() {
        let model = SettingsModel()
        model.showAccounts([ava])
        model.select(.agents(request: nil))
        var added = 0
        let list = SettingsPaneListController(model: model) { added += 1 }
        _ = list.view

        list.refresh()
        let selectable = (0..<list.rows.count).filter { list.tableView(list.table, shouldSelectRow: $0) }

        #expect(list.table.numberOfRows == SettingsPaneKind.allCases.count + 2)
        #expect(list.rows[list.table.selectedRow] == .pane(.agents))
        #expect(selectable.map { list.rows[$0] }.contains(.addAccount) == false)
        #expect(selectable.count == SettingsPaneKind.allCases.count + 1)
        #expect(added == 0)
    }
}
