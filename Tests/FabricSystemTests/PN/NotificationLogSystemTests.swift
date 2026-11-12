import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

// The check reads `LogTap`, which exists in debug builds only (backbone 7.6).
#if DEBUG
/// A missed notification can be explained from the log alone (requirement 8, 9; backbone 7.1, 7.2): one `notifications`
/// line for every notification posted, every one not shown with its reason, and every one taken back, each naming the
/// process and carrying only hash-masked identifiers and case names, never a message, a name or an identifier in clear.
@Suite(.scratchDirectory)
struct NotificationLogSystemTests {
    /// Bob's message is posted by the app; the account's other device reads it, and it is withdrawn and removed; a
    /// message while the user looks at the room at its live edge is not shown, for that reason. Each step logs its line
    /// at `notice`, so it is kept in the unified log, and no line holds a message's text, the room's or a user's ID in
    /// what the unified log shows in clear, or the notification's identifier.
    @Test func postedWithdrawnRemovedAndFocusedNotificationsEachLogOneSafeLine() async throws {
        try await LogTap.listen { tap in
            try await HostRig.with(named: "notification-log") { rig in
                // Arrange
                let catchUp = try await CatchUpRig.make(in: rig, role: .app)
                let app = catchUp.owner
                let key = catchUp.account.key
                let room = try await catchUp.pairRooms(1)[0]
                let texts = ["posted-nl-0451", "marker-nl-0451", "focused-nl-0451"]

                // Act
                let posted = try await catchUp.bob.send(text: texts[0], in: room)
                try await catchUp.settlePresented()
                let identifiers = Array(try rig.center.eventIdentifiers(containing: texts[0]))
                rig.model.holdSyncs(of: catchUp.account.user)
                try await catchUp.readElsewhere(posted, in: room)
                try await catchUp.bob.send(text: texts[1], in: room)
                rig.model.releaseSyncs(of: catchUp.account.user)
                try await catchUp.settlePresented()
                try await app.command("idle", ["seconds": 0, "growWithClock": true])
                try await app.showRoom(room, rows: [], account: key)
                try await catchUp.bob.send(text: texts[2], in: room)
                try await catchUp.settlePresented()
                let lines = tap.records.filter { $0.category == .notifications && $0.origin == .crashWorld(rig.root) }
                let clear = [room.rawValue, catchUp.bob.userId.rawValue, catchUp.account.user.userId.rawValue] + identifiers.map(\.rawValue)

                // Assert
                #expect(identifiers.count == 1)
                #expect(lines.contains { $0.level == .notice && $0.text.hasPrefix("notification posted by the app process: event ") })
                #expect(lines.contains { $0.level == .notice && $0.text.hasPrefix("notification withdrawn: receipt, live timeline in room ") })
                #expect(lines.contains { $0.level == .notice && $0.text.hasPrefix("notification removed by the app process: event ") })
                #expect(lines.contains { $0.level == .notice && $0.text.hasPrefix("notification not shown: focused, live timeline in room ") })
                #expect(lines.allSatisfy { line in !texts.contains { line.text.contains($0) } }, "lines: \(lines.map(\.text))")
                #expect(lines.allSatisfy { line in !clear.contains { line.publicText.contains($0) } }, "lines: \(lines.map(\.publicText))")
            }
        }
    }
}
#endif
