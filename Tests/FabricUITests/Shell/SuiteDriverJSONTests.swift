import FabricPlatform
import Foundation
import Testing

/// The test driver's readings are JSON whatever the window reports (row K19, 2026-11-23: a NaN in an element's reading
/// raised an exception that ended the copy).
@MainActor
struct SuiteDriverJSONTests {
    /// A reading holding numbers that are not finite and a value JSON does not take is written, with null and the value's
    /// description in their places.
    @Test func aReadingWithNaNIsWritten() throws {
        // Arrange
        let reading: [String: Any] = ["frame": [Double.nan, 1.0, Double.infinity, 4.0], "value": Date(timeIntervalSince1970: 0), "role": "AXButton"]

        // Act
        let text = SuiteDriverCommands.json(reading)

        // Assert
        let decoded = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(decoded["role"] as? String == "AXButton")
        #expect((decoded["frame"] as? [Any])?.count == 4)
        #expect((decoded["frame"] as? [Any])?.first is NSNull)
        #expect(decoded["value"] is String)
    }
}
