import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The owner's report of 2026-11-16 ("I keep trying to scroll down and I can't"), its trigger, through the app with
/// real encryption. When an update replaces a row above what shows (the same message in another form: a message from a
/// device whose list the Mac has not read yet opening out once the list is read, or a message deleted), AppKit places
/// the row views on screen inside `endUpdates` by an estimate of the new row's height, and re-places them only below a
/// row the update notes again (`noteHeightOfRows`, for rows whose content changed). When people take turns, the
/// replaced row's neighbours stay as they were, nothing between it and the screen is noted, and every row view on
/// screen stays off its row by the height change until the table puts it back (`TimelineTableView.placeRowViews`):
/// without that, 10 row views were left off their rows in both tests here. The device-list read is forced on the wire:
/// the proxy holds `/keys/query` while the messages arrive and the conversation shows at its end, and lets it go.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DeviceListReadRowPlacementCapabilityTests {
    /// A sentence of the tablet's words: three of them make a message of several lines in the window, much taller than
    /// its collapsed row.
    static let long =
        "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple and visible for everyone."

    /// The loaded row views of the shown transcript that are not on their row.
    static func misplaced(in timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("\(row): \(view.frame) on \(rect)")
            }
        }
        return found
    }

    /// The shown rows of `events`, collapsed (from a device not cross-signed) or not.
    static func collapsed(_ events: [EventId], in timeline: TimelineViewController) -> [Bool] {
        events.compactMap { event in
            timeline.displayed.first { $0.id == .item(.event(event)) }.map { if case .fromUnverifiedDevice = $0.content { true } else { false } }
        }
    }

    /// The forced order: Bob and Carol take turns, so every message starts its own run and a deleted message's
    /// neighbours stay as they were. Bob deletes one of his long messages more than a screen above the end: the update
    /// replaces that row only, and no row between it and what shows changes, so nothing after it is noted again.
    @Test func messageDeletedFarAboveWithItsNeighboursUnchangedKeepsEveryRowInPlace() async throws {
        try await SecurityPeers.run(on: .tuwunel) { scenario, peers in
            // Arrange
            let bob = try await peers.person(prefix: "bob")
            _ = try await bob.publishIdentity()
            let carol = try await peers.person(prefix: "carol")
            _ = try await carol.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Turns", encryption: .encrypted, members: [alice, carol.account])
            try await carol.nio.join(room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("both people listed by the Mac", untilAsync: { await app.lists(bob.device, of: bob.user) })
            var sent: [EventId] = []
            for index in 0..<50 {
                let person = index.isMultiple(of: 2) ? bob : carol
                sent.append(try await person.sendText(index.isMultiple(of: 3) ? "turn \(index): \(Self.long) \(Self.long)" : "turn \(index)", to: room))
            }
            let timeline = try app.window.timeline
            try await app.settle("the last message") { timeline.displayed.last?.id == .item(.event(sent[49])) }
            let deleted = sent[10]
            let row = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(deleted)) })
            let clip = timeline.scrollView.contentView.bounds
            let farAbove = timeline.table.rect(ofRow: row).maxY < clip.minY - clip.height
            let before = timeline.table.rect(ofRow: row).height

            // Act
            _ = try await bob.nio.peer.send("redact", ["room": .string(room.rawValue), "event_id": .string(deleted.rawValue)])
            try await app.settle("the deleted message's removal line") {
                guard let item = timeline.displayed.first(where: { $0.id == .item(.event(deleted)) }), case .redacted = item.content else {
                    return false
                }
                return true
            }
            try await app.settle("a quiet moment") { true }
            let after = timeline.table.rect(ofRow: row).height
            let misplaced = Self.misplaced(in: timeline)

            // Assert
            #expect(farAbove, "the deleted message lies more than a screen above what shows")
            #expect(after != before, "the deleted message's row changed height: \(before) to \(after)")
            #expect(misplaced.isEmpty, "row views off their rows: \(misplaced.prefix(4))")
        }
    }

    /// The owner's hint in the forced order: Bob's tablet (which his laptop signs) and Carol take turns, so every
    /// message starts its own run; while the proxy holds `/keys/query`, the Mac shows the tablet's messages collapsed,
    /// more than a screen above the end. The list read lets go: each tablet message opens out in its own place, its
    /// neighbours as they were. Every row view on screen stays on its row.
    @Test func turnsOpeningOutAboveWhenTheDeviceListIsReadKeepEveryRowInPlace() async throws {
        try await SecurityPeers.run(on: .tuwunel) { scenario, peers in
            // Arrange
            let laptop = try await peers.person(prefix: "bob")
            _ = try await laptop.publishIdentity()
            let carol = try await peers.person(prefix: "carol")
            _ = try await carol.publishIdentity()
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await laptop.createRoom(named: "Turns lists", encryption: .encrypted, members: [alice, carol.account])
            try await carol.nio.join(room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's laptop listed by the Mac", untilAsync: { await app.lists(laptop.device, of: laptop.user) })
            let lists = try await app.listener.addRule(ProxyMatch(method: .post, path: "^/_matrix/client/v3/keys/query$"), .hold(name: "lists", until: .release))
            let tablet = try await peers.anotherDevice(of: laptop.account)
            _ = try await laptop.nio.peer.send("ext_ei_verify_sign_device", ["device_id": .string(tablet.device.rawValue)])
            try await tablet.sync()
            var fromTablet: [EventId] = []
            for index in 0..<12 {
                fromTablet.append(try await tablet.sendText("tablet \(index): \(Self.long) \(Self.long)", to: room))
                _ = try await carol.sendText("carol \(index)", to: room)
            }
            var last: EventId?
            for index in 0..<30 {
                last = try await (index.isMultiple(of: 2) ? carol : laptop).sendText("after \(index)", to: room)
            }
            let newest = try #require(last)
            let timeline = try app.window.timeline
            try await app.settle("the last message and the tablet's twelve, collapsed") {
                timeline.displayed.last?.id == .item(.event(newest)) && Self.collapsed(fromTablet, in: timeline) == Array(repeating: true, count: 12)
            }
            let lastTablet = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(fromTablet[11])) })
            let clip = timeline.scrollView.contentView.bounds
            let farAbove = timeline.table.rect(ofRow: lastTablet).maxY < clip.minY - clip.height

            // Act
            try await app.listener.removeRule(lists)
            _ = try await app.listener.release(name: "lists")
            try await app.settle("the tablet's messages opened out") {
                Self.collapsed(fromTablet, in: timeline) == Array(repeating: false, count: 12)
            }
            let misplaced = Self.misplaced(in: timeline)

            // Assert
            #expect(farAbove, "the tablet's messages lie more than a screen above what shows")
            #expect(misplaced.isEmpty, "row views off their rows: \(misplaced.prefix(4))")
        }
    }
}
