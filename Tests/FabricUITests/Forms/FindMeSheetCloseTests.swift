import Testing

@testable import FabricUI

/// The Find Me confirmation cannot be closed while its bind runs, by Cancel or by the header's Close (C-289).
@MainActor
struct FindMeSheetCloseTests {
    /// The confirming sheet closes; the finishing one does not.
    @Test func neitherCloseEndsARunningBind() {
        // Arrange
        let confirming = FindMeSheetState.confirming(address: "ava@example.org", server: "id.example.org", problem: nil)
        let finishing = FindMeSheetState.finishing(address: "ava@example.org")

        // Act
        let open = FindMeSheet.closes(in: confirming)
        let running = FindMeSheet.closes(in: finishing)

        // Assert
        #expect(open)
        #expect(!running)
    }
}
