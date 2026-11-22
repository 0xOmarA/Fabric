import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
@testable import FabricUI
import Testing

/// A conversation whose latest message waits for the account's suspension to lift says so, without a failure mark
/// (C-244).
@MainActor
@Suite
struct SuspendedSendPreviewTests {
    /// The suspended wait reads "Waiting · Account suspended" and draws no red mark; an ordinary outgoing message still
    /// reads "Sending…" and a failed one keeps its mark.
    @Test func aSuspendedSendWaitsWithoutAFailureMark() throws {
        // Arrange
        let transaction = try TransactionId("fabric-suspended-1")
        let waiting = try SidebarListTests.item("Heron", send: .failed, preview: .waitingSuspended(transaction))
        let failing = try SidebarListTests.item("Heron", send: .failed, preview: .outgoing(transaction))

        // Act
        let words = [RoomListText.preview(waiting.preview), RoomListText.preview(failing.preview)]
        let marks = [TrailingMark.marks(of: waiting), TrailingMark.marks(of: failing)]

        // Assert
        #expect(words == ["Waiting · Account suspended", L10n.timelineSending()])
        #expect(marks == [[], [.notDelivered]])
    }
}
