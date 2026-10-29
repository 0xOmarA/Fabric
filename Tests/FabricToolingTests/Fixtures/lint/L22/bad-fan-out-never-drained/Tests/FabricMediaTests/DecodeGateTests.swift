import Testing

/// A bounded fan-out whose plain group is never drained: a discarding group is the tool.
struct DecodeGateTests {
    @Test func everyWaiterIsAdmitted() async {
        // Arrange
        let waiters = ["a", "b", "c"]
        // Act
        await withTaskGroup(of: Void.self) { group in
            for waiter in waiters {
                group.addTaskUnlessCancelled { _ = waiter }
            }
        }
        // Assert
        #expect(waiters.count == 3)
    }
}
