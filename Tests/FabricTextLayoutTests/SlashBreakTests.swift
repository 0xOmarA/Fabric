import FabricCore
import FabricRichText
import Foundation
import Testing

@testable import FabricTextLayout

/// A path with slashes wraps as Slack's browser wraps it: never right after a slash, and a too-wide path at the edge.
struct SlashBreakTests {
    private static let path = (0..<14).map { _ in "segment" }.joined(separator: "/")

    /// The texts of `prepared`'s lines, each as the source shows it.
    private static func lineTexts(of prepared: PreparedText) -> [String] {
        let string = prepared.attributedString.string as NSString
        return prepared.lines.map { string.substring(with: NSRange($0.range.utf16Range)) }
    }

    /// A path too wide for the column starts on a line of its own, and no line ends just after a slash.
    @Test(arguments: ["", " and <code>x</code>"])
    func aLongPathMovesToItsOwnLineAndBreaksAtTheEdge(tail: String) throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "A very long URL: https://example.com/\(Self.path)/end\(tail)", width: 400)

        // Act
        let lines = Self.lineTexts(of: TextLayoutEngine.preparedText(for: request))

        // Assert
        #expect(lines.first == "A very long URL: ")
        #expect(lines.count >= 3)
        #expect(lines.dropFirst().dropLast().allSatisfy { !$0.hasSuffix("/") })
    }

    /// A short path that fits after the words before it stays on their line.
    @Test func aShortPathStaysOnItsLine() throws {
        // Arrange
        let request = try LayoutFixtures.request(html: "See ~/path/to/file for details", width: 400)

        // Act
        let lines = Self.lineTexts(of: TextLayoutEngine.preparedText(for: request))

        // Assert
        #expect(lines == ["See ~/path/to/file for details"])
    }
}
