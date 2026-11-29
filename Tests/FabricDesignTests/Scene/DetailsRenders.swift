import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The details (DESIGN.md 3.13) rendered over the design corpus through `DesignScene`, light and dark: design-review's
/// details sheet on its About and Members tabs (with a member's hover and an empty search), Bob's person page pushed from its Members tab,
/// and, once Ava makes Noor an admin, its About tab with the Edit links, its Settings tab and its Members tab with
/// Sam's request to join and its reason; the Fabric Team space's
/// sheet; and Alice's one-to-one conversation with its profile panel in the right card, its Encryption page and its
/// Shared Conversations page in each read state.
/// The sheet renders at its regular width in its own window. The panel renders in the main window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsRenders {
    /// The corpus parts the details' renders seed: design-review, Alice's one-to-one conversation and the spaces.
    nonisolated static let parts: [CorpusPart] = [.designReview(.conversation), .row(.aliceDirect), .row(.spaces)]

    /// The sheet's size in the standard 900 pt window: 560 by min(640, 900 - 80).
    static let sheetSize = DesignSize(width: Int(DetailsMetrics.sheetWidth), height: Int(DetailsMetrics.sheetHeight(windowHeight: 900)))

    /// design-review's sheet opened with ⌥⌘I: About, Members (one hover), and Bob's person page, each light and dark;
    /// the space's sheet; Alice's profile panel. Every render is written and the sheet's header and tabs are as 3.13.2
    /// gives them for a room of eight joined members.
    @Test func detailsRenderPerKindAndTab() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "details")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let window = try #require(scene.composition.window)
            let room = try #require(manifest.rooms[.designReview])
            await scene.show(room, in: session)
            try await scene.settle("design-review's facts") { window.headerFacts != nil }
            await scene.operate("scene.openDetails") { window.perform(.toggleInspector) }
            try await scene.settle("design-review's sheet with its members") { (window.details.feed?.shown?.count ?? 0) >= 8 }
            let sheet = try #require(window.details.sheet)
            let sheetWindow = try #require(window.details.sheetWindow)
            var outputs: [RenderOutput] = []
            var tabs: [[DetailsTab]] = []
            tabs.append(sheet.content.tabs)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-about", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.membersTab") { sheet.select(.members) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-members", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.memberHover") { sheet.members.showHover(atRow: 3) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-members-hover", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.findMissingMember") { Self.find("Outside the fixture", in: sheet.members) }
            try await scene.settle("the completed member search") { sheet.members.noMatches != nil }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-members-no-matches", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.resetMemberSearch") { Self.find("", in: sheet.members) }
            try await scene.settle("the full Members tab again") { (window.details.feed?.shown?.count ?? 0) >= 8 }
            let bob = try UserId(CorpusPerson.bob.userID)
            await scene.operate("scene.personPage") { sheet.handle(.member(bob)) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "person-page", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheetWindow, into: folder))
            }
            await scene.operate("scene.closeDetails") { window.perform(.toggleInspector) }
            try await corpus.putState(
                as: .ava, in: room, type: "m.room.power_levels",
                content: [
                    "users": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(CorpusPerson.noor.userID), value: 100)])), "users_default": 0,
                    "events_default": 0, "state_default": 50, "ban": 50, "kick": 50, "redact": 50, "invite": 0,
                ])
            let topic = try EventType("m.room.topic")
            try await scene.settle("Noor's admin power in design-review") {
                guard case .read(let capabilities) = window.timeline.shownRoomCapabilities else {
                    return false
                }
                return capabilities.sendState(topic, stateKey: "") == .allowed
            }
            await scene.operate("scene.openAdminDetails") { window.perform(.toggleInspector) }
            try await scene.settle("design-review's sheet with its Settings tab") { window.details.sheet?.content.tabs.contains(.settings) == true }
            let adminSheet = try #require(window.details.sheet)
            let adminWindow = try #require(window.details.sheetWindow)
            tabs.append(adminSheet.content.tabs)
            let aboutKey = try RenderKey(surface: "s13", state: "group-about-admin", appearance: .light, size: Self.sheetSize)
            outputs.append(try await scene.render(RenderRequest(key: aboutKey), of: adminWindow, into: folder))
            await scene.operate("scene.settingsTab") { adminSheet.select(.settings) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-settings", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: adminWindow, into: folder))
            }
            try await corpus.putState(as: .ava, in: room, type: "m.room.join_rules", content: ["join_rule": "knock"])
            try await corpus.call(
                .sam, .post, "knock/\(DesignCorpus.segment(room.rawValue))", body: ["reason": "I'm taking over the header capsules from Ben."])
            await scene.operate("scene.requestMembersTab") { adminSheet.select(.members) }
            try await scene.settle("Sam's request on the Members tab") {
                (window.details.feed?.shown?.groups ?? []).contains { group in group.members.contains { $0.request != nil } }
            }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "group-members-request", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: adminWindow, into: folder))
            }
            try await corpus.putState(
                as: .noor, in: room, type: "m.room.power_levels",
                content: [
                    "users": .object(JSONObject(members: [
                        JSONObject.Member(key: JSONKey(CorpusPerson.noor.userID), value: 100), JSONObject.Member(key: JSONKey(CorpusPerson.bob.userID), value: 25),
                    ])),
                    "users_default": 0, "events_default": 0, "state_default": 50, "ban": 50, "kick": 50, "redact": 50, "invite": 0,
                ])
            try await corpus.putState(
                as: .noor, in: room, type: "m.room.member", stateKey: CorpusPerson.sam.userID,
                content: ["membership": "ban", "reason": "Posting links to the wrong project"])
            await scene.operate("scene.adminCardsTab") { adminSheet.select(.settings) }
            let customLevel = L10n.roomAdminCustomLevel(level: 25)
            try await scene.settle("the Settings tab's Roles with Bob's custom level and Banned People with Sam") {
                let shown = Self.texts(in: adminWindow.contentView)
                return shown.contains(L10n.roomAdminBannedTitle()) && shown.contains { $0.contains(customLevel) }
            }
            for (state, title) in [("group-settings-permissions-roles", L10n.roomAdminPermissionsTitle()), ("group-settings-banned", L10n.roomAdminBannedTitle())] {
                await scene.operate("scene.scrollToAdminCard") { Self.scrollToTop(of: title, in: adminWindow.contentView) }
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: "s13", state: state, appearance: appearance, size: Self.sheetSize)
                    outputs.append(try await scene.render(RenderRequest(key: key), of: adminWindow, into: folder))
                }
            }
            await scene.operate("scene.closeAdmin") { window.perform(.toggleInspector) }
            let space = try #require(manifest.rooms[.fabricTeam])
            await scene.operate("scene.spaceDetails") { window.showSpaceDetails(space) }
            try await scene.settle("the space's sheet") { window.details.sheet != nil }
            let spaceWindow = try #require(window.details.sheetWindow)
            tabs.append(try #require(window.details.sheet).content.tabs)
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s13", state: "space-about", appearance: appearance, size: Self.sheetSize)
                outputs.append(try await scene.render(RenderRequest(key: key), of: spaceWindow, into: folder))
            }
            await scene.operate("scene.closeSpace") { window.perform(.toggleInspector) }
            let alice = try #require(manifest.rooms[.aliceDirect])
            await scene.show(alice, in: session)
            try await scene.settle("Alice's facts") { window.headerFacts != nil && window.conversation != .none }
            await scene.operate("scene.openProfile") { window.perform(.toggleInspector) }
            try await scene.settle("Alice's profile panel") { window.details.panel != nil }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s13", state: "person-panel", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let panel = try #require(window.details.panel)
            let press = { (command: DetailsCommand) in
                _ = panel.body.cardViews.flatMap(\.rowViews).first { $0.rowCommand == command }?.accessibilityPerformPress()
            }
            await scene.operate("scene.encryptionPage") { press(.encryption) }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s13", state: "person-panel-encryption", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            await scene.operate("scene.backToProfile") { panel.pop() }
            await scene.operate("scene.sharedConversations") { press(.sharedConversations) }
            try await scene.settle("Alice's shared conversations") {
                panel.pages.last?.cards?.cards.flatMap(\.rows).contains { if case .conversation = $0 { true } else { false } } == true
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s13", state: "person-panel-shared", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            outputs += try await Self.drawSharingReadStates(in: panel, scene: scene, into: folder)
            return DetailsRun(outputs: outputs, tabs: tabs)
        }

        // Assert
        #expect(run.value.outputs.count == 33)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
        }
        #expect(run.value.tabs.first == [.about, .members])
        #expect(run.value.tabs.dropFirst().first == [.about, .members, .settings])
        #expect(run.value.tabs.last?.contains(.members) == false)
    }

    /// Every label's words under `view`.
    private static func texts(in view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        return ((view as? NSTextField).map { [$0.stringValue] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }

    /// Scrolls the scroll view holding the label that reads `title` so the label is at its top.
    private static func scrollToTop(of title: String, in view: NSView?) {
        func label(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == title { return field }
            return view.subviews.lazy.compactMap { label(in: $0) }.first
        }
        guard let view, let found = label(in: view), let scroll = found.enclosingScrollView, let document = scroll.documentView else {
            return
        }
        let frame = found.convert(found.bounds, to: document)
        let visible = scroll.contentView.bounds.height
        let top = document.isFlipped ? frame.minY - 12 : frame.maxY + 12 - visible
        let limit = max(document.bounds.height - visible, 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(max(top, 0), limit)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// Edits the Members tab's own search field as a text change, with no system key event.
    private static func find(_ query: String, in members: DetailsMembersView) {
        members.findField.stringValue = query
        members.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: members.findField))
    }

    /// Renders the incomplete sharing states with the production plan in the regular right-card column.
    private static func drawSharingReadStates(in panel: ProfilePanelController, scene: DesignScene, into folder: RenderRunFolder) async throws -> [RenderOutput] {
        let page = DetailsPage.cards(title: L10n.detailsSharedConversations(), cards: []) { _ in }
        let cards = try #require(page.cards)
        await scene.operate("scene.openIncompleteSharing") {
            panel.pop()
            panel.push(page)
        }
        let states: [(name: String, server: MutualServerList, caption: MutualRoomsCaption, loading: Bool)] = [
            ("pending", .loading(total: nil), .thisMacOnly, true),
            ("local-only", .notServed, .thisMacOnly, false),
            ("failed", .unavailable(.unavailable), .serverDidNotList, false),
        ]
        var outputs: [RenderOutput] = []
        for state in states {
            let content = DetailsPlan.sharedCards([], server: state.server, caption: state.caption)
            let loading = state.loading
            await scene.operate("scene.showSharingReadState") {
                cards.show(content)
                cards.showLoadingRow(loading)
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s13", state: "person-panel-shared-\(state.name)", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
        }
        return outputs
    }
}

/// What the details' run produced.
struct DetailsRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The sheets' tabs: design-review's as a member, then as an admin, then the space's.
    let tabs: [[DetailsTab]]
}
