import AppKit
import FabricUI
import Foundation
import ImageIO
import Testing

/// The profile card at the sizes of Slack's current card (`people/022`, `people/024`, both at 2x), and its photo.
@MainActor
struct ProfileCardTests {
    /// A card of Zoe, online, with a status, a local time and Message.
    static func card() -> ProfileCardController {
        let content = ProfileCardContent(
            name: "Zoe Maxwell", userID: "@zoe:example.org", avatar: .defaultAvatar(userID: "@zoe:example.org"), isVerified: false, presence: .online,
            status: "In a meeting", localTime: "11:23 PM", offersMessage: true)
        return ProfileCardController(content: content) { _ in }
    }

    /// 340 pt wide; the 72 pt photo 16 pt in; the name in 15 pt and the user ID in 12 pt beside it; two 28 pt buttons
    /// 148 pt wide, 18 pt in and 8 pt apart, titled in 13 pt; 16 pt under them.
    @Test func cardTakesSlacksCurrentSizes() throws {
        // Arrange
        let card = Self.card()

        // Act
        let view = card.view
        view.layoutSubtreeIfNeeded()
        let photo = try #require(view.subviews.compactMap { $0 as? AvatarView }.first)
        let fields = view.subviews.compactMap { $0 as? NSTextField }
        let name = try #require(fields.first { $0.attributedStringValue.string.hasPrefix("Zoe Maxwell") })
        let userID = try #require(fields.first { $0.stringValue == "@zoe:example.org" })
        let titles = card.buttons.flatMap { $0.subviews.compactMap { $0 as? NSTextField } }

        // Assert
        #expect(view.frame.width == 340)
        #expect(photo.frame == CGRect(x: 16, y: 16, width: 72, height: 72))
        #expect(name.font?.pointSize == 15)
        #expect(name.frame.minX == 100)
        #expect(userID.font?.pointSize == 12)
        #expect(card.buttons.map(\.frame) == [CGRect(x: 18, y: 185.5, width: 148, height: 28), CGRect(x: 174, y: 185.5, width: 148, height: 28)])
        #expect(titles.allSatisfy { $0.font?.pointSize == 13 })
        #expect(view.frame.height == 230)
    }

    /// The default avatar shows until the person's photo arrives, then the photo.
    @Test func cardShowsThePhotoOnceItArrives() throws {
        // Arrange
        let card = Self.card()
        _ = card.view
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let before = card.photo

        // Act
        card.show(photo: image)

        // Assert
        #expect(before == .defaultAvatar(userID: "@zoe:example.org"))
        #expect(card.photo == .photo(image))
    }
}
