import Testing

@testable import FabricTextLayout

/// The validated values a request is made of.
struct ValueTests {
    /// Widths are rounded to the nearest whole point, so a sub-point resize maps to the same width.
    @Test(arguments: [(599.6, 600), (600.4, 600), (1.0, 1), (16_384.2, 16_384)])
    func layoutWidthRoundsToWholePoints(_ input: Double, _ expected: Int) throws {
        // Arrange
        let points = input

        // Act
        let width = try LayoutWidth(points: points)

        // Assert
        #expect(width.points == expected)
    }

    /// A width that rounds to zero, a negative one, one wider than any display and a non-number are refused.
    @Test(arguments: [0.4, -10, 16_385, Double.nan, Double.infinity])
    func layoutWidthOutsideItsRangeIsRefused(_ input: Double) {
        // Arrange
        let points = input

        // Act
        let result = Result { () throws(LayoutWidthError) in try LayoutWidth(points: points) }

        // Assert
        #expect(throws: LayoutWidthError.self) { try result.get() }
        if case .failure(.outOfRange(let refused)) = result {
            #expect(refused.isNaN ? points.isNaN : refused == points)
        }
    }

    /// Text sizes outside the settings' range, and non-numbers, are refused; the ends of the range are accepted.
    @Test func textSizeIsLimitedToTheSettingsRange() throws {
        // Arrange
        let refused = [8.9, 40.1, Double.nan]

        // Act
        let failures = refused.map { points in Result { () throws(StyleSheetError) in try TextSize(points: points) } }
        let ends = [try TextSize(points: 9), try TextSize(points: 40)]

        // Assert
        #expect(failures.allSatisfy { if case .failure(.textSizeOutOfRange) = $0 { true } else { false } })
        #expect(ends.map(\.points) == [9, 40])
        #expect(TextSize.standard.points == 15)
    }
}
