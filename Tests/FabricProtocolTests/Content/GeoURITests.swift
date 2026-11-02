import FabricProtocol
import Testing

/// The `geo:` URI of an outgoing location (RFC 5870; `m.room.message$m.location.yaml` `geo_uri`, pattern `^geo:`; R084):
/// a full stop and ASCII digits whatever the user's locale, at most six decimal places, `u=` only with an accuracy, one
/// text per position at the poles and the antimeridian, and values out of range refused.
struct GeoURITests {
    /// Negative coordinates, an altitude and an uncertainty are written in order, trailing zeros dropped.
    @Test func negativeCoordinatesWithAltitudeAndUncertainty() throws {
        // Arrange
        let geo = try GeoURI(latitude: -33.856_784, longitude: 151.215_297_1, altitude: .meters(-12.5), uncertainty: .meters(35))

        // Act
        let text = geo.text

        // Assert
        #expect(text == "geo:-33.856784,151.215297,-12.5;u=35")
    }

    /// Without an altitude and an uncertainty the URI has two coordinates and no `u=`; tiny negatives are written as 0.
    @Test func unstatedAltitudeAndUncertaintyAreLeftOut() throws {
        // Arrange
        let geo = try GeoURI(latitude: 51.5, longitude: -0.000_000_1, altitude: .unstated, uncertainty: .unstated)

        // Act
        let text = geo.text

        // Assert
        #expect(text == "geo:51.5,0")
    }

    /// At a pole the longitude is written as 0, and -180 as 180, so each position has one text.
    @Test func polesAndTheAntimeridianHaveOneText() throws {
        // Arrange
        let north = try GeoURI(latitude: 90, longitude: 45, altitude: .unstated, uncertainty: .unstated)
        let south = try GeoURI(latitude: -90, longitude: -120, altitude: .unstated, uncertainty: .unstated)
        let west = try GeoURI(latitude: 10, longitude: -180, altitude: .unstated, uncertainty: .unstated)

        // Act
        let texts = [north.text, south.text, west.text]

        // Assert
        #expect(texts == ["geo:90,0", "geo:-90,0", "geo:10,180"])
    }

    /// The text is ASCII digits, a full stop and the URI's separators only, whatever locale formats numbers elsewhere.
    @Test func textHasOnlyASCIIDigitsAndAFullStop() throws {
        // Arrange
        let geo = try GeoURI(latitude: 48.137_154, longitude: 11.576_124, altitude: .meters(519.25), uncertainty: .meters(4.5))

        // Act
        let body = geo.text.dropFirst("geo:".count)

        // Assert
        #expect(geo.text.hasPrefix("geo:"))
        #expect(body.allSatisfy { "0123456789.,-;u=".contains($0) })
        #expect(geo.text == "geo:48.137154,11.576124,519.25;u=4.5")
    }

    /// A latitude past a pole, a longitude past the antimeridian, a coordinate that is not a number, a negative
    /// uncertainty and an altitude beyond reason are refused.
    @Test func valuesOutOfRangeAreRefused() {
        // Arrange
        let positions: [GeoAttempt] = [
            GeoAttempt(latitude: 90.000_1, longitude: 0, altitude: .unstated, uncertainty: .unstated),
            GeoAttempt(latitude: 0, longitude: -180.5, altitude: .unstated, uncertainty: .unstated),
            GeoAttempt(latitude: .nan, longitude: 0, altitude: .unstated, uncertainty: .unstated),
            GeoAttempt(latitude: 0, longitude: 0, altitude: .unstated, uncertainty: .meters(-1)),
            GeoAttempt(latitude: 0, longitude: 0, altitude: .meters(.infinity), uncertainty: .unstated),
        ]

        // Act
        let errors = positions.map(\.refusal)

        // Assert
        #expect(errors == [.latitudeOutOfRange, .longitudeOutOfRange, .latitudeOutOfRange, .uncertaintyOutOfRange, .altitudeOutOfRange])
    }
}

/// One position a test tries to write as a `geo:` URI.
struct GeoAttempt {
    /// Degrees north.
    let latitude: Double
    /// Degrees east.
    let longitude: Double
    /// The altitude.
    let altitude: GeoAltitude
    /// The uncertainty.
    let uncertainty: GeoUncertainty

    /// Why the URI was refused, nil when it was made.
    var refusal: GeoURIError? {
        do throws(GeoURIError) {
            _ = try GeoURI(latitude: latitude, longitude: longitude, altitude: altitude, uncertainty: uncertainty)
            return nil
        } catch {
            return error
        }
    }
}
