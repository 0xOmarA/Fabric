import AppKit
import FabricCore
import FabricSync
import FabricTestTime
import FabricTestViews
import Testing

@testable import FabricUI

/// Late administration sections leave the cards already on screen available to the user.
@MainActor
struct RoomAdminCardUpdatesTests {
    /// Completing a sibling read keeps the existing settings view and its mounted Appendix card.
    @Test func addingAnAdministrationSectionKeepsExistingCards() throws {
        let room = try RoomId("!room:example.org")
        let settings = RoomSettings(name: "Plans", topic: "Weekly", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed)
        let model = RoomSettingsModel(room: room, settings: settings, editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let tab = RoomSettingsTabController(model: model)
        let window = DirectoryPointerTests.window(for: tab)
        defer { window.close() }
        let first = RoomSettingsSection("Addresses", rows: [.note("No addresses.")])
        let second = RoomSettingsSection("Banned People", rows: [.note("No bans.")])
        tab.showAdministration([first])
        DirectoryPointerTests.apply(tab, in: window)
        let core = try #require(TestViews.all(SettingsCardView.self, in: tab.view).first { !$0.isDescendant(of: first.view) })
        let mounted = try #require(TestViews.all(NSStackView.self, in: tab.view).first {
            $0.arrangedSubviews.contains { $0 === first.view }
        })

        tab.showAdministration([first, second])
        DirectoryPointerTests.apply(tab, in: window)
        let current = TestViews.all(SettingsCardView.self, in: tab.view)
        let retainsCore = current.contains { $0 === core }
        let retainsFirst = mounted.arrangedSubviews.contains { $0 === first.view }
        let mountsSecond = mounted.arrangedSubviews.contains { $0 === second.view }

        #expect(retainsCore && retainsFirst && mountsSecond)
        #expect(tab.appendix == [first.view, second.view])
    }

    /// A repeated title, a passive row and a local remedy keep independent recipients across a refresh.
    @Test func controlsKeepTheirSubjectsWhenSectionsRefresh() throws {
        typealias Section = RoomSettingsSection
        var activated: [String] = []
        let room = try RoomId("!room:example.org")
        let model = RoomSettingsModel(
            room: room, settings: RoomSettings(name: "Plans", topic: "", joinRule: .invite, history: .shared, encrypted: false, guests: .notAllowed),
            editor: ScriptedRoomGateways(), time: ManualTimeSource().timeSource)
        let tab = RoomSettingsTabController(model: model)
        let window = DirectoryPointerTests.window(for: tab)
        defer { window.close() }
        func section(_ members: [String]) -> Section {
            let rows: [Section.Row] = members.map { member in
                .value(label: "Server", value: member, link: .init("Unblock", reach: .others) { activated.append(member) })
            }
            return Section("Servers", rows: [.note("Changes apply to this room.")] + rows,
                           footer: .problem("Refresh failed", remedy: .init("Retry") { activated.append("refresh") }))
        }
        tab.showAdministration([section(["east.example", "west.example"])])

        tab.showAdministration([section(["west.example", "east.example"])])
        DirectoryPointerTests.apply(tab, in: window)
        let controls = TestViews.all(NSButton.self, in: tab.view)
        let unblocks = controls.compactMap { $0 as? LinkButton }.filter { $0.title == "Unblock" }
        let subjects = unblocks.map { $0.cell?.accessibilityLabel() }
        #expect(subjects == ["Unblock, Server, west.example", "Unblock, Server, east.example"])
        let edits = controls.compactMap { $0 as? LinkButton }.filter { $0.title == FormsCopy.edit }
        let labels = edits.compactMap { $0.cell?.accessibilityLabel() }
        #expect(!edits.isEmpty && Set(labels).count == edits.count)
        let retry = try #require(controls.first { $0.title == "Retry" })
        for control in unblocks { control.performClick(nil) }
        retry.performClick(nil)

        let protected = unblocks.allSatisfy(\.refusesFirstClick)

        #expect(protected)
        #expect(activated == ["west.example", "east.example", "refresh"])
    }
}
