import FabricProtocol
import Testing

/// Reading a received `geo_uri` (RFC 5870 3.3): what another client wrote is a position only when it keeps the grammar
/// and the ranges; anything else is refused, so the row shows it as text and never as a place.
struct GeoURIReadingTests {
    /// Two coordinates, an altitude, `crs=wgs84` first and an uncertainty are read, in any letter case.
    @Test func wellFormedURIsAreRead() throws {
        // Arrange
        let texts = ["geo:51.50081,-0.12472;u=35", "GEO:-33.856784,151.215297,-12.5;CRS=WGS84;U=4.5", "geo:0,0", "geo:90,180;foo=bar;flag"]

        // Act
        let read = try texts.map { text throws(GeoURIReadingError) in try GeoURI(reading: text) }

        // Assert
        #expect(read.map(\.latitude) == [51.50081, -33.856784, 0, 90])
        #expect(read.map(\.longitude) == [-0.12472, 151.215297, 0, 180])
        #expect(read.map(\.altitude) == [.unstated, .meters(-12.5), .unstated, .unstated])
        #expect(read.map(\.uncertainty) == [.meters(35), .meters(4.5), .unstated, .unstated])
    }

    /// Text outside the grammar is refused: another scheme, a missing or extra coordinate, an exponent, a plus sign, a
    /// space, `nan` and `inf`, Arabic-Indic digits, a bare full stop, an empty or repeated parameter, a `u` without a
    /// value or with a negative one, and a URI past the length bound.
    @Test func textOutsideTheGrammarIsRefused() {
        // Arrange
        let texts = [
            "https://maps.example/?ll=1,2", "geo:", "geo:51.5", "geo:1,2,3,4", "geo:1e2,3", "geo:+1,2", "geo: 1,2", "geo:1,2 ", "geo:nan,0", "geo:inf,0",
            "geo:\u{661},\u{662}", "geo:1.,2", "geo:.5,2", "geo:1,2;", "geo:1,2;u=1;u=2", "geo:1,2;u", "geo:1,2;u=-3", "geo:1,2;x=",
            "geo:1," + String(repeating: "1", count: 33), "geo:1,2;" + String(repeating: "a", count: 520),
        ]

        // Act
        let refusals = texts.map(Self.refusal)

        // Assert
        #expect(refusals == [.notGeo] + Array(repeating: .malformed, count: texts.count - 1))
    }

    /// A latitude past a pole, a longitude past the antimeridian, an uncertainty wider than half the equator and a
    /// reference system other than WGS-84 (or `crs` not first) are refused.
    @Test func absurdPositionsAreRefused() {
        // Arrange
        let texts = ["geo:91,0", "geo:0,-180.5", "geo:0,0;u=20037510", "geo:0,0;crs=moon-2011", "geo:0,0;u=3;crs=wgs84"]

        // Act
        let refusals = texts.map(Self.refusal)

        // Assert
        #expect(
            refusals == [
                .outOfRange(.latitudeOutOfRange), .outOfRange(.longitudeOutOfRange), .outOfRange(.uncertaintyOutOfRange), .otherReferenceSystem,
                .otherReferenceSystem,
            ])
    }

    /// A URI this app writes is read back to the same position.
    @Test func ownURIsAreReadBack() throws {
        // Arrange
        let geo = try GeoURI(latitude: 48.137154, longitude: 11.576124, altitude: .meters(519.25), uncertainty: .meters(4.5))

        // Act
        let read = try GeoURI(reading: geo.text)

        // Assert
        #expect(read == geo)
    }

    /// Why `text` was refused, nil when it was read.
    static func refusal(_ text: String) -> GeoURIReadingError? {
        do throws(GeoURIReadingError) {
            _ = try GeoURI(reading: text)
            return nil
        } catch {
            return error
        }
    }
}
