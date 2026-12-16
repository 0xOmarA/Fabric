import Testing

struct FooTests {
    @Test("works across lines")
    func testReturnsOne() {
        let one = 1
        let value = one
        #expect(value == 1)
    }
}
