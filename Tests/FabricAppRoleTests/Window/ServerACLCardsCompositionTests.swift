import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
@testable import FabricUI
import FabricWork
import Foundation
import Testing

/// Room Settings › Moderation's Blocked Servers and Policy Server cards in the production window (DESIGN.md 3.18.8,
/// 3.18.11; the requirements audit's item 27): Block a Server… asks for a name, refuses the account's own server with
/// its sentence before asking or sending anything, asks "Block evil.example?" and queues the guarded ACL edit; a
/// received ACL that lets no server in says so; a member below the ACL's level reads the card with no control; the IP
/// switch refuses a click that only brings Fabric forward and queues its edit at once; Set… refuses a policy server with
/// no joined user before reading anything, and names one with a joined user after reading its key and asking.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerACLCardsCompositionTests {
    /// Power levels with `users` (JSON object text) and `extra` members.
    static func levels(_ users: String, extra: String = "") -> SceneState {
        SceneState(type: "m.room.power_levels", content: #"{"users":\#(users)\#(extra.isEmpty ? "" : "," + extra)}"#)
    }

    /// Opens Room 0's Settings tab once the card titled `title` shows.
    static func openSettings(of open: OpenWindow, until title: String) async throws -> RoomSettingsTabController {
        // The scene answers the directory listing the Settings tab reads, as a server does.
        open.scene.transport.answer(.get, "/_matrix/client/v3/directory/list/room/!room0:fabric.test", status: 200, body: #"{"visibility":"private"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.openConversationDetails(tab: .settings)
        await open.scene.settle {
            guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
                return false
            }
            return Self.card(title, in: tab) != nil
        }
        let tab = try #require(window.details.sheet?.settings as? RoomSettingsTabController, "the details have no Settings tab")
        window.details.sheetWindow?.layoutIfNeeded()
        return tab
    }

    /// The card titled `title` in `tab`'s window cards.
    static func card(_ title: String, in tab: RoomSettingsTabController) -> SettingsCardView? {
        tab.appendix.flatMap { [$0] + descendants(of: $0) }.compactMap { $0 as? SettingsCardView }.first { $0.accessibilityLabel() == title }
    }

    /// The button of `card` titled `title`.
    static func button(_ title: String, in card: SettingsCardView) -> NSButton? {
        descendants(of: card).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == title || $0.title == title }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// The words of the labels under `view`.
    static func words(in view: NSView) -> [String] {
        descendants(of: view).compactMap { ($0 as? NSTextField)?.stringValue }
    }

    /// The shared-document edits the account recorded.
    static func edits(_ open: OpenWindow) async throws -> [SharedDocumentEdit] {
        try await open.recordedPayloads(of: SharedDocumentEditKind<UserDocuments>.self).map(\.edit.edit)
    }

    /// An admin of a room without an ACL reads "No servers are blocked.", the card not repeating its section's heading
    /// (N28L-28); Block a Server… with the account's own server
    /// says that it would remove the account's own server and asks and records nothing; with evil.example it asks
    /// "Block evil.example?" and records the guarded edit.
    @Test func blockingAServerAsksFirstAndTheOwnServerIsRefusedBeforeAnything() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]])
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let card = try #require(Self.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let words = Self.words(in: card)
        open.scene.prompts.textAnswer = "fabric.test"

        // Act
        Self.button(L10n.roomAdminBlockServer(), in: card)?.performClick(nil)
        await open.commandsSettled()
        let saidOwn = open.scene.prompts.informations
        let askedOwn = open.scene.prompts.confirmations.count
        let afterOwn = try await Self.edits(open)
        let again = try #require(Self.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        open.scene.prompts.textAnswer = "evil.example"
        Self.button(L10n.roomAdminBlockServer(), in: again)?.performClick(nil)
        await open.scene.settle(untilAsync: { (try? await Self.edits(open))?.isEmpty == false })
        let edits = try await Self.edits(open)
        let asked = open.scene.prompts.confirmations.map(\.message)
        await open.close()

        // Assert
        #expect(words.contains(L10n.roomAdminNoServersBlocked()), "\(words)")
        #expect(!words.contains(L10n.roomAdminBlockedServersTitle()), "the card repeats its heading: \(words)")
        #expect(saidOwn == [L10n.roomAdminOwnServerShutOut()])
        #expect(askedOwn == 0)
        #expect(afterOwn.isEmpty)
        #expect(asked == [L10n.roomAdminBlockQuestion(server: "evil.example")])
        #expect(edits == [.serverACL(open.rooms[0], .add(.deny, try ACLPattern("evil.example")), ServerACLGuard(keeping: try ServerName("fabric.test")))])
    }

    /// A received ACL whose `allow` is empty lists its blocked server and reads "No servers" with the line that the
    /// conversation can't be used; an admin is offered Unblock.
    @Test func anACLThatLetsNoServerInSaysSo() async throws {
        // Arrange
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":[],"deny":["bad.example"],"allow_ip_literals":false}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#), acl]])

        // Act
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let card = try #require(Self.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let words = Self.words(in: card)
        let unblock = Self.button(L10n.roomAdminUnblock(), in: card)
        let box = Self.descendants(of: card).compactMap { $0 as? DetailsCheckbox }.first
        await open.close()

        // Assert
        #expect(words.contains("bad.example"), "\(words)")
        #expect(words.contains(L10n.roomAdminNoServers()) && words.contains(L10n.roomAdminAllowsNoServer()), "\(words)")
        #expect(unblock != nil)
        #expect(box?.isOn == false)
    }

    /// A member below the ACL's level (who may change the topic, so the tab shows) reads the card with no Block, no
    /// Unblock and a disabled IP switch, and the card's read-only line.
    @Test func belowTheACLLevelTheCardIsReadOnly() async throws {
        // Arrange
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":["*"],"deny":["bad.example"]}"#)
        let open = try await OpenWindow.launch(
            rooms: 1, messages: 1,
            state: [0: [Self.levels(#"{"@me:fabric.test":50}"#, extra: #""state_default":50,"events":{"m.room.server_acl":100}"#), acl]])

        // Act
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let card = try #require(Self.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let words = Self.words(in: card)
        let block = Self.button(L10n.roomAdminBlockServer(), in: card)
        let unblock = Self.button(L10n.roomAdminUnblock(), in: card)
        let box = Self.descendants(of: card).compactMap { $0 as? DetailsCheckbox }.first
        await open.close()

        // Assert
        #expect(words.contains("bad.example"))
        #expect(words.contains(FormsCopy.onlyAdmins), "\(words)")
        #expect(block == nil && unblock == nil)
        #expect(box?.isEnabled == false)
    }

    /// The IP switch refuses a click that only brings Fabric forward; a click turns IP literals off at once.
    @Test func theIPSwitchRefusesTheFirstClickAndQueuesAtOnce() async throws {
        // Arrange
        let acl = SceneState(type: "m.room.server_acl", content: #"{"allow":["*"],"deny":[]}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#), acl]])
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let card = try #require(Self.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let box = try #require(Self.descendants(of: card).compactMap { $0 as? DetailsCheckbox }.first)

        // Act
        let firstClick = (box as NSView).acceptsFirstMouse(for: nil)
        box.performClick(nil)
        await open.scene.settle(untilAsync: { (try? await Self.edits(open))?.isEmpty == false })
        let edits = try await Self.edits(open)
        let asked = open.scene.prompts.confirmations.count
        await open.close()

        // Assert
        #expect(!firstClick, "the IP switch acted on a click that only brings Fabric forward")
        #expect(edits == [.serverACL(open.rooms[0], .setAllowIPLiterals(false), ServerACLGuard(keeping: try ServerName("fabric.test")))])
        #expect(asked == 0)
    }

    /// On a server that advertises v1.18, an admin's Set… opens the Set Policy Server sheet. A server none of whose users
    /// has joined reads "Someone from nobody.example needs to join…", offers no Use Server and reads nothing; a joined
    /// server whose well-known fails reads "other.example doesn't offer a policy server." with no Use Server; one that
    /// publishes a key shows it with what it will do and Use Server, which refuses a click that only brings Fabric forward
    /// and records `m.room.policy` with that server and key.
    @Test func setPolicyServerIsOneSheetThatChecksTheNameTyped() async throws {
        // Arrange
        let bot = try UserId("@bot:policy.example")
        let other = try UserId("@bot:other.example")
        let joined = [bot, other].map { SceneState(type: "m.room.member", content: #"{"membership":"join"}"#, sender: $0, stateKey: $0.rawValue) }
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)] + joined]) { scene, account in
            try await scene.recordFacts(versions: ["v1.18"], capabilities: #"{"capabilities":{}}"#, of: account.key)
            scene.transport.answerOnce(.get, "/.well-known/matrix/policy_server", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)
            scene.transport.answer(.get, "/.well-known/matrix/policy_server", status: 200, body: #"{"public_keys":{"ed25519":"KEY"}}"#)
        }
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminPolicyTitle())
        let card = try #require(Self.card(L10n.roomAdminPolicyTitle(), in: tab))
        let cardWords = Self.words(in: card)

        // Act
        Self.button(L10n.roomAdminPolicySet(), in: card)?.performClick(nil)
        let sheet = try #require(open.window.details.policySheet, "Set… opened no sheet")
        let sheetWords = Self.words(in: sheet.view)
        sheet.type("nobody.example")
        await sheet.checked()
        let needsMember = (sheet.resultWords, sheet.offersUse, open.scene.transport.requests(.get, "/.well-known/matrix/policy_server").count)
        sheet.type("other.example")
        let checking = sheet.resultWords
        await sheet.checked()
        let notOffered = (sheet.resultWords, sheet.offersUse)
        sheet.type("policy.example")
        await open.scene.settle { sheet.offersUse }
        let offered = sheet.resultWords
        let use = Self.descendants(of: sheet.view).compactMap { $0 as? FormButton }.first { $0.title == L10n.roomAdminPolicyUse() }
        let useFirstClick = (use as NSView?)?.acceptsFirstMouse(for: nil)
        sheet.pressUse()
        await open.scene.settle(untilAsync: { (try? await open.recordedPayloads(of: SetStateKind.self))?.isEmpty == false })
        let commands = try await open.recordedPayloads(of: SetStateKind.self).map(\.command)
        await open.close()

        // Assert
        #expect(!cardWords.contains { $0.caseInsensitiveCompare(L10n.roomAdminPolicyTitle()) == .orderedSame }, "the card names its heading again: \(cardWords)")
        #expect(sheetWords.contains("Server name") && !sheetWords.contains(L10n.roomAdminPolicyRow()), "the field's label (N28L-35): \(sheetWords)")
        #expect(needsMember.0 == [L10n.roomAdminPolicyNeedsMember(server: "nobody.example")], "\(needsMember.0)")
        #expect(!needsMember.1)
        #expect(needsMember.2 == 0, "a well-known was read for a server with no joined user")
        #expect(checking == [L10n.roomAdminPolicyChecking(server: "other.example")], "\(checking)")
        #expect(notOffered.0 == [L10n.roomAdminPolicyNotOffered(server: "other.example")], "\(notOffered.0)")
        #expect(!notOffered.1)
        #expect(offered == ["KEY", L10n.roomAdminPolicyWillCheck(server: "policy.example")], "\(offered)")
        #expect(useFirstClick == false)
        #expect(commands.map(\.eventType.rawValue) == ["m.room.policy"])
        #expect(commands.map(\.content) == [["via": "policy.example", "public_keys": ["ed25519": "KEY"]]])
    }

    /// The sheet waits for someone from the typed server to join: when the bot of policy.example joins while it shows, the
    /// sheet reads the key and offers Use Server, without the name typed again. The first answer is read once the scene is
    /// at rest: the room's member list arriving after the first check asks again, and showed "Checking…" for a moment on
    /// a loaded Mac (UNSTABLE 09:50).
    @Test func theSheetReadsTheKeyOnceSomeoneFromTheServerJoins() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#)]]) { scene, account in
            try await scene.recordFacts(versions: ["v1.18"], capabilities: #"{"capabilities":{}}"#, of: account.key)
            scene.transport.answer(.get, "/.well-known/matrix/policy_server", status: 200, body: #"{"public_keys":{"ed25519":"KEY"}}"#)
        }
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminPolicyTitle())
        let card = try #require(Self.card(L10n.roomAdminPolicyTitle(), in: tab))
        Self.button(L10n.roomAdminPolicySet(), in: card)?.performClick(nil)
        let sheet = try #require(open.window.details.policySheet, "Set… opened no sheet")
        sheet.type("policy.example")
        await open.scene.settle {
            if case .needsMember = sheet.found { true } else { false }
        }
        let before = sheet.resultWords

        // Act
        let join = #"{"type":"m.room.member","state_key":"@bot:policy.example","sender":"@bot:policy.example","event_id":"$botjoin:policy.example","origin_server_ts":1700000400000,"content":{"membership":"join"}}"#
        open.scene.transport.answerOnce(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-policy-join","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(join)],"limited":false}}}}}"#)
        await open.scene.settle { sheet.offersUse }
        let after = sheet.resultWords
        let name = sheet.name
        await open.close()

        // Assert
        #expect(before == [L10n.roomAdminPolicyNeedsMember(server: "policy.example")], "\(before)")
        #expect(after == ["KEY", L10n.roomAdminPolicyWillCheck(server: "policy.example")], "\(after)")
        #expect(name == "policy.example")
    }

    /// Unblock lifts a block at once, asking nothing, and refuses a click that only brings Fabric forward: the row stays,
    /// saying Unblocking… with no Unblock, and the card never claims no server is blocked while the write waits (C-207);
    /// the guarded removal queues; the server refuses it (403 `M_FORBIDDEN`), which the window says, and the row's
    /// Unblock comes back.
    @Test func unblockingWritesAtOnceAndARefusalBringsTheRowBack() async throws {
        // Arrange
        let content = #"{"allow":["*"],"deny":["bad.example"]}"#
        let acl = SceneState(type: "m.room.server_acl", content: content)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#), acl]]) { scene, _ in
            scene.transport.answer(.get, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.server_acl", status: 200, body: content)
            scene.transport.answer(
                .put, pathPrefix: "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.server_acl", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        }
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminBlockedServersTitle())
        let card = try #require(Self.card(L10n.roomAdminBlockedServersTitle(), in: tab))
        let unblock = try #require(Self.button(L10n.roomAdminUnblock(), in: card))

        // Act
        let firstClick = unblock.acceptsFirstMouse(for: nil)
        unblock.performClick(nil)
        let leftAtOnce = open.window.details.unblocking.contains("bad.example")
        let waiting = Self.card(L10n.roomAdminBlockedServersTitle(), in: tab).map { Self.words(in: $0) } ?? []
        await open.scene.settle(untilAsync: { (try? await Self.edits(open))?.isEmpty == false })
        let edits = try await Self.edits(open)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        await open.commandsSettled()
        let said = open.scene.prompts.informations
        let words = Self.card(L10n.roomAdminBlockedServersTitle(), in: tab).map { Self.words(in: $0) } ?? []
        let asked = open.scene.prompts.confirmations.count
        await open.close()

        // Assert
        #expect(!firstClick, "Unblock acted on a click that only brings Fabric forward")
        #expect(leftAtOnce, "the unblock did not start at once")
        #expect(waiting.contains("bad.example") && waiting.contains(FormsCopy.unblockPending), "\(waiting)")
        #expect(!waiting.contains(L10n.roomAdminNoServersBlocked()), "\(waiting)")
        #expect(asked == 0, "Unblock asked a question")
        #expect(edits == [.serverACL(open.rooms[0], .remove(.deny, try ACLPattern("bad.example")), ServerACLGuard(keeping: try ServerName("fabric.test")))])
        #expect(said == [RoomAdminCopy.failure(.connection(.refused(.forbidden)))], "\(said)")
        #expect(words.contains("bad.example") && !words.contains(FormsCopy.unblockPending), "the refused unblock's row did not come back: \(words)")
    }

    /// On a server that advertises less than v1.18, a policy server the room names still shows, read-only, with the line
    /// that this server does not check with it, and no Set….
    @Test func aNamedPolicyServerShowsReadOnlyOnAnOlderServer() async throws {
        // Arrange
        let policy = SceneState(type: "m.room.policy", content: #"{"via":"policy.example","public_keys":{"ed25519":"KEY"}}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.levels(#"{"@me:fabric.test":100}"#), policy]]) { scene, account in
            try await scene.recordFacts(versions: ["v1.17"], capabilities: #"{"capabilities":{}}"#, of: account.key)
        }

        // Act
        let tab = try await Self.openSettings(of: open, until: L10n.roomAdminPolicyTitle())
        let card = try #require(Self.card(L10n.roomAdminPolicyTitle(), in: tab))
        let words = Self.words(in: card)
        let set = Self.button(L10n.roomAdminPolicySet(), in: card)
        await open.close()

        // Assert
        #expect(words.contains("policy.example"), "\(words)")
        #expect(words.contains(L10n.roomAdminPolicyNotChecked()), "\(words)")
        #expect(set == nil)
    }
}
