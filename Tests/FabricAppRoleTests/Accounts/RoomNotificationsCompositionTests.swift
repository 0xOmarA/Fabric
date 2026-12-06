import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// The per-room notification backend composed into the production window (`AccountSurface.notifications`; PN 1.12,
/// DESIGN 3.4 and 3.13, `push.md` room and override rules): for a room that has no push rule of its own, applying a
/// setting through the shown account's surface records the shared-document edit that the owner sends as the spec's
/// per-rule `PUT`, and the surface's read of the room, followed on the account's feed, shows the new state once the
/// server's rules come back through sync. Weaker oracle: the homeserver's answers are scripted as a spec-following server
/// sends them, each switching to the state after the write once the write's `PUT` starts.
///
/// No wait has a clock or a time limit: a test waits for the write's request on the wire (`firstWrite(under:)`), then
/// for the store's own copy of the server's rules at the account's commits (`untilStored`), and reads the state under
/// test once afterwards, so a wrong write or a wrong read fails at once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomNotificationsCompositionTests {
    /// The room, seeded without any push rule of its own.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of every `/sync` request.
    static let syncPath = "/_matrix/client/v3/sync"
    /// The path of the ruleset the shared-document edit reads before and after its write.
    static let rulesPath = "/_matrix/client/v3/pushrules/global/"
    /// The room's override rule.
    static let overridePath = "/_matrix/client/v3/pushrules/global/override/!room0:fabric.test"
    /// The room's room rule.
    static let roomRulePath = "/_matrix/client/v3/pushrules/global/room/!room0:fabric.test"

    /// The room has no rule: Hide Alerts while "Notify me when my name is mentioned" is off applies mute, which sends
    /// exactly one `PUT` of the room's override rule with no actions and an `event_match` condition on `room_id`, and
    /// no room rule; once the echo arrives the surface's read says the alerts are hidden.
    @Test func hidingAlertsOfARoomWithoutARuleWritesAnOverrideRule() async throws {
        // Arrange
        let mute = Self.muteRule
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(override: [mute]), put: Self.overridePath)
        }
        await open.waitUntilOwned()
        let before = try await open.session.surface.notifications.state(of: Self.room)

        // Act
        let notifications = open.session.surface.notifications
        let outcome = await open.scene.settled { await notifications.apply(.mute, to: Self.room) }
        let write = await open.scene.transport.firstWrite(under: Self.rulesPath)
        let after = try await Self.state(in: open, afterEchoOf: write, to: Self.overridePath, ruleset: Self.ruleset(override: [mute]))
        let puts = open.scene.transport.requests(.put, Self.overridePath)
        let roomRules = open.scene.transport.count(.put, Self.roomRulePath)
        await open.close()

        // Assert
        #expect(before.setting == .defaultSetting)
        #expect(!before.alertsHidden)
        #expect(outcome == .applied)
        #expect(write?.method == .put)
        #expect(write?.path == Self.overridePath)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(puts.first).body).root
        #expect(try body.decode(JSONValue.self, at: "actions") == [])
        let conditions = try body.member("conditions").elements()
        #expect(conditions.count == 1)
        #expect(try conditions.first?.decode(String.self, at: "kind") == "event_match")
        #expect(try conditions.first?.decode(String.self, at: "key") == "room_id")
        #expect(try conditions.first?.decode(String.self, at: "pattern") == Self.room.rawValue)
        #expect(roomRules == 0)
        #expect(after?.setting == .mute)
        #expect(after?.alertsHidden == true)
    }

    /// The room has no rule: mentions and keywords only (Hide Alerts while "Notify me when my name is mentioned" is on)
    /// sends one `PUT` of the room rule with no actions and no override; once the echo arrives the read says mentions
    /// and keywords with the alerts hidden.
    @Test func mentionsOnlyForARoomWithoutARuleWritesARoomRule() async throws {
        // Arrange
        let quiet = Self.roomRule(actions: "[]")
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(room: [quiet]), put: Self.roomRulePath)
        }
        await open.waitUntilOwned()

        // Act
        let notifications = open.session.surface.notifications
        let outcome = await open.scene.settled { await notifications.apply(.mentionsAndKeywords, to: Self.room) }
        let write = await open.scene.transport.firstWrite(under: Self.rulesPath)
        let after = try await Self.state(in: open, afterEchoOf: write, to: Self.roomRulePath, ruleset: Self.ruleset(room: [quiet]))
        let puts = open.scene.transport.requests(.put, Self.roomRulePath)
        let overrides = open.scene.transport.count(.put, Self.overridePath)
        await open.close()

        // Assert
        #expect(outcome == .applied)
        #expect(write?.method == .put)
        #expect(write?.path == Self.roomRulePath)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(puts.first).body).root
        #expect(try body.decode(JSONValue.self, at: "actions") == [])
        #expect(try body.decodeIfPresent(JSONValue.self, at: "conditions") == nil)
        #expect(overrides == 0)
        #expect(after?.setting == .mentionsAndKeywords)
        #expect(after?.alertsHidden == true)
    }

    /// In a group room (three members) whose default is mentions-only (`.m.rule.message` and `.m.rule.encrypted`
    /// disabled) and that has no rule, the read offers Notify for Every Message by its default level; applying all
    /// messages sends one `PUT` of the room rule with `notify` and the default sound, and once the echo arrives the read
    /// says every message with the alerts shown.
    @Test func everyMessageInAMentionsOnlyRoomWritesANotifyingRoomRule() async throws {
        // Arrange
        let loud = Self.roomRule(actions: #"["notify",{"set_tweak":"sound","value":"default"}]"#)
        let quietDefaults = [Self.underride(".m.rule.message"), Self.underride(".m.rule.encrypted")]
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0]) { scene, _ in
            Self.script(
                scene.transport, before: Self.ruleset(underride: quietDefaults), after: Self.ruleset(room: [loud], underride: quietDefaults),
                put: Self.roomRulePath)
        }
        await open.waitUntilOwned()
        await Self.untilStored(Self.ruleset(underride: quietDefaults), in: open)
        let before = try await open.session.surface.notifications.state(of: Self.room)

        // Act
        let notifications = open.session.surface.notifications
        let outcome = await open.scene.settled { await notifications.apply(.allMessages, to: Self.room) }
        let write = await open.scene.transport.firstWrite(under: Self.rulesPath)
        let after = try await Self.state(
            in: open, afterEchoOf: write, to: Self.roomRulePath, ruleset: Self.ruleset(room: [loud], underride: quietDefaults))
        let puts = open.scene.transport.requests(.put, Self.roomRulePath)
        await open.close()

        // Assert
        #expect(before.setting == .defaultSetting)
        #expect(before.defaultLevel == .mentionsAndKeywordsOnly)
        #expect(outcome == .applied)
        #expect(write?.path == Self.roomRulePath)
        #expect(puts.count == 1)
        let body = try JSONDocument.parse(try #require(puts.first).body).root
        let actions = try body.member("actions").elements()
        #expect(try actions.first?.decode(String.self) == "notify")
        #expect(try actions.last?.decode(String.self, at: "set_tweak") == "sound")
        #expect(after?.setting == .allMessages)
        #expect(after?.alertsHidden == false)
        #expect(after?.defaultLevel == .mentionsAndKeywordsOnly)
    }

    /// The header's bell opens the notification level menu (3.7.2, 3.13.4), never Hide Alerts' toggle: pressed in the
    /// window, it routes to the menu, which reads the default level checked, Notify for all new posts over a
    /// mentions-only default or Mentions and keywords over an every-message one (C-423), and Hide alerts last, each with
    /// its subtitle. Choosing Hide alerts there writes the room's
    /// The bell's menu read while the chosen level is still being written says "Saving…" beside it, and read again once
    /// the server answered says it no more: the pending mark ends with the answer even when the menu was opened while it
    /// was pending (N28L-11).
    /// Mistake: the pending mark outliving the answer, so a menu opened during the write keeps reading "Saving…".
    @Test func theBellsSavingMarkEndsWithTheAnswer() async throws {
        // Arrange
        let mute = Self.muteRule
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(override: [mute]), put: Self.overridePath)
        }
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        await open.scene.settle { open.window.notificationLevelMenu() != nil }
        let menu = try #require(open.window.notificationLevelMenu())
        let hide = try #require(menu.items.firstIndex { $0.title == "Hide alerts" })
        let saving = { (menu: NSMenu?) in menu?.items.first { $0.title == "Hide alerts" }?.subtitle == "Saving…" }

        // Act
        menu.performActionForItem(at: hide)
        let whilePending = saving(open.window.notificationLevelMenu())
        let write = await open.scene.transport.firstWrite(under: Self.rulesPath)
        _ = try await Self.state(in: open, afterEchoOf: write, to: Self.overridePath, ruleset: Self.ruleset(override: [mute]))
        await open.scene.settle { open.window.header.content?.alerts == .hidden }
        await open.scene.settle { !saving(open.window.notificationLevelMenu()) }
        let afterAnswer = saving(open.window.notificationLevelMenu())
        await open.close()

        // Assert
        #expect(whilePending, "the menu read during the write says nothing of it")
        #expect(!afterAnswer, "the menu read after the answer still says Saving…")
    }

    /// override as the details sheet's menu does; once the echo arrives the bell shows `bell.slash` and its menu checks
    /// Hide alerts. The menu is read where the press routes it, without popping it.
    @Test func theBellOpensTheNotificationLevelMenuAndItsChoiceWritesTheRule() async throws {
        // Arrange
        let mute = Self.muteRule
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(override: [mute]), put: Self.overridePath)
        }
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        let before = try await open.session.surface.notifications.state(of: Self.room)
        let header = open.window.header
        await open.scene.settle { open.window.notificationLevelMenu() != nil }
        var shown: [NSMenu] = []
        header.presentMenu = { menu, _ in shown.append(menu) }

        // Act
        header.bell.performClick(nil)
        let menu = try #require(shown.first)
        let levels = menu.items.filter { $0.identifier == MenuCard.level }
        let titles = levels.map(\.title)
        let subtitles = levels.map(\.subtitle)
        let checked = menu.items.filter { $0.state == .on }.map(\.title)
        let hide = try #require(menu.items.firstIndex { $0.title == "Hide alerts" })
        menu.performActionForItem(at: hide)
        let write = await open.scene.transport.firstWrite(under: Self.rulesPath)
        let after = try await Self.state(in: open, afterEchoOf: write, to: Self.overridePath, ruleset: Self.ruleset(override: [mute]))
        await open.scene.settle { header.content?.alerts == .hidden }
        let bellAfter = header.content?.alerts
        let checkedAfter = open.window.notificationLevelMenu()?.items.filter { $0.state == .on }.map(\.title)
        let puts = open.scene.transport.requests(.put, Self.overridePath)
        await open.close()

        // Assert
        let defaultTitle = before.defaultLevel == .everyMessage ? "Use default (All new posts)" : "Use default (Mentions and keywords)"
        let expected = [defaultTitle, before.defaultLevel == .everyMessage ? "Mentions and keywords" : "Notify for all new posts", "Hide alerts"]
        #expect(titles == expected)
        #expect(subtitles.allSatisfy { !($0 ?? "").isEmpty })
        #expect(checked == [defaultTitle])
        #expect(header.bell.toolTip == "Edit notifications")
        #expect(write?.path == Self.overridePath)
        #expect(puts.count == 1)
        #expect(after?.alertsHidden == true)
        #expect(bellAfter == .hidden)
        #expect(checkedAfter == ["Hide alerts"])
    }

    /// A room row's menu reads as Slack's channel menu: Room details, Copy, Star room first, then its notification section,
    /// whose Hide Alerts the room's levels replace once read, with More options under them, and Leave room last; Hide
    /// alerts chosen there writes the room's mute rule as the bell's does.
    @Test func aRoomRowsMenuShowsTheRoomsLevelsAndItsChoiceWritesTheRule() async throws {
        // Arrange
        let mute = Self.muteRule
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            Self.script(scene.transport, before: Self.ruleset(), after: Self.ruleset(override: [mute]), put: Self.overridePath)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle { list.rows.contains { $0.item?.id == Self.room } }
        let entry = try #require(list.rows.first { $0.item?.id == Self.room })

        // Act
        let menu = try #require(list.rowMenu(entry))
        let before = menu.items.map(\.title)
        await open.scene.settle { menu.items.contains { $0.identifier == MenuCard.level } }
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        let heading = try #require(menu.items.firstIndex { $0.identifier == MenuCard.heading })
        let levels = menu.items.filter { $0.identifier == MenuCard.level }.map(\.title)
        let more = menu.items.first { $0.title == L10n.headerNotifyMoreOptions() }?.submenu?.items.map(\.title)
        let hide = try #require(menu.items.firstIndex { $0.identifier == MenuCard.level && $0.title == "Hide alerts" })
        menu.performActionForItem(at: hide)
        let write = await open.scene.transport.firstWrite(under: Self.rulesPath)
        let after = try await Self.state(in: open, afterEchoOf: write, to: Self.overridePath, ruleset: Self.ruleset(override: [mute]))
        await open.close()

        // Assert
        #expect(Array(titles.prefix(3)) == ["Room details", "Copy", "Star room"])
        #expect(before.contains(L10n.cardHideAlerts()))
        #expect(menu.items[heading].title == L10n.headerNotifyHeading())
        #expect(Array(titles.drop { $0 != L10n.headerNotifyHeading() }.dropFirst().prefix(levels.count)) == levels)
        #expect(levels.count == 3 && levels.last == "Hide alerts")
        #expect(titles.filter { $0 == L10n.cardHideAlerts() }.count == 1)
        #expect(more == ["Edit default preferences", "Move to low priority"])
        #expect(titles.last == "Leave room")
        #expect(after?.alertsHidden == true)
    }

    /// The server refuses Hide alerts chosen from the bell (403): nothing was saved, so once the refusal is in the
    /// bell, its menu and the sidebar row show the room's level as the server holds it (alerts shown), and the window
    /// says that the server refused the change, never that Fabric could not save on the Mac (V2N-24, C-391: the bell
    /// and the row stayed muted and the alert said only "Fabric could not save this on your Mac.").
    @Test func aRefusedBellChoiceShowsTheServersLevelAndSaysTheServerRefused() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.sync("s1", global: Self.ruleset()))
            scene.transport.answer(.get, Self.rulesPath, status: 200, body: Self.ruleset())
            scene.transport.answer(.put, Self.overridePath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Not allowed"}"#)
        }
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        let header = open.window.header
        await open.scene.settle { open.window.notificationLevelMenu() != nil }
        var shown: [NSMenu] = []
        header.presentMenu = { menu, _ in shown.append(menu) }
        let said = open.scene.prompts.informations.count

        // Act
        header.bell.performClick(nil)
        let menu = try #require(shown.first)
        let hide = try #require(menu.items.firstIndex { $0.title == "Hide alerts" })
        menu.performActionForItem(at: hide)
        await open.scene.settle { open.scene.prompts.informations.count > said }
        _ = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) { states in
            !states.contains { Self.liveIntentStates.contains($0) }
        }
        await open.scene.settled {}
        let informed = Array(open.scene.prompts.informations.dropFirst(said))
        let bell = header.content?.alerts
        let checked = open.window.notificationLevelMenu()?.items.filter { $0.state == .on }.map(\.title)
        let state = try await open.session.surface.notifications.state(of: Self.room)
        let row = open.session.list.displayed.first { $0.id == Self.room }
        await open.close()

        // Assert
        #expect(open.scene.transport.count(.put, Self.overridePath) >= 1)
        #expect(!state.alertsHidden)
        #expect(bell != .hidden, "\(String(describing: bell))")
        #expect(checked?.contains("Hide alerts") == false, "\(String(describing: checked))")
        #expect(row?.alerts == .shown, "\(String(describing: row?.alerts))")
        #expect(informed.count == 1, "\(informed)")
        #expect(informed.allSatisfy { $0.contains("server") && $0.contains("notification") && !$0.contains("on your Mac") }, "\(informed)")
    }

    /// While the server holds a choice from the bell's menu, the menu opened again checks the choice and says under it
    /// that it is being saved, so the first press shows it registered (C-392: the check stayed on Use default, with no
    /// mark of the press).
    @Test func aBellChoiceTheServerHoldsShowsCheckedAndSaving() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.sync("s1", global: Self.ruleset()))
            scene.transport.answer(.get, Self.rulesPath, status: 200, body: Self.ruleset())
            scene.transport.hold(.put, Self.overridePath)
        }
        await open.waitUntilOwned()
        await open.openRoom(Self.room)
        let header = open.window.header
        await open.scene.settle { open.window.notificationLevelMenu() != nil }
        var shown: [NSMenu] = []
        header.presentMenu = { menu, _ in shown.append(menu) }

        // Act
        header.bell.performClick(nil)
        let menu = try #require(shown.first)
        let hide = try #require(menu.items.firstIndex { $0.title == "Hide alerts" })
        menu.performActionForItem(at: hide)
        await open.scene.transport.waitForRequests(1, .put, prefix: Self.overridePath)
        await open.scene.settle { true }
        let again = open.window.notificationLevelMenu()
        let checked = again?.items.filter { $0.state == .on }.map { [$0.title, $0.subtitle ?? ""] }
        await open.close()

        // Assert
        #expect(checked == [["Hide alerts", "Saving…"]], "\(String(describing: checked))")
    }

    /// Scripts the server before and after the write `PUT put`: `/sync` and the ruleset answer `before` until the
    /// write's request starts, then `after`, and the write itself succeeds.
    static func script(_ transport: CountingTransport, before: String, after: String, put: String) {
        transport.answer(.get, syncPath, status: 200, body: sync("s1", global: before))
        transport.answer(.get, rulesPath, status: 200, body: before)
        transport.answer(.put, put, status: 200, body: "{}")
        transport.answer(.get, rulesPath, status: 200, body: after, onceStarted: .put, put)
        transport.answer(.get, syncPath, status: 200, body: sync("s2", global: after), onceStarted: .put, put)
    }

    /// The room's state read once after the server's rules `ruleset` reached the store and no shared-document edit row
    /// is still at work (a succeeded edit deletes its row; the echo comes only after the write started, so the edit
    /// existed by then), when `write` is the expected write to `path`; `nil` without waiting when the write went
    /// elsewhere or none was seen, so a wrong write fails at once. After it the count of writes is final.
    static func state(in open: OpenWindow, afterEchoOf write: StartedWrite?, to path: String, ruleset: String) async throws -> RoomNotificationState? {
        guard write?.path == path else {
            return nil
        }
        await untilStored(ruleset, in: open)
        _ = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed) { states in
            !states.contains { liveIntentStates.contains($0) }
        }
        return try await open.session.surface.notifications.state(of: room)
    }

    /// The intent states of a row still at work: pending or awaiting its observation.
    static let liveIntentStates = Set([IntentState.pending, .awaitingObservation].map(\.rawValue))

    /// Returns once the store's own copy of `m.push_rules` holds the global ruleset `ruleset`, reading it now and at every
    /// commit of the account's feed (`CommitWait`). It reads the synced document directly, not the state under test, so
    /// the wait ends with what sync delivered and a wrong read is a failed expectation rather than a wait that never ends.
    static func untilStored(_ ruleset: String, in open: OpenWindow) async {
        let readers = open.session.surface.readers
        let expected: JSONValue? = try? JSONDocument.parse(Array(#"{"global":\#(ruleset)}"#.utf8)).root.value()
        _ = await open.scene.committed(feed: open.session.surface.feed) { () async -> Bool? in
            let stored = try? await readers.read { snapshot throws(StoreFailure) in try snapshot.query(StoredPushRulesProbe.content, NoBindings()).first }.value
            let value: JSONValue? = stored.flatMap { $0 }.flatMap { try? JSONDocument.parse($0).root.value() }
            return value != nil && value == expected ? true : nil
        }
    }

    /// A `/sync` answer with next batch `next` whose global account data holds `m.push_rules` with the ruleset `global`.
    static func sync(_ next: String, global: String) -> String {
        #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"m.push_rules","content":{"global":\#(global)}}]}}"#
    }

    /// A global ruleset of the given rules per kind (JSON texts).
    static func ruleset(override: [String] = [], content: [String] = [], room: [String] = [], underride: [String] = []) -> String {
        #"{"override":[\#(override.joined(separator: ","))],"content":[\#(content.joined(separator: ","))],"room":[\#(room.joined(separator: ","))],"sender":[],"underride":[\#(underride.joined(separator: ","))]}"#
    }

    /// The room's mute override as the server holds it after the write.
    static let muteRule =
        #"{"rule_id":"!room0:fabric.test","default":false,"enabled":true,"conditions":[{"kind":"event_match","key":"room_id","pattern":"!room0:fabric.test"}],"actions":[]}"#

    /// The room's room rule with `actions` (a JSON array text).
    static func roomRule(actions: String) -> String {
        #"{"rule_id":"!room0:fabric.test","default":false,"enabled":true,"actions":\#(actions)}"#
    }

    /// The disabled predefined underride `id`.
    static func underride(_ id: String) -> String {
        #"{"rule_id":"\#(id)","default":true,"enabled":false,"conditions":[],"actions":["notify"]}"#
    }
}

/// The content of the global `m.push_rules` document the store holds from sync, read straight from DC's table.
enum StoredPushRulesProbe: StoreQuery {
    /// The one document.
    case content

    /// No parameters.
    typealias Bindings = NoBindings
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = 'm.push_rules'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
