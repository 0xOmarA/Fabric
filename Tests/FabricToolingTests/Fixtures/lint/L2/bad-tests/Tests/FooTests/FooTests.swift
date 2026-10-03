import Testing

struct FooTests {
    @Test func readsAPointer() {
        // Arrange
        var byte: UInt8 = 7

        // Act
        let value = unsafe withUnsafePointer(to: &byte) { unsafe $0.pointee }

        // Assert
        #expect(value == 7)
    }
}
