/// A `geo:` URI (RFC 5870) of one position, as an outgoing `m.location` carries it in `geo_uri`
/// (`m.room.message$m.location.yaml`: "A geo URI (RFC5870) representing this location", pattern `^geo:`).
///
/// The text is `geo:<lat>,<lon>[,<alt>][;u=<meters>]`. Every number is written with a full stop and ASCII digits whatever
/// the user's locale, from integer arithmetic on millionths (at most 6 decimal places, trailing zeros removed), so no
/// formatter or locale can put a comma or Arabic-Indic digits into the URI. Values out of range are refused when the URI
/// is made. At the poles the longitude is written as 0 and the antimeridian as 180 (RFC 5870 3.4.2), so one position has
/// one text.
///
/// ```swift
/// let geo = try GeoURI(latitude: 51.5007, longitude: -0.1246, altitude: .unstated, uncertainty: .meters(35))
/// geo.text   // "geo:51.5007,-0.1246;u=35"
/// ```
package struct GeoURI: Sendable, Hashable {
    /// Degrees north, from -90 to 90.
    package let latitude: Double
    /// Degrees east, from -180 to 180.
    package let longitude: Double
    /// The height above the WGS-84 ellipsoid, when known.
    package let altitude: GeoAltitude
    /// The uncertainty of the position (`u=`), when known.
    package let uncertainty: GeoUncertainty

    /// The largest altitude or uncertainty a URI carries, in meters: a million kilometres, far beyond any fix, and small
    /// enough that its millionths fit an `Int64`.
    package static let largestDistance = 1e9

    /// A position; throws when a coordinate is not finite or out of range, or the uncertainty is negative.
    package init(latitude: Double, longitude: Double, altitude: GeoAltitude, uncertainty: GeoUncertainty) throws(GeoURIError) {
        guard latitude.isFinite, (-90...90).contains(latitude) else {
            throw .latitudeOutOfRange
        }
        guard longitude.isFinite, (-180...180).contains(longitude) else {
            throw .longitudeOutOfRange
        }
        if case .meters(let height) = altitude, !(height.isFinite && height.magnitude <= Self.largestDistance) {
            throw .altitudeOutOfRange
        }
        if case .meters(let meters) = uncertainty, !(meters.isFinite && meters >= 0 && meters <= Self.largestDistance) {
            throw .uncertaintyOutOfRange
        }
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.uncertainty = uncertainty
    }

    /// The URI text.
    package var text: String {
        var text = "geo:" + coordinates
        if case .meters(let height) = altitude {
            text += "," + Self.decimal(height)
        }
        if case .meters(let meters) = uncertainty {
            text += ";u=" + Self.decimal(meters)
        }
        return text
    }

    /// The latitude and longitude as the URI writes them, `<lat>,<lon>`: what a text-only client can still show.
    package var coordinates: String {
        let latitudeText = Self.decimal(latitude)
        let longitudeText: String
        if latitudeText == "90" || latitudeText == "-90" {
            longitudeText = "0"
        } else {
            let written = Self.decimal(longitude)
            longitudeText = written == "-180" ? "180" : written
        }
        return latitudeText + "," + longitudeText
    }

    /// `value` rounded to millionths, written with ASCII digits and a full stop, trailing zeros and a negative zero
    /// removed. The initialiser bounds every value written, so its millionths always fit an `Int64`.
    private static func decimal(_ value: Double) -> String {
        let millionths = Int64(exactly: (value * 1_000_000).rounded()) ?? 0
        let magnitude = millionths.magnitude
        let whole = magnitude / 1_000_000
        var fraction = String(magnitude % 1_000_000)
        fraction = String(repeating: "0", count: 6 - fraction.count) + fraction
        while fraction.hasSuffix("0") {
            fraction.removeLast()
        }
        let digits = fraction.isEmpty ? String(whole) : String(whole) + "." + fraction
        return millionths < 0 ? "-" + digits : digits
    }
}

/// The altitude of a `geo:` URI.
package enum GeoAltitude: Sendable, Hashable {
    /// Not known: the URI has two coordinates.
    case unstated
    /// This many meters above the WGS-84 ellipsoid.
    case meters(Double)
}

/// The uncertainty of a `geo:` URI's position (RFC 5870 3.4.3, `u=`).
package enum GeoUncertainty: Sendable, Hashable {
    /// Not known: the URI has no `u=`.
    case unstated
    /// The position lies within this many meters.
    case meters(Double)
}

/// Why a position cannot be written as a `geo:` URI.
package enum GeoURIError: Error, Sendable, Equatable {
    /// The latitude is not a finite number from -90 to 90.
    case latitudeOutOfRange
    /// The longitude is not a finite number from -180 to 180.
    case longitudeOutOfRange
    /// The altitude is not a finite number of at most `GeoURI.largestDistance` meters either way.
    case altitudeOutOfRange
    /// The uncertainty is negative, not a finite number or above `GeoURI.largestDistance` meters.
    case uncertaintyOutOfRange
}
