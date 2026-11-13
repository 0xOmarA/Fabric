import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Jump to Date… through the app as it ships (DC 9.9): Bob's nio client sends messages into a room; Alice chooses the
/// day of his first message in Conversation › Jump to Date…'s calendar, the app asks tuwunel's `/timestamp_to_event`
/// forward from that day's start, and the transcript is focused on Bob's first message, the first sent on or after it.
///
/// Breakage (recorded 2026-11-12): the item's command unanswered, as it was before this test (the menu kept it disabled
/// and nothing asked for a day): the item validates disabled, no calendar is asked and the transcript stays at the end.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct JumpToDateCapabilityTests {
    /// Alice takes Jump to Date… and picks the day Bob's first message was sent: the item is enabled, the calendar ends
    /// today, the app asks tuwunel for the event at the day's start (in the transcript's calendar, which the calendar sheet is given), and the window is focused on
    /// Bob's first message and shows it, the jump landing on it.
    @Test func jumpToDateOpensTheTranscriptAtTheFirstMessageOfTheChosenDay() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "History", members: [alice])
            var sent: [EventId] = []
            for index in 0..<Self.messageCount {
                sent.append(try await bob.sendText("message \(index)", to: room))
            }
            let first = try #require(sent.first)
            let day = try await Self.sentDate(of: first, in: room, as: bob)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            let anchorBefore = window.timeline.model?.focus
            let mark = try await app.listener.logMark()
            let item = try #require(Self.menuItem(.jumpToDate, in: window.menuBar.menu))
            app.prompts.date = .chosen(day)

            // Act
            let enabled = window.router.validateMenuItem(item)
            await app.act { window.router.jumpToDate(item) }
            try await app.settle("the transcript at Bob's first message") {
                guard let model = window.timeline.model, case .landed(first) = model.dateJump else {
                    return false
                }
                return (try? app.shownMessages().contains { $0.event == first }) == true
            }

            // Assert
            let calendar = try #require(app.prompts.dateCalendars.first)
            let dayStart = Int64(calendar.startOfDay(for: day).timeIntervalSince1970 * 1_000)
            let asked = try await app.listener.log(since: mark).filter { $0.path.hasSuffix("/timestamp_to_event") }
            #expect(anchorBefore != .placed(first))
            #expect(asked.map(\.query) == [["ts": "\(dayStart)", "dir": "f"]])
            #expect(asked.map(\.status) == [200])
            #expect(enabled)
            #expect(app.prompts.dateLimits.count == 1)
            #expect(app.prompts.dateCalendars == [window.timeline.model?.formatter.calendar])
            #expect(window.timeline.model?.dateJump == .landed(first))
            #expect(window.timeline.model?.focus == .placed(first))
            #expect(try app.shownMessages().first { $0.event == first }?.text == "message 0")
        }
    }

    /// Bob's messages.
    static let messageCount = 3

    /// The moment tuwunel stamped `event` with, as Bob reads it.
    static func sentDate(of event: EventId, in room: RoomId, as reader: CapabilityCounterpart) async throws -> Date {
        let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/event/\(Self.escaped(event.rawValue))"
        let answer = try await reader.request(.get, path).requiring(path: path)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(answer.body.utf8)) as? [String: Any])
        let milliseconds = try #require(object["origin_server_ts"] as? Int64 ?? (object["origin_server_ts"] as? NSNumber)?.int64Value)
        return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    /// `text` escaped as one path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    /// The item of `action` in `menu` or its submenus, once each updated as it opens.
    static func menuItem(_ action: FabricMenuAction, in menu: NSMenu) -> NSMenuItem? {
        menu.delegate?.menuNeedsUpdate?(menu)
        for item in menu.items {
            if item.action == action.selector, !item.isHidden {
                return item
            }
            if let submenu = item.submenu, let found = menuItem(action, in: submenu) {
                return found
            }
        }
        return nil
    }
}
