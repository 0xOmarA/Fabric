import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The activity line choices composed into the production window (DESIGN 3.8.8.4 to 3.8.8.6): Settings › Messages &
/// media's section and a conversation's Activity row and sheet write the account's `app.fabric.activity_lines` through
/// the shared-document edit, show the choice at once, keep it while the server does not answer, put it back and say so
/// when the server refuses it, and carry this Mac's old Show Joins and Leaves switches over once. Weaker oracle: the
/// homeserver's account data is the scripted wire's (`keepAccountData`), which stores a `PUT` and answers a `GET` with it,
/// as a spec-following server does.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityLinesCompositionTests {
    /// Every account-data path of the account.
    nonisolated static let accountData = "/_matrix/client/v3/user/@me:fabric.test/"
    /// The global document's path.
    nonisolated static let globalPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/app.fabric.activity_lines"
    /// The path of every `/sync` request.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"

    /// The path of `room`'s document.
    nonisolated static func roomPath(_ room: RoomId) -> String {
        "/_matrix/client/v3/user/@me:fabric.test/rooms/\(room.rawValue)/account_data/app.fabric.activity_lines"
    }

    /// Hiding joins in Settings checks the box off at once, sends one `PUT` of the global document with the kind hidden,
    /// keeps it off after the server took it and before sync brought the server's copy back, and keeps it off once sync
    /// stores that copy.
    @Test func settingsChoiceShowsAtOnceIsSentAndStaysThroughSyncsCopy() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.parts.activityLinesOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.keepAccountData(.write, pathPrefix: Self.accountData)
        }
        await open.waitUntilOwned()
        let section = try await Self.section(of: open)
        let backend = open.session.surface.activityLines
        open.scene.transport.hold(.get, Self.syncPath)

        // Act
        section.perform(.set(.joinsAndLeaves, .hide))
        let atOnce = Self.hidden(in: section)
        let write = await open.scene.transport.firstWrite(under: Self.globalPath)
        await open.scene.transport.waitForRequests(2, .get, prefix: Self.globalPath)
        await open.scene.settle(untilAsync: { (try? await open.scene.intentKinds(of: open.account.key).contains { $0.hasPrefix("sync.sharedDocumentEdit") }) == false })
        let afterTheServer = Self.hidden(in: section)
        let storedBeforeSync = try await backend.settingsWithStoredCommit().stored
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: Self.sync("s9", content: #"{"v":1,"kinds":{"joins_and_leaves":"hide"}}"#))
        await open.scene.settle(untilAsync: { (try? await backend.settingsWithStoredCommit().stored) != nil })
        let afterSync = Self.hidden(in: section)
        let puts = open.scene.transport.requests(.put, Self.globalPath).count
        await open.close()

        // Assert
        #expect(atOnce == [.joinsAndLeaves])
        #expect(try Self.kinds(of: write) == ["joins_and_leaves": "hide"])
        #expect(afterTheServer == [.joinsAndLeaves])
        #expect(storedBeforeSync == nil)
        #expect(afterSync == [.joinsAndLeaves])
        #expect(puts == 1)
    }

    /// A choice the server refuses goes back: the checkbox shows what the account holds again, the line under it says so,
    /// and Try Again sends the same choice once more.
    @Test func refusedSettingsChoiceGoesBackAndSaysSo() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.parts.activityLinesOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.answer(.put, Self.globalPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        }
        await open.waitUntilOwned()
        let section = try await Self.section(of: open)

        // Act
        section.perform(.set(.pins, .hide))
        let atOnce = Self.hidden(in: section)
        await open.scene.settle { Self.refused(in: section) == .pins && Self.hidden(in: section).isEmpty }
        let afterRefusal = Self.hidden(in: section)
        section.perform(.retry(.pins))
        await open.scene.transport.waitForRequests(2, .put, prefix: Self.globalPath)
        await open.close()

        // Assert
        #expect(atOnce == [.pins])
        #expect(afterRefusal == [])
    }

    /// While the server does not answer, the choice applies on this Mac and stays, with no failure said; the edit goes
    /// out once the server answers.
    @Test func choiceAppliesAtOnceWhileTheServerDoesNotAnswer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.parts.activityLinesOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.hold(.put, Self.globalPath)
        }
        await open.waitUntilOwned()
        let section = try await Self.section(of: open)

        // Act
        section.perform(.set(.deletedMessages, .hide))
        await open.scene.transport.waitForRequests(1, .put, prefix: Self.globalPath)
        await open.scene.settle { true }
        let waiting = Self.hidden(in: section)
        let refusedWhileWaiting = Self.refused(in: section)
        let stored = try await open.session.surface.activityLines.settings()
        await open.close()

        // Assert
        #expect(waiting == [.deletedMessages])
        #expect(refusedWhileWaiting == nil)
        #expect(stored.hidden == [.deletedMessages])
    }

    /// A guest's account has no account data: Settings shows the guest line, the details show no Activity row, and the
    /// backend refuses before anything is recorded.
    @Test func guestGetsNoActivityChoices() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, _ in scene.parts.activityLinesOffered = true }

        // Act
        let section = try await Self.section(of: open, untilRead: false)
        await open.scene.settle { section.facts == .guest }
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let rows = open.window.details.sheet?.content.about.flatMap(\.rows) ?? []
        let write = await open.session.surface.activityLines.set(.pins, to: .hide, capabilities: open.session.capabilities.current)
        await open.close()

        // Assert
        #expect(section.facts == .guest)
        #expect(!rows.contains { Self.isActivityRow($0) })
        #expect(write == .refused(.needsFullAccount))
    }

    /// The details' Activity row opens the sheet; Save Changes records the conversation's choices as one edit of its room
    /// document and closes the sheet, and the row then says the conversation is set for itself. A change of Settings
    /// made while the sheet is open renames its "Same as Settings" item at once, keeping the person's change. Both writes
    /// are held at the server, so what shows is this Mac's own record of them (the pending echo), before any answer.
    @Test func activitySheetSavesTheConversationsChoicesAndFollowsSettings() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.parts.activityLinesOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.hold(.put, Self.globalPath)
            scene.transport.hold(.put, Self.roomPath(try RoomId("!room0:fabric.test")))
        }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.show(room)
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(open.window.details.sheet)
        let rowBefore = Self.activityValue(in: sheet.content.about)

        // Act
        sheet.handle(.activityLines)
        let model = try #require(Self.activityModel(in: open.window))
        model.choose(.alwaysHide, for: .profileChanges)
        _ = await open.session.surface.activityLines.set(.joinsAndLeaves, to: .hide, capabilities: .member)
        await open.scene.settle { model.choices.setting(of: .joinsAndLeaves) == .hide }
        let renamed = ActivityLineCopy.choice(.sameAsSettings, settings: model.choices.setting(of: .joinsAndLeaves))
        let kept = model.choice(of: .profileChanges)
        model.saveChanges()
        let write = await open.scene.transport.firstWrite(under: Self.roomPath(room))
        await open.scene.settle { Self.activityModel(in: open.window) == nil }
        await open.scene.settle { Self.activityValue(in: open.window.details.sheet?.content.about ?? []) == L10n.detailsActivitySetHere() }
        await open.close()

        // Assert
        #expect(rowBefore == L10n.detailsActivitySameAsSettings())
        #expect(renamed == L10n.activityChoiceSameHidden())
        #expect(kept == .alwaysHide)
        #expect(try Self.kinds(of: write) == ["profile_changes": "always_hide"])
    }

    /// The old per-Mac switch is carried over once per account and in both directions: a conversation whose switch was
    /// off gets Always Hide for exactly joins and leaves and name and picture changes; one whose switch was on gets
    /// nothing; a second run records nothing; and setting both kinds back to Same as Settings (Reset to Settings in that
    /// conversation's sheet) undoes it. The conversation's write is held at the server, so the reads show this Mac's own
    /// record of the edits in their order.
    @Test func oldSwitchIsCarriedOnceAndOnlyWhereItWasOff() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, _ in
            scene.parts.activityLinesOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.keepAccountData(.write, pathPrefix: Self.accountData)
            scene.transport.hold(.put, Self.roomPath(try RoomId("!room0:fabric.test")))
        }
        await open.waitUntilOwned()
        let (off, on) = (open.rooms[0], open.rooms[1])
        let switches = ConversationPreferences.memory()
        switches.set(.joinsAndLeaves, of: off, account: open.account.key, to: false)
        switches.set(.joinsAndLeaves, of: on, account: open.account.key, to: true)
        let backend = open.session.surface.activityLines

        // Act
        let first = await open.scene.settled {
            await ActivityLinesCarryOver.run(for: open.account.key, switches: switches, backend: backend, capabilities: .member)
        }
        let write = await open.scene.transport.firstWrite(under: Self.roomPath(off))
        let second = await open.scene.settled {
            await ActivityLinesCarryOver.run(for: open.account.key, switches: switches, backend: backend, capabilities: .member)
        }
        await open.scene.settle(untilAsync: { (try? await backend.conversation(off).conversation.overrides.isEmpty) == false })
        let carried = try await backend.conversation(off)
        let undo = await backend.set([.joinsAndLeaves: ActivityLineOverride?.none, .profileChanges: ActivityLineOverride?.none], in: off, capabilities: .member)
        await open.scene.settle(untilAsync: { (try? await backend.conversation(off).conversation.overrides.isEmpty) == true })
        let undone = try await backend.conversation(off)
        let untouched = open.scene.transport.requests(.put, Self.roomPath(on)).count
        await open.close()

        // Assert
        #expect(first == .carried(rooms: [off]))
        #expect(try Self.kinds(of: write) == ["joins_and_leaves": "always_hide", "profile_changes": "always_hide"])
        #expect(second == .alreadyCarried)
        #expect(carried.conversation.overrides == [.joinsAndLeaves: .alwaysHide, .profileChanges: .alwaysHide])
        if case .queued = undo {} else {
            Issue.record("the undo was not recorded: \(undo)")
        }
        #expect(undone.conversation.overrides.isEmpty)
        #expect(untouched == 0)
    }

    /// A `/sync` answer with next batch `next` whose global account data is the account's activity document `content`.
    nonisolated static func sync(_ next: String, content: String) -> String {
        #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"app.fabric.activity_lines","content":\#(content)}]}}"#
    }

    /// With the window's gate off (the default until the message list follows the choices), nothing of the feature is
    /// reachable: Messages & media draws no activity section, the details draw no Activity row, the sheet's command opens
    /// nothing, no menu item names it, and the old switch's carry-over writes nothing to the account's data.
    @Test func gateOffOffersNothingAndWritesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.keepAccountData(.write, pathPrefix: Self.accountData)
            scene.parts.conversations.set(.joinsAndLeaves, of: try RoomId("!room0:fabric.test"), account: account.key, to: false)
        }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.show(room)

        // Act
        open.window.openSettings(.messagesAndMedia)
        let controller = try #require(open.window.settings)
        _ = controller.panes.view(for: .messagesAndMedia)
        await open.scene.settle { true }
        let settingsWords = Self.accessibleWords(of: controller.window?.contentView)
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let rows = open.window.details.sheet?.content.about.flatMap(\.rows) ?? []
        open.window.details.sheet?.handle(.activityLines)
        let opened = Self.activityModel(in: open.window)
        let menuTitles = Self.menuTitles(NSApp.mainMenu)
        let carried = open.scene.parts.conversations.carriedActivityLines(of: open.account.key)
        let writes = open.scene.transport.paths(.put, prefix: Self.accountData).filter { $0.hasSuffix("app.fabric.activity_lines") }
        await open.close()

        // Assert
        #expect(!settingsWords.contains { $0.contains(L10n.settingsActivityTitle()) || $0.contains(L10n.settingsActivityJoins()) }, "\(settingsWords)")
        #expect(!rows.contains { Self.isActivityRow($0) })
        #expect(opened == nil)
        #expect(!menuTitles.contains { $0.contains(L10n.detailsActivity()) || $0.contains(L10n.activitySheetTitle()) })
        #expect(!carried)
        #expect(writes.isEmpty, "\(writes)")
    }

    /// Every accessibility label, title and value under `view`, as an assistive app reads the window.
    static func accessibleWords(of view: NSView?) -> [String] {
        guard let view else {
            return []
        }
        var words: [String] = []
        var pending: [Any] = [view]
        while let element = pending.popLast() {
            if let object = element as? any NSAccessibilityProtocol {
                for word in [object.accessibilityLabel(), object.accessibilityTitle(), object.accessibilityValue() as? String] {
                    if let word, !word.isEmpty {
                        words.append(word)
                    }
                }
                pending.append(contentsOf: object.accessibilityChildren() ?? [])
            }
            if let host = element as? NSView {
                pending.append(contentsOf: host.subviews)
            }
        }
        return words
    }

    /// Every item title of `menu` and its submenus.
    static func menuTitles(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).flatMap { [$0.title] + menuTitles($0.submenu) }
    }

    /// Settings' activity section of the open window's account, read.
    static func section(of open: OpenWindow, untilRead: Bool = true) async throws -> ActivityLinesSettingsModel {
        open.window.openSettings(.messagesAndMedia)
        let controller = try #require(open.window.settings)
        _ = controller.panes.view(for: .messagesAndMedia)
        let models = try #require(controller.panes.accountModels(open.account.key))
        let section = models.activityLines
        if untilRead {
            await open.scene.settle {
                if case .rows = section.facts { true } else { false }
            }
        }
        return section
    }

    /// The kinds the section shows hidden.
    static func hidden(in section: ActivityLinesSettingsModel) -> Set<ActivityLineKind> {
        guard case .rows(let settings, _) = section.facts else {
            return []
        }
        return settings.hidden
    }

    /// The kind whose last change the section says was refused.
    static func refused(in section: ActivityLinesSettingsModel) -> ActivityLineKind? {
        guard case .rows(_, let refused) = section.facts else {
            return nil
        }
        return refused
    }

    /// Whether `row` is the Activity row.
    static func isActivityRow(_ row: DetailsRow) -> Bool {
        if case .disclosure(let disclosure) = row, disclosure.command == .activityLines { true } else { false }
    }

    /// The Activity row's value among `cards`.
    static func activityValue(in cards: [DetailsCard]) -> String? {
        for row in cards.flatMap(\.rows) {
            if case .disclosure(let disclosure) = row, disclosure.command == .activityLines {
                return disclosure.value
            }
        }
        return nil
    }

    /// The Activity sheet's model, while it is the window's form.
    static func activityModel(in window: MainWindowController) -> ConversationActivityModel? {
        if case .activityLines(let model, _)? = window.form?.kind { model } else { nil }
    }

    /// The `kinds` object `write` sent, as text by key.
    static func kinds(of write: StartedWrite?) throws -> [String: String]? {
        guard let write, case .object(let object) = try JSONDocument.parse(write.seen.body).root.value(), case .object(let kinds)? = object["kinds"] else {
            return nil
        }
        var values: [String: String] = [:]
        for member in kinds.members {
            if case .string(let text) = member.value {
                values[member.key.rawValue] = text
            }
        }
        return values
    }
}
