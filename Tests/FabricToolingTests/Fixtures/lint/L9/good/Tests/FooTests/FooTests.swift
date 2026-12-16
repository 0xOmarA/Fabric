import Testing

struct FooTests {
    /// Reads a value; the URL literal holds slashes that are not comments.
    @Test("display name") func returnsOneWhenAsked() {
        let url = "https://example.test/a"

        let value = url.count

        #expect(value == 22)
    }

    @Test(arguments: [1, 2])
    func doublesItsArgument(_ value: Int) {
        let closure = { (x: Int) in x * 2 }

        let doubled = closure(value)

        #expect(doubled == value * 2)
    }
}
