import FabricAPI
import FabricCore
import FabricJSON
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// Which endpoint carries a redaction (DC 9.10, 12.1; EI S13): `guest_access.md` lists no `/redact`, so a guest's
/// `sync.redact` (the guest `DataCoreProfile`, which a guest owner composes) sends the redaction as an
/// `m.room.redaction` event through `PUT /rooms/{roomId}/send/m.room.redaction/{txnId}` with `redacts` and the reason in
/// its content, which a server advertising v1.18 accepts for every room version; a member's goes through
/// `PUT /rooms/{roomId}/redact/{eventId}/{txnId}`. The production pipeline runs on a scripted server and a hand-moved
/// clock; each intent settles before the requests are read.
@Suite(.scratchDirectory)
struct RedactRouteTests {
    /// A guest's removal of a message is exactly one `PUT /send/m.room.redaction` under the redaction's transaction ID,
    /// its content `{"redacts": <target>, "reason": "spam"}`, and no `/redact`; a member's is exactly one `/redact` of the
    /// target with the reason and no `PUT /send`. Both succeed.
    @Test func guestRedactionGoesThroughSendOnV118AndMembersUseRedact() async throws {
        // Arrange
        let target = try EventId("$theirs:example.org")
        let guest = try await SendHarness.make(profile: .guest)
        let member = try await SendHarness.make(profile: .member)
        try await guest.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        try await member.sync([.message(target.rawValue)], edges: try UnreadEdges.first())
        let guestRemoval = RedactCommand(room: SendHarness.room, target: .event(target), reason: .stated("spam"), transaction: .generate())
        let memberRemoval = RedactCommand(room: SendHarness.room, target: .event(target), reason: .stated("spam"), transaction: .generate())

        // Act
        let guestOutcome = try await guest.settle(try await guest.submit(guestRemoval))
        let memberOutcome = try await member.settle(try await member.submit(memberRemoval))
        let guestPuts = guest.server.puts
        let guestContents = try guestPuts.map { try JSONDocument.parse($0.body).root.value() }

        // Assert
        #expect(guestOutcome == .succeeded)
        #expect(guestPuts.map(\.eventType) == ["m.room.redaction"])
        #expect(guestPuts.map(\.transaction) == [guestRemoval.transaction])
        #expect(guestContents == [["redacts": .string(target.rawValue), "reason": "spam"]])
        #expect(guest.server.redactions.isEmpty)
        #expect(memberOutcome == .succeeded)
        #expect(member.server.puts.isEmpty)
        #expect(member.server.redactions == [ServedRedaction(event: target, transaction: memberRemoval.transaction, reason: "spam")])
    }
}
