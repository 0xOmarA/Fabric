import AppKit
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The part of `EveryUpdateKeepsRowsOnTheirRows` that needs real encryption: a key that comes late turns a row that
/// waits for it into the message, of another height, more than a screen above what shows, in the order that hurts
/// (the people around it take turns, so its neighbours stay as they were). Bob is a nio client whose key-delivery
/// commands keep his session's key from the Mac until the test lets it go.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EveryUpdateKeepsRowsOnTheirRowsWithKeys {
    /// A sentence: two of them make a message of several lines in the window.
    static let long =
        "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple and visible for everyone."

    /// The loaded row views of the shown transcript that are not on their row.
    static func misplaced(in timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("\(row): \(view.frame.minY) on \(rect.minY)")
            }
        }
        return found
    }

    /// The rows on screen with each one's offset from the viewport's top.
    static func places(_ timeline: TimelineViewController) -> [TimelineRowID: CGFloat] {
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        let range = timeline.table.rows(in: viewport)
        var places: [TimelineRowID: CGFloat] = [:]
        for index in range.lowerBound..<range.upperBound where timeline.displayed.indices.contains(index) {
            places[timeline.displayed[index].id] = timeline.table.rect(ofRow: index).minY - viewport.minY
        }
        return places
    }

    /// Bob's message reaches the Mac without its key and waits for it; Carol and Dave then take turns for more than a
    /// screen. Bob's device sends the key: the waiting row becomes his long message far above what shows, and every row
    /// view stays on its row and every row on screen where it was.
    /// When the scene rests before the newest message and the waiting late one show (N28L-30: once, on a loaded Mac, with
    /// only a long poll on the wire), the failure records what the window shows, the late row's state and the account's
    /// stream standing, so it says where the app waited.
    @Test func aLateKeyFarAboveKeepsEveryRowInPlace() async throws {
        try await SecurityPeers.run { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob", keyDelivery: true)
            let carol = try await peers.person(prefix: "carol")
            let dave = try await peers.person(prefix: "dave")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Late key", encryption: .encrypted, members: [alice, carol.account, dave.account])
            try await carol.nio.join(room)
            try await dave.nio.join(room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let mac = try app.device
            let withheld = try await bob.nio.peer.send(
                "ext_sync_send_withheld",
                [
                    "room": .string(room.rawValue), "count": 1, "bodies": [.string("late: \(Self.long) \(Self.long)")], "user_id": .string(alice.userID.rawValue),
                    "device_id": .string(mac.rawValue),
                ])
            let sent = try withheld.member("sent").elements()
            let late = try #require(try sent.first?.decode(EventId.self, at: "event_id"))
            let session = try #require(try sent.first?.decode(String.self, at: "session_id"))
            var last: EventId?
            for index in 0..<40 {
                last = try await (index.isMultiple(of: 2) ? carol : dave).sendText(index.isMultiple(of: 3) ? "turn \(index): \(Self.long)" : "turn \(index)", to: room)
            }
            let newest = try #require(last)
            let timeline = try app.window.timeline
            do {
                try await app.settle("the newest message, and the late one waiting for its key") {
                    guard timeline.displayed.last?.id == .item(.event(newest)), case .undecryptable(_, .keyNotYetReceived) = (try? app.shownItem(late))?.content else {
                        return false
                    }
                    return true
                }
            } catch {
                let shown = timeline.displayed
                let account = try? app.session.surface.key
                let standing = account.flatMap { key in app.composition.process.map { "\($0.freshness.standing(of: key))" } } ?? "no process or session"
                let lateRow = (try? app.shownItem(late)).map { "\(String(describing: $0?.content))" } ?? "unreadable"
                Issue.record(
                    "at rest: \(shown.count) rows shown, the last \(String(describing: shown.last?.id)); the newest shown: \((try? app.shownItem(newest)) != nil); the late row: \(lateRow); the account's stream: \(standing)")
                throw error
            }
            try await app.settle("a quiet moment") { true }
            let row = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(late)) })
            let clip = timeline.scrollView.contentView.bounds
            let farAbove = timeline.table.rect(ofRow: row).maxY < clip.minY - clip.height
            let waitingHeight = timeline.table.rect(ofRow: row).height
            let before = Self.places(timeline)

            // Act
            _ = try await bob.nio.peer.send(
                "ext_sync_release_held", ["session_ids": [.string(session)], "user_id": .string(alice.userID.rawValue), "device_id": .string(mac.rawValue)])
            try await app.settle("the late message readable") { (try? app.shownMessages().contains { $0.event == late }) == true }
            try await app.settle("a quiet moment") { true }
            let readHeight = timeline.displayed.firstIndex { $0.id == .item(.event(late)) }.map { timeline.table.rect(ofRow: $0).height }
            let after = Self.places(timeline)
            let moved = before.compactMap { row, offset -> String? in
                guard let now = after[row] else {
                    return "\(row) left the screen"
                }
                return abs(now - offset) > 0.5 ? "\(row) from \(offset) to \(now)" : nil
            }
            let misplaced = Self.misplaced(in: timeline)

            // Assert
            #expect(farAbove, "the late message lies more than a screen above what shows")
            #expect(readHeight != nil && readHeight != waitingHeight, "the row changed height: \(waitingHeight) to \(String(describing: readHeight))")
            #expect(before.count > 5)
            #expect(moved.isEmpty, "rows on screen moved: \(moved.prefix(3))")
            #expect(misplaced.isEmpty, "row views off their rows: \(misplaced.prefix(4))")
        }
    }
}
