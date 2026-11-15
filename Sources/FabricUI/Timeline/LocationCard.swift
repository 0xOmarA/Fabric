internal import FabricCore
package import FabricPresentation
internal import FabricProtocol
internal import FabricStrings
package import Foundation

/// What a received location's row shows and says (DESIGN.md C42, Location): the sender's description of the place, the
/// coordinates of its `geo_uri` formatted for the locale with how far off they may be, and the Apple Maps link Open in
/// Maps hands over when, and only when, the person chooses it.
///
/// The `geo_uri` is another client's text: it is read with `GeoURI(reading:)`, and one that does not keep RFC 5870's
/// grammar and ranges gives no card. Its row then shows the description alone, as text, with no coordinates and no
/// Open in Maps. Nothing is fetched to draw a card: no map tiles, no place look-up.
///
/// ```swift
/// if let card = LocationCard(item) {
///     card.detail(locale: locale)   // "51.5008° N, 0.1247° W · within 35 m"
///     card.mapsURL                  // maps://?ll=51.50081,-0.12472&q=Meeting%20point&spn=…
/// }
/// ```
nonisolated package struct LocationCard: Equatable {
    /// The sender's description of the place, on one line; the word for a location when the sender wrote none.
    package let title: String
    /// The position the `geo_uri` names.
    let geo: GeoURI

    /// The card of `item`; nil when its `geo_uri` is not a position this app reads.
    package init?(_ item: LocationItem) {
        guard let geo = try? GeoURI(reading: item.geoUri) else {
            return nil
        }
        self.geo = geo
        title = Self.title(of: item)
    }

    /// The coordinates for `locale`: "51.5008° N, 0.1247° W", four decimals (about 11 m), the hemisphere in words.
    package func coordinates(locale: Locale) -> String {
        let latitude = Self.degrees(geo.latitude, locale: locale)
        let longitude = Self.degrees(geo.longitude, locale: locale)
        // The numbers are written into the text, not passed as a string's arguments, which would isolate each one.
        let north = geo.latitude >= 0 ? L10n.locationLatitudeNorth() : L10n.locationLatitudeSouth()
        let east = geo.longitude >= 0 ? L10n.locationLongitudeEast() : L10n.locationLongitudeWest()
        return latitude + "° " + north + ", " + longitude + "° " + east
    }

    /// How far off the position may be, "within 35 m" (rounded up), when the URI says (`u=`); nil otherwise.
    package var accuracy: String? {
        guard case .meters(let meters) = geo.uncertainty else {
            return nil
        }
        return L10n.locationAccuracy(metres: Int(meters.rounded(.up)))
    }

    /// The card's second line: the coordinates, then the accuracy when given.
    package func detail(locale: Locale) -> String {
        accuracy.map { coordinates(locale: locale) + " · " + $0 } ?? coordinates(locale: locale)
    }

    /// The Apple Maps link Open in Maps hands to the opener: the position as `ll`, the description as the label `q`,
    /// and the uncertainty as the span `spn` in degrees when the URI gives one. The `maps:` scheme reaches the Maps app,
    /// never a browser or a web service.
    package var mapsURL: URL {
        var query = [("ll", geo.coordinates), ("q", title)]
        if case .meters(let meters) = geo.uncertainty, meters > 0 {
            let latitudeSpan = min(2 * meters / Self.metersPerDegree, 180)
            let longitudeSpan = min(latitudeSpan / max(cos(geo.latitude * .pi / 180), 0.01), 360)
            query.append(("spn", Self.ascii(latitudeSpan) + "," + Self.ascii(longitudeSpan)))
        }
        let text = "maps://?" + query.map { $0.0 + "=" + Self.escaped($0.1) }.joined(separator: "&")
        // Every character outside the unreserved set is escaped above, so the text is always a valid URL.
        return URL(string: text) ?? URL(fileURLWithPath: "/")
    }

    /// What VoiceOver reads for `item` after its sender and time: "Location: Meeting point, 51.5008° N, 0.1247° W, within
    /// 35 m"; the description alone for a `geo_uri` this app does not read, as the row shows it.
    package static func spoken(_ item: LocationItem, locale: Locale) -> String {
        let place = L10n.a11yLocation(place: UserText(title(of: item)))
        guard let card = LocationCard(item) else {
            return place
        }
        return ([place, card.coordinates(locale: locale)] + (card.accuracy.map { [$0] } ?? [])).joined(separator: ", ")
    }

    /// The description of `item` on one line, or the word for a location when it is empty.
    static func title(of item: LocationItem) -> String {
        let body = item.body.revealForDisplay().split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return body.isEmpty ? L10n.previewLocation() : body
    }

    /// The length of one degree of latitude, in meters.
    private static let metersPerDegree = 111_320.0

    /// `value`'s magnitude in degrees, four decimals, written for `locale`.
    private static func degrees(_ value: Double, locale: Locale) -> String {
        value.magnitude.formatted(.number.precision(.fractionLength(4)).grouping(.never).locale(locale))
    }

    /// `value` with six decimals, ASCII digits and a full stop whatever the user's locale, as a URL writes numbers.
    private static func ascii(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(6)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
    }

    /// `text` with every character but ASCII letters, digits and `-._~,` percent-escaped.
    private static func escaped(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~,")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
