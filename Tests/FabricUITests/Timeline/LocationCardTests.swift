import AppKit
import FabricCore
import FabricRichText
import FabricStore
import FabricSync
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A received location's row (DESIGN.md C42, Location): the card with the sender's description, the `geo_uri`'s
/// coordinates for the locale and its accuracy, and Open in Maps, which the button, the message menu and VoiceOver offer
/// and which hands an Apple Maps link to the opener only when chosen. VoiceOver reads the description and the position the
/// card shows. A `geo_uri` that is not a position is shown as text: the description alone, no coordinates, no Open in
/// Maps.
@MainActor
struct LocationCardTests {
    /// The row under test.
    static let event = try! EventId("$place:example.org")
    /// An English context.
    static let context = TimelineRowContext(backward: .idle, freshness: .live, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
    /// The width of the table the rows are laid out in.
    static let width: CGFloat = 640

    /// Bob's location `body` at `geo`.
    static func location(_ body: String, at geo: String) throws -> TimelineItem {
        let header = EventHeader(
            event: event, sender: try UserId("@bob:example.org"), senderLabel: .named(UserText("Bob")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "16:30", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        return TimelineItem(id: .item(.event(event)), content: .location(LocationItem(header: header, body: UserText(body), geoUri: geo, reply: .none)))
    }

    /// The location item of `item`.
    static func locationItem(_ item: TimelineItem) throws -> LocationItem {
        guard case .location(let location) = item.content else {
            throw LocationTestFailure.notALocation
        }
        return location
    }

    /// The coordinates are four decimals with the hemisphere for the locale, the accuracy is rounded up, and the card's
    /// second line joins them; a URI without `u=` gives no accuracy.
    @Test func cardShowsCoordinatesForTheLocaleAndTheAccuracy() throws {
        // Arrange
        let london = try #require(LocationCard(try Self.locationItem(try Self.location("Meeting point", at: "geo:51.50081,-0.12472;u=34.2"))))
        let sydney = try #require(LocationCard(try Self.locationItem(try Self.location("Opera House", at: "geo:-33.856784,151.215297"))))
        let english = Locale(identifier: "en_US")

        // Act
        let details = [london.detail(locale: english), sydney.detail(locale: english)]
        let german = london.coordinates(locale: Locale(identifier: "de_DE"))

        // Assert
        #expect(details == ["51.5008° N, 0.1247° W · within 35 m", "33.8568° S, 151.2153° E"])
        #expect(german == "51,5008° N, 0,1247° W")
        #expect(sydney.accuracy == nil)
    }

    /// Open in Maps' link is Apple Maps' `maps:` scheme with the URI's own coordinates as `ll`, the description escaped as
    /// the label, and a span from the accuracy; never a web address.
    @Test func mapsLinkCarriesThePositionAndTheEscapedDescription() throws {
        // Arrange
        let card = try #require(LocationCard(try Self.locationItem(try Self.location("Tom & Jerry's #1", at: "geo:51.50081,-0.12472;u=35"))))
        let bare = try #require(LocationCard(try Self.locationItem(try Self.location("", at: "geo:10,20"))))

        // Act
        let link = card.mapsURL.absoluteString
        let bareLink = bare.mapsURL.absoluteString

        // Assert
        #expect(link.hasPrefix("maps://?ll=51.50081,-0.12472&q=Tom%20%26%20Jerry%27s%20%231&spn=0.000629,0.00101"))
        #expect(bareLink == "maps://?ll=10,20&q=Location")
    }

    /// VoiceOver reads the description, the coordinates and the accuracy the card draws, and offers Open in Maps first;
    /// the message menu has it too, and the row draws the card with the button as its inline action.
    @Test func locationRowReadsItsPlaceAndPositionAndOffersOpenInMaps() throws {
        // Arrange
        let item = try Self.location("Meeting point", at: "geo:51.50081,-0.12472;u=35")

        // Act
        let description = TimelineRowDescription(item: item, context: Self.context)
        let drawing = TimelineRowLines.drawing(for: item, width: Self.width, height: 200, context: Self.context, reveal: .resting)
        let menu = MessageMenu.groups(of: description.actions).flatMap { $0 }.map(\.action)

        // Assert
        #expect(description.label == "Bob, 16:30, Location: \u{2068}Meeting point\u{2069}, 51.5008° N, 0.1247° W, within 35 m")
        #expect(description.actions.first == .openInMaps)
        #expect(menu.contains(.openInMaps))
        #expect(TimelineRowMetrics.kind(of: item) == .file)
        #expect(drawing.lines.filter { $0.style == .fileTitle }.map(\.text) == ["Meeting point"])
        #expect(drawing.lines.filter { $0.style == .fileName }.map(\.text) == ["51.5008° N, 0.1247° W · within 35 m"])
        #expect(drawing.inlineAction?.action == .openInMaps)
        #expect(drawing.inlineAction?.title == "Open in Maps")
    }

    /// A `geo_uri` that is not a position (out of range, malformed, another scheme) is shown as text: the description
    /// alone in the notice line, read without coordinates, with no card, no button and no Open in Maps action.
    @Test func invalidGeoURIIsShownAsTextAndNeverOpened() throws {
        // Arrange
        let items = try ["geo:91,0", "geo:51.5,-0.1;u=1e3", "https://maps.example/?ll=1,2"].map { try Self.location("Nowhere", at: $0) }

        // Act
        let descriptions = items.map { TimelineRowDescription(item: $0, context: Self.context) }
        let drawings = items.map { TimelineRowLines.drawing(for: $0, width: Self.width, height: 52, context: Self.context, reveal: .resting) }

        // Assert
        #expect(descriptions.map(\.label) == Array(repeating: "Bob, 16:30, Location: \u{2068}Nowhere\u{2069}", count: 3))
        #expect(descriptions.allSatisfy { !$0.actions.contains(.openInMaps) })
        #expect(items.allSatisfy { TimelineRowMetrics.kind(of: $0) == .notice })
        #expect(drawings.map { $0.lines.filter { $0.style == .notice }.map(\.text) } == Array(repeating: ["Nowhere"], count: 3))
        #expect(drawings.allSatisfy { $0.inlineAction == nil })
    }

    /// The card's Open in Maps button, pressed, asks the handler for Open in Maps on the row's item, and VoiceOver's
    /// action of that name does the same; laying the row out asks for nothing.
    @Test func openInMapsButtonAndVoiceOverActionPerformIt() throws {
        // Arrange
        let item = try Self.location("Meeting point", at: "geo:51.50081,-0.12472;u=35")
        let handler = MapsRowHandler()
        let height = TimelineRowMetrics.height(of: item, textHeight: 0, textWidth: TimelineRowMetrics.textWidth(inTableOf: Self.width))
        let row = TimelineRowView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        row.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 0, image: nil, context: Self.context, handler: handler))
        row.layoutSubtreeIfNeeded()
        let before = handler.performed

        // Act
        let button = try #require(row.inlineActionControl)
        button.performClick(nil)
        let action = try #require(row.accessibilityCustomActions()?.first { $0.name == "Open in Maps" })
        _ = action.handler?()

        // Assert
        #expect(before.isEmpty)
        #expect(button.accessibilityLabel() == "Open in Maps")
        #expect(button.frame.maxX <= TimelineRowMetrics.textLeading + TimelineRowMetrics.fileCardWidth)
        #expect(handler.performed == [.openInMaps, .openInMaps])
    }
}

/// A row handler that records the actions asked of it.
@MainActor
private final class MapsRowHandler: TimelineRowHandling {
    /// The actions, in order.
    private(set) var performed: [TimelineRowAction] = []

    /// Records `action`.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {
        performed.append(action)
    }

    /// Opens nothing.
    func open(_ target: RegionTarget) {}

    /// Ignores focus.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// Why a fixture could not be read.
private enum LocationTestFailure: Error {
    /// The item is not a location.
    case notALocation
}
