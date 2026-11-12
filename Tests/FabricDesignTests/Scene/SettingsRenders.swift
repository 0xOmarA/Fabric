import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The Settings window (DESIGN.md 3.24) rendered through `DesignScene` after Noor signs in: every pane of the list and
/// each of her account's three tabs, in light and dark, at the window's 780 by 640 pt. Each render draws the pane list
/// with the account row and the eight panes, the pane's header and its sections.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsRenders {
    /// The Settings window's size.
    static let size = DesignSize(width: 780, height: 640)
    /// The window made tall enough to show the whole of Account Information, down to its account-ending buttons, and
    /// the whole of Notifications (its keyword area) and Privacy & security (its encryption groups).
    static let wholeForm = DesignSize(width: 780, height: 1_480)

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
                    _ = panes?.view(for: pane)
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
        #expect(run.value.count == 28)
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
            _ = panes.view(for: pane)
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
            _ = settings.panes.view(for: pane)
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
        case .calls: "calls"
        case .privacyAndSecurity: "privacy-and-security"
        case .agents: "agents"
        case .storage: "storage"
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
