import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who has read a message, all of them, against tuwunel (owner R4, 2026-11-17): 25 people read Alice's message, 12 up
/// to it and 13 up to Bob's later one. Alice's Seen by list names twenty and offers "Show All 25"; the sheet it opens
/// holds all 25, those whose read position is her message "at" a time and the others "by" one, and opening it makes no
/// request of the server and moves no read position. The server, read as Bob, the second person, still holds every
/// reader's receipt where they put it and none from Alice beyond what she sent before.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SeenByEveryoneCapabilityTests {
    @Test func showAllListsEveryReaderAndAsksTheServerNothing() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            var readers: [TestAccount] = []
            for index in 0..<25 {
                readers.append(try await scenario.server.registerUser(prefix: "reader\(index)"))
            }
            let room = try await bob.createRoom(named: "Everyone", members: [alice] + readers)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Agenda for Friday")
            try await app.settle("Alice's message placed") { (try? app.shownMessages().contains { $0.sender == alice.userID }) == true }
            let message = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
            let later = try await bob.sendText("Thanks", to: room)
            for (index, reader) in readers.enumerated() {
                let target = index < 12 ? message : later
                let path = "/_matrix/client/v3/rooms/\(Self.escaped(room.rawValue))/receipt/m.read/\(Self.escaped(target.rawValue))"
                _ = try await scenario.server.tenant.request(RawAdminRequest(method: .post, path: path, body: [:]), as: reader).requiring(status: 200..<300, path: path)
            }
            try await app.settle("every receipt consumed", untilAsync: {
                guard let sheet = try? await app.seenByAll(message) else {
                    return false
                }
                defer { sheet.cancel() }
                return sheet.total == 25
            })
            let before = try await scenario.server.served(room, as: bob.account).receipts

            // Act
            let mark = try await app.listener.logMark()
            let sheet = try #require(try await app.seenByAll(message))
            let asked = try await app.listener.log(since: mark).filter { !$0.path.hasPrefix("/_matrix/client/v3/sync") }
            let after = try await scenario.server.served(room, as: bob.account).receipts
            let listed = Set(sheet.readers.map(\.reader.user))
            let atMessage = Set(sheet.readers.filter(\.reader.atMessage).map(\.reader.user))
            sheet.cancel()

            // Assert
            #expect(sheet.total == 25)
            #expect(listed == Set(readers.map(\.userID)))
            #expect(atMessage == Set(readers.prefix(12).map(\.userID)))
            #expect(asked.isEmpty, "requests while the sheet opened: \(asked.map { "\($0.method) \($0.path)" })")
            #expect(after.count == before.count && after.allSatisfy(before.contains))
        }
    }

    /// A path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}
