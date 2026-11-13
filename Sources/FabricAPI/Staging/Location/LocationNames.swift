/// Which metadata names say where something was (ES 1.5.7): the one list both the picture rewrite (which removes these
/// properties) and `LocationCheck` (which refuses a file that still has them) go by.
///
/// A name is judged by its local part, whatever prefix a file binds its namespace to: coordinates are any name that
/// starts with "gps" or contains "latitude" or "longitude" (EXIF's `exif:GPS…` in XMP, a drone maker's
/// `drone-dji:GpsLatitude`), and a place is one of IPTC's and Photoshop's names for a city, a region, a country, a
/// sublocation or the creator's postal address. `GPSVersionID` alone says nothing about where.
package enum LocationNames {
    /// The exact local names that name a place.
    static let places: Set<String> = [
        "City", "State", "Country", "CountryCode", "CountryName", "Location", "Sublocation", "ProvinceState", "ProvinceName",
        "WorldRegion", "LocationCreated", "LocationShown", "LocationName", "LocationId", "CiAdrCity", "CiAdrCtry", "CiAdrRegion",
        "CiAdrPcode", "CiAdrExtadr",
    ]

    /// What `localName` says about a location, or nil when it is not a location's name.
    package static func kind(of localName: some StringProtocol) -> LocationKind? {
        if places.contains(String(localName)) {
            return .place
        }
        let lowered = localName.lowercased()
        if lowered == "gpsversionid" {
            return nil
        }
        if lowered.hasPrefix("gps") || lowered.contains("latitude") || lowered.contains("longitude") {
            return .coordinates
        }
        return nil
    }

    /// Whether an XMP path such as `Iptc4xmpExt:LocationShown[1]/Iptc4xmpExt:City` names a location at any step, and
    /// the path up to and including the first step that does.
    package static func locationPrefix(of path: String) -> String? {
        var kept: [Substring] = []
        for step in path.split(separator: "/") {
            kept.append(step)
            let name = step.split(separator: "[").first ?? step
            let local = name.split(separator: ":").last ?? name
            if kind(of: local) != nil {
                return kept.joined(separator: "/")
            }
        }
        return nil
    }
}

/// Coordinates or a place's name.
package enum LocationKind: String, Sendable, Hashable {
    /// A position: latitude, longitude, altitude, any GPS field.
    case coordinates
    /// A place by name: city, region, country, sublocation, address.
    case place
}
