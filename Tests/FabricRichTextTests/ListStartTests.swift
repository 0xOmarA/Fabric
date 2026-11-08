import Testing

@testable import FabricRichText

/// The numbers of a numbered list (`instant_messaging.md`: a client that renders `ol` MUST honour `start`).
struct ListStartTests {
    /// The item at offset 0 is the start, the item at offset n is start plus n, and a sum past the range's end is the
    /// range's end, never a trap.
    @Test func itemNumbersCountFromTheStartAndClampAtTheRangesEnd() throws {
        // Arrange
        let five = try ListStart(5)
        let negative = try ListStart(-2)
        let top = try ListStart(ListStart.range.upperBound)

        // Act
        let fives = [five.number(at: 0), five.number(at: 1), five.number(at: 7)]
        let negatives = [negative.number(at: 0), negative.number(at: 2), negative.number(at: 3)]
        let tops = [top.number(at: 0), top.number(at: 1), top.number(at: Int.max)]

        // Assert
        #expect(fives == [5, 6, 12])
        #expect(negatives == [-2, 0, 1])
        #expect(tops == [999_999_999, 999_999_999, 999_999_999])
    }

    /// `start` attributes read as HTML integers: signs and leading whitespace are kept, anything unreadable or out
    /// of the nine-digit range starts at one.
    @Test func startAttributeReadsAnIntegerOrStartsAtOne() {
        // Arrange
        let attributes = ["5", " -3", "+7", "abc", "", "1000000000", "12px"]

        // Act
        let starts = attributes.map { ListStart.fromAttribute($0).value }

        // Assert
        #expect(starts == [5, -3, 7, 1, 1, 1, 12])
    }
}
