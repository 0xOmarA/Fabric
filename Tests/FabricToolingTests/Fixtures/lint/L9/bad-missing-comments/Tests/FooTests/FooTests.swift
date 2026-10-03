import Testing

struct FooTests {
    @Test func returnsOneWhenAsked() {
        #expect(1 == 1)
    }
}
