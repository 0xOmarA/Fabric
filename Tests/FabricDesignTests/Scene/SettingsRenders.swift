import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSearch
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The Settings window (DESIGN.md 3.24) rendered through `DesignScene` after Noor signs in: every pane of the list and
/// each of her account's three tabs, in light and dark, at the window's 780 by 640 pt. Each render draws the pane list
/// with the account row and the nine panes, the pane's header and its sections.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsRenders {
    /// The Settings window's size.
    static let size = DesignSize(width: 780, height: 640)
    /// The window made tall enough to show the whole of Account Information, down to its account-ending buttons, and
    /// the whole of Notifications (its keyword area) and Privacy & security (its encryption groups).
    static let wholeForm = DesignSize(width: 780, height: 1_480)

    /// Mistake: Advanced offering the earlier search (the owner's report 7 of 2026-11-22: "Earlier search should not be
    /// an option to users"): neither button, nor its section, is in the composed window.
    @Test func advancedOffersNoSearchChoice() async throws {
        // Arrange
        DrawnTextReader.enable()

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, _ in
            let window = try await Self.open(.advanced, in: scene)
            window.contentView?.layoutSubtreeIfNeeded()
            return ["Use Earlier Search", "Use New Search", "Message search"].filter { label in
                AgentsPanePressTests.element(labelled: label, in: window) != nil
            }
        }

        // Assert
        #expect(run.value == [])
    }

    /// Every pane and tab with one account, light and dark, with Account information, Notifications and Privacy &
    /// security also whole: the window is 780 pt wide in every pane, and its title is
    /// the chosen pane's name. `settingsHeaderReadsPreferences`: the modal header reads "Preferences", as Slack's does,
    /// and the pane list reads its panes in sentence case ("Messages & media", "Privacy & security").
    @Test func settingsRendersEveryPaneWithOneAccount() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let key = session.surface.key
            await Self.answerAccountReads(of: session, in: scene)
            let panes: [(String, SettingsPane)] =
                SettingsPaneKind.allCases.map { (Self.state(of: $0), $0.pane) } + [
                    ("account-information", .account(key, tab: .accountInformation)), ("devices", .account(key, tab: .devices)),
                    ("server-settings", .account(key, tab: .serverSettings)),
                ]
            var outputs: [SettingsRender] = []
            for (state, pane) in panes {
                let window = try await Self.open(pane, in: scene)
                switch pane {
                case .notifications:
                    try await scene.settle("the notification pane's facts") {
                        if case .ready = session.settings.notifications { true } else { false }
                    }
                case .account(_, .devices):
                    let sessions = session.settings.sessions
                    await Self.answerAccountReads(of: session, in: scene)
                    try await scene.settle("the devices list") { sessions.state.listing != .loading }
                case .account(_, .accountInformation):
                    let panes = scene.composition.window?.settings?.panes
                    _ = panes?.content(for: pane)
                    await Self.answerAccountReads(of: session, in: scene)
                    try await scene.settle("the email and phone list") { panes?.accountModels(key)?.form.facts.contacts != .loading }
                default:
                    break
                }
                for appearance in RenderSet.a.appearances {
                    let key = try RenderKey(surface: "s24", state: state, appearance: appearance, size: Self.size)
                    let output = try await scene.render(RenderRequest(key: key), of: window, into: folder)
                    outputs.append(SettingsRender(output: output, title: window.title, width: window.frame.width))
                }
                if [.account(key, tab: .accountInformation), .notifications, .privacyAndSecurity].contains(pane) {
                    for appearance in RenderSet.a.appearances {
                        let key = try RenderKey(surface: "s24", state: state + "-whole", appearance: appearance, size: Self.wholeForm)
                        let output = try await scene.render(RenderRequest(key: key), of: window, into: folder)
                        outputs.append(SettingsRender(output: output, title: window.title, width: window.frame.width))
                    }
                }
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 36)
        for render in run.value {
            #expect(FileManager.default.fileExists(atPath: render.output.png.path))
            #expect(render.width == 780, "\(render.output.sidecar.render)")
        }
        #expect(run.value.first?.title == "Notifications")
        #expect(run.value.last?.title == "Accounts")
        let words = RenderedText.texts(in: try #require(run.value.first).output.sidecar)
        #expect(RenderedText.contains("Preferences", in: words), "\(words)")
        #expect(!words.contains("Settings"), "the header still reads Settings: \(words)")
        #expect(RenderedText.contains("Messages & media", in: words) && RenderedText.contains("Privacy & security", in: words), "\(words)")
    }

    /// Mistake: the Devices pane drawn only once its list arrived (C-25): with `GET /devices` held the pane shows its
    /// skeleton rows and "Loading devices…" (`devices-first-wait`; N28L-22: it said "sessions", a word the pane uses nowhere else); once the server refuses the read it shows why, with
    /// Try Again, and no loading line (`devices-read-failed`), light and dark. The failure's line starts 12 pt inside the
    /// card, as a device row's tile does, and sits at least 22 pt under the section title (the title's gap and the card's
    /// 12 pt top inset): it was centred as a block 145 pt in and touched the card's top edge.
    @Test func devicesPaneShowsItsFirstWaitAndAFailedRead() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")
        let devices = RequestPattern(.get, "/_matrix/client/v3/devices")

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let sessions = session.settings.sessions
            let server = scene.worlds.org.server
            let earlier = server.count(matching: devices)
            server.hold(devices)
            let window = try await Self.open(.account(session.surface.key, tab: .devices), in: scene)
            _ = await server.awaitRequest(devices, count: earlier + 1)
            await scene.rest()
            var outputs: [(state: String, output: RenderOutput)] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "devices-first-wait", appearance: appearance, size: Self.size)
                outputs.append(("wait", try await scene.render(RenderRequest(key: key), of: window, into: folder)))
            }
            server.enqueue(.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Not allowed")), for: devices)
            server.release(devices)
            try await scene.settle("the failed devices read") { sessions.state.listing != .loading }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "devices-read-failed", appearance: appearance, size: Self.size)
                outputs.append(("failed", try await scene.render(RenderRequest(key: key), of: window, into: folder)))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 4)
        for (state, output) in run.value {
            let words = RenderedText.texts(in: output.sidecar)
            #expect(FileManager.default.fileExists(atPath: output.png.path(percentEncoded: false)))
            #expect(RenderedText.contains("Loading devices…", in: words) == (state == "wait"), "\(state): \(words)")
            #expect(RenderedText.contains("Try Again", in: words) == (state == "failed"), "\(state): \(words)")
        }
        for (_, output) in run.value.filter({ $0.state == "failed" }) {
            let title = try #require(RenderedText.frames(of: "Devices", in: output.sidecar).filter { $0.x > 220 }.min { $0.x < $1.x })
            let line = try #require(RenderedText.frames(of: "The server refused the request.", in: output.sidecar).first)
            #expect(abs(line.x - title.x - 12) <= 1.5, "the line starts \(line.x - title.x) pt inside the card")
            #expect(line.y - (title.y + title.height) >= 22, "the line sits \(line.y - title.y - title.height) pt under the title")
        }
    }

    /// Mistake: the assembled Devices pane drawn only with This Mac chosen (C-334): with the other device chosen it
    /// shows Fabric's own Sign Out… under Rename… (`devices-other-chosen`), and when a read lists no session it says so
    /// with no device row (`devices-empty`), light and dark. The account page's routes and an old session of this Mac
    /// need an OAuth account and an earlier sign-in of this Mac, which no design world holds; `SecuritySettingsRenders`
    /// draws them in the same pane view.
    @Test func devicesPaneShowsAnotherDeviceChosenAndAnEmptyList() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")
        let devices = RequestPattern(.get, "/_matrix/client/v3/devices")

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let sessions = session.settings.sessions
            let window = try await Self.open(.account(session.surface.key, tab: .devices), in: scene)
            try await scene.settle("the devices list") { sessions.state.listing != .loading }
            guard case .listed(let listed) = sessions.state.listing, let other = listed.first(where: { !$0.isCurrent }) else {
                Issue.record("no other device listed: \(sessions.state.listing)")
                return [(state: String, output: RenderOutput)]()
            }
            await scene.operate("devices.choose") { sessions.chosenDevice.value = other.id }
            await scene.rest()
            var outputs: [(state: String, output: RenderOutput)] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "devices-other-chosen", appearance: appearance, size: Self.size)
                outputs.append(("chosen", try await scene.render(RenderRequest(key: key), of: window, into: folder)))
            }
            scene.worlds.org.server.enqueue(.response(.ok(["devices": []])), for: devices)
            await scene.operate("devices.load") { sessions.load() }
            try await scene.settle("the empty list") { sessions.state.listing == .listed([]) }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "devices-empty", appearance: appearance, size: Self.size)
                outputs.append(("empty", try await scene.render(RenderRequest(key: key), of: window, into: folder)))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == 4)
        for (state, output) in run.value {
            let words = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(SessionsCopy.signOut, in: words) == (state == "chosen"), "\(state): \(words)")
            #expect(RenderedText.contains(SessionsCopy.noSessions, in: words) == (state == "empty"), "\(state): \(words)")
        }
    }

    /// Mistake: the Appearance pane never drawn under Increase Contrast with a brought-in theme chosen (C-355): it shows
    /// the theme chosen in the pop-up and, under it, the line that Fabric shows its own high-contrast colours, light and
    /// dark (`appearance-increased-contrast`), at least 8 pt above Import Theme… (it touched the button row).
    @Test func appearanceSaysIncreaseContrastOverridesTheChosenTheme() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")
        let source = ##"{"$schema":"fabric-theme-1","version":1,"name":"Harbour","light":{"listSelected":"#E5F3FF"},"dark":{"listSelected":"#1D3B53"}}"##
        let theme = try #require(ThemeFile.read(Array(source.utf8)).theme)
        let listing = ThemeListing(id: 7, theme: theme)

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, _ in
            let controller = try #require(scene.composition.window)
            await scene.operate("themes.show") { controller.themes.model.show([listing], chosen: listing.id) }
            let window = try await Self.open(.appearance, in: scene)
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.c.appearances {
                let key = try RenderKey(surface: "s24", state: "appearance-increased-contrast", appearance: appearance, contrast: .high, size: Self.size)
                outputs.append(try await scene.render(RenderRequest(key: key, set: .c), of: window, into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.count == RenderSet.c.appearances.count)
        for output in run.value {
            let words = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains(ThemePaneCopy.increasedContrast, in: words), "\(words)")
            #expect(RenderedText.contains("Harbour", in: words), "\(words)")
            let line = try #require(RenderedText.frames(of: ThemePaneCopy.increasedContrast, in: output.sidecar).first)
            let button = try #require(RenderedText.buttons(titled: ThemePaneCopy.importTheme, in: output.sidecar).first)
            #expect(button.y - (line.y + line.height) >= 8, "the line ends \(button.y - line.y - line.height) pt above Import Theme…")
        }
    }

    /// The Privacy & Security row's dot follows the open account's security overview (`settingsNavBadgesFollowTheirFacts`):
    /// once Fabric reads an identity that has not verified this Mac (Noor's first device published it before Fabric
    /// signed in), the row carries the dot; the render shows it, light and dark.
    @Test func privacyDotFollowsTheOpenAccountsVerification() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")

        // Act
        let run = try await DesignScene.run(cloning: .unverifiedMac) { scene, corpus in
            let session = corpus.session
            await Self.answerAccountReads(of: session, in: scene)
            let window = try await Self.open(.privacyAndSecurity, in: scene)
            let model = try #require(scene.composition.window?.settings?.model)
            try await scene.settle("the Privacy & Security dot") { model.badges.macUnverified }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "privacy-and-security-unverified-mac", appearance: appearance, size: Self.size)
                outputs.append(try await scene.render(RenderRequest(key: key), of: window, into: folder))
            }
            return (model.badges.badge(of: .privacyAndSecurity), outputs)
        }

        // Assert
        #expect(run.value.0 == .dot)
        #expect(run.value.1.count == 2)
    }

    /// Account Information with Show when I'm online turned off (3.24.14's render of the state): the checkbox off, the
    /// Status field disabled and its help line under it, the whole form, light and dark.
    @Test func statusHelpShowsWhileOnlineIsOff() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            let session = corpus.session
            let key = session.surface.key
            await Self.answerAccountReads(of: session, in: scene)
            let pane = SettingsPane.account(key, tab: .accountInformation)
            let window = try await Self.open(pane, in: scene)
            let panes = try #require(scene.composition.window?.settings?.panes)
            _ = panes.content(for: pane)
            let form = try #require(panes.accountModels(key)?.form)
            try await scene.settle("the presence choice") { form.facts.showOnline != nil }
            await scene.operate("scene.showOffline") { form.perform(.showOnline(false)) }
            try await scene.settle("the checkbox off") { form.facts.showOnline == false }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let renderKey = try RenderKey(surface: "s24", state: "account-information-offline-whole", appearance: appearance, size: Self.wholeForm)
                outputs.append(try await scene.render(RenderRequest(key: renderKey), of: window, into: folder))
            }
            return (outputs, form.facts.showOnline)
        }

        // Assert
        /* The help line is drawn exactly while the checkbox is off (`StatusFieldRow`); the picture is for the eye. Text
           recognition of its 13 pt grey line is not steady enough to assert on (DESIGN.md 5.6's no-flaky rule), and
           SwiftUI's offscreen accessibility tree lists none of the form's words. */
        let (outputs, showOnline) = run.value
        #expect(showOnline == false)
        #expect(outputs.count == 2)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path(percentEncoded: false)) })
    }

    /// The keyboard resting on Add Account… (3.24's Keyboard): Down from Noor's account row moves the keyboard onto Add
    /// Account…, which draws Slack's focus look round its pill (a 1 pt `prefsNavFocusRing` line in a 3 pt
    /// `prefsNavFocusHalo` halo) while the selection stays on the account; the render shows the look, light and dark.
    @Test func keyboardRestsOnAddAccount() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{F701}",
            charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let key = session.surface.key
            await Self.answerAccountReads(of: session, in: scene)
            let pane = SettingsPane.account(key, tab: .accountInformation)
            let window = try await Self.open(pane, in: scene)
            let settings = try #require(scene.composition.window?.settings)
            _ = settings.panes.content(for: pane)
            await Self.answerAccountReads(of: session, in: scene)
            try await scene.settle("the email and phone list") { settings.panes.accountModels(key)?.form.facts.contacts != .loading }
            let list = settings.columns.list
            await scene.operate("scene.downOntoAddAccount") { list.table.keyDown(with: down) }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let renderKey = try RenderKey(surface: "s24", state: "add-account-keyboard", appearance: appearance, size: Self.size)
                outputs.append(try await scene.render(RenderRequest(key: renderKey), of: window, into: folder))
            }
            return (rested: list.table.keyboardCommandRow, addAccount: list.rows.firstIndex(of: .addAccount), stayed: settings.model.pane == pane, outputs: outputs)
        }

        // Assert
        #expect(run.value.rested != nil)
        #expect(run.value.rested == run.value.addAccount)
        #expect(run.value.stayed)
        #expect(run.value.outputs.count == 2)
    }

    /// Agents with an approved app chosen (3.24.13): its section (Signed by, Access, Accounts, Approved, Last used, Show
    /// Activity… and Remove…) under the card, and the Forget section; then the activity sheet, with rows, the reset row
    /// and Show More. Each light and dark. The scene never shows the Settings window, so AppKit attaches no sheet to it
    /// (the approval sheet neither): the activity sheet is hosted in a window of its own over the pane's facts.
    @Test func agentsPaneShowsTheChosenAppAndItsActivity() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "settings")
        let approved = Date(timeIntervalSince1970: 1_767_000_000)
        let app = AgentAppRow(
            id: "a4d08f90a75ea67ecdb546cecb2447bd", name: "Claude Code", status: AgentsCopy.canReadAndSend,
            detail: AgentAppDetail(
                signer: AgentsCopy.signer(team: "Q6L2SF6YDW", identifier: "com.anthropic.claude-code"), scope: .readAndSend,
                accounts: ["@noor:example.org"], approved: approved, lastUsed: approved.addingTimeInterval(3_600)))
        let waiting = AgentAppRow(id: "K7Q-42F", name: "Claude Desktop", status: AgentsCopy.waiting, request: "K7Q-42F")
        let rows = [
            AgentActivityEntry(
                id: 3, at: approved.addingTimeInterval(3_600), app: "Claude Code", account: "@noor:example.org", action: "Send a message",
                conversation: "Plans", result: "Done"),
            AgentActivityEntry(
                id: 2, at: approved.addingTimeInterval(1_800), app: "Claude Code", account: "@noor:example.org", action: "Read messages",
                conversation: "Plans", result: "Done 4 times"),
            AgentActivityEntry(
                id: 1, at: nil, app: "Claude Code", account: AgentActivityCopy.noAccount, action: "List accounts", conversation: AgentActivityCopy.noConversation,
                result: "Refused: not approved"),
            .reset(id: 0),
        ]

        // Act
        let run = try await DesignScene.run(cloning: .signedIn) { scene, corpus in
            await Self.answerAccountReads(of: corpus.session, in: scene)
            let window = try await Self.open(.agents(request: nil), in: scene)
            let agents = try #require(scene.composition.window?.settings?.panes.agents)
            try await scene.settle("the pane read") { agents.facts.apps != .reading }
            var facts = agents.facts
            facts.access = .known(true)
            facts.apps = .listed([waiting, app])
            facts.selectedRequest = app.id
            let chosen = facts
            await scene.operate("scene.chooseApp") { agents.show(chosen) }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "agents-chosen-app-whole", appearance: appearance, size: Self.wholeForm)
                outputs.append(try await scene.render(RenderRequest(key: key), of: window, into: folder))
            }
            facts.activity = AgentActivityFacts(filter: app.id, apps: [AgentActivityApp(id: app.id, name: app.name)], rows: .listed(rows, more: true))
            let sheetModel = AgentsPaneModel(facts: facts) { _ in }
            let sheet = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 560), styleMask: [.titled], backing: .buffered, defer: true)
            sheet.isReleasedWhenClosed = false
            await scene.operate("scene.hostActivitySheet") {
                let host = NSHostingView(rootView: AgentActivitySheet(model: sheetModel))
                sheet.contentView = host
                sheet.setContentSize(host.fittingSize)
            }
            defer { sheet.close() }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s24", state: "agents-activity-sheet", appearance: appearance, size: Self.size)
                outputs.append(try await scene.render(RenderRequest(key: key), of: sheet, into: folder))
            }
            return (outputs, sheet.frame.width)
        }

        // Assert
        let (outputs, sheetWidth) = run.value
        #expect(outputs.count == 4)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path(percentEncoded: false)) })
        #expect(sheetWidth == 720)
    }

    /// Opens Settings on `pane` through the window inside a scene operation, and waits until the pane list names every
    /// account by its display name (the own profile read, whichever pane is open), so every scene shows the account the
    /// same way; the Settings window, never shown.
    static func open(_ pane: SettingsPane, in scene: DesignScene) async throws -> NSWindow {
        let controller = try #require(scene.composition.window)
        await scene.operate("scene.openSettings") {
            controller.openSettings(pane)
        }
        await scene.rest()
        let settings = try #require(controller.settings)
        try await scene.settle("the pane list's account names") {
            !settings.model.accounts.isEmpty && settings.model.accounts.allSatisfy { $0.displayName != nil }
        }
        return try #require(settings.window)
    }

    /// Answers the account reads the design worlds hold no route for, as example.org would, before any account pane opens:
    /// `GET /devices` lists this Mac and Element on Pixel 8, and `GET /account/3pid` lists no address.
    static func answerAccountReads(of session: AccountSession, in scene: DesignScene) async {
        let server = scene.worlds.org.server
        let mac: JSONValue = ["device_id": .string(session.surface.account.deviceId.rawValue), "display_name": "Noor's MacBook Pro"]
        let pixel: JSONValue = ["device_id": "PIXEL8", "display_name": "Element on Pixel 8", "last_seen_ts": 1_767_000_000_000]
        server.answer(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/devices"), with: .ok(["devices": [mac, pixel]]))
        server.answer(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/account/3pid"), with: .ok(["threepids": []]))
        await scene.rest()
    }

    /// A pane's state name in the render's file name.
    static func state(of kind: SettingsPaneKind) -> String {
        switch kind {
        case .notifications: "notifications"
        case .appearance: "appearance"
        case .messagesAndMedia: "messages-and-media"
        case .shortcuts: "shortcuts"
        case .accessibility: "accessibility"
        case .calls: "calls"
        case .privacyAndSecurity: "privacy-and-security"
        case .agents: "agents"
        case .storage: "storage"
        case .sync: "sync"
        case .softwareUpdates: "software-updates"
        case .advanced: "advanced"
        }
    }
}

/// One Settings render with the window's title and width at the render.
struct SettingsRender {
    /// The render.
    let output: RenderOutput
    /// The window's title.
    let title: String
    /// The window's width.
    let width: CGFloat
}
