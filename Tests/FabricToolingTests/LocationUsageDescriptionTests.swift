import Foundation
import Testing

/// The app's location usage description (R084; DESIGN 4.4 "Add menu > Location"): the bundle template carries
/// `NSLocationUsageDescription` and `NSLocationWhenInUseUsageDescription`, worded so the user reads that the location is
/// read only when Location is chosen in a conversation. Without them Core Location refuses to ask.
struct LocationUsageDescriptionTests {
    /// Both keys are present, non-empty and say the location is read only on the user's choice in a conversation.
    @Test func infoPlistTemplateCarriesTheLocationUsageDescription() throws {
        // Arrange
        let template = Tooling.repositoryRoot.appending(path: "Packaging/Info.plist.template")
        let text = try String(contentsOf: template, encoding: .utf8)
        let placeholders = /@[A-Z_]+@/
        let data = Data(text.replacing(placeholders, with: "placeholder").utf8)

        // Act
        let keys = try PropertyListDecoder().decode(LocationUsageKeys.self, from: data)

        // Assert
        #expect(keys.usage.contains("only when you choose Location in a conversation"))
        #expect(keys.whenInUse.contains("only when you choose Location in a conversation"))
    }
}

/// The location usage descriptions of an `Info.plist`.
private struct LocationUsageKeys: Decodable {
    /// `NSLocationUsageDescription`.
    let usage: String
    /// `NSLocationWhenInUseUsageDescription`.
    let whenInUse: String

    /// The plist keys.
    enum CodingKeys: String, CodingKey {
        /// `NSLocationUsageDescription`.
        case usage = "NSLocationUsageDescription"
        /// `NSLocationWhenInUseUsageDescription`.
        case whenInUse = "NSLocationWhenInUseUsageDescription"
    }
}
