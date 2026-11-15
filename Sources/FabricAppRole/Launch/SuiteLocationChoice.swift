package import FabricCore
internal import FabricPlatform
package import FabricRuntime
internal import Foundation

/// Where the app reads this Mac's position for a location message: Core Location in every production bundle; in a suite
/// bundle never, since asking would show the system's permission prompt, which no test may raise. A suite bundle reads
/// `FABRIC_SUITE_LOCATION` instead (`AppLaunchOptions.read`):
///
/// | Value | The position |
/// |---|---|
/// | `<latitude>,<longitude>` or `<latitude>,<longitude>,<accuracy>` | that fix, within `accuracy` metres (35 when unstated) |
/// | `denied` | the user refused location, as System Settings can say |
/// | `unavailable` | location is allowed but no fix comes |
/// | unset, or anything else | location is restricted: nothing is read and the app says so |
///
/// ```swift
/// let source = options.location.source(time: time)
/// ```
nonisolated package enum SuiteLocationChoice: Sendable, Equatable {
    /// Core Location, which asks for permission the first time.
    case system
    /// A fixed answer for every fix (a suite bundle).
    case fixed(LocationFixOutcome)

    /// The environment variable a suite bundle reads.
    package static let variable = "FABRIC_SUITE_LOCATION"

    /// The choice a suite bundle makes from `value`, the variable's value: never Core Location.
    package init(suite value: String?) {
        guard let value else {
            self = .fixed(.refused(.restricted))
            return
        }
        switch value {
        case "denied":
            self = .fixed(.refused(.denied))
        case "unavailable":
            self = .fixed(.failed(.unavailable))
        default:
            self = .fixed(Self.fix(value).map(LocationFixOutcome.fix) ?? .refused(.restricted))
        }
    }

    /// The fix `value` writes as `<latitude>,<longitude>[,<accuracy>]`, with a latitude within ±90, a longitude within
    /// ±180 and a positive accuracy; `nil` otherwise.
    static func fix(_ value: String) -> LocationFix? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 || parts.count == 3, let latitude = parts[0], let longitude = parts[1], abs(latitude) <= 90, abs(longitude) <= 180 else {
            return nil
        }
        let accuracy = parts.count == 3 ? parts[2] : 35
        guard let accuracy, accuracy > 0 else {
            return nil
        }
        return LocationFix(latitude: latitude, longitude: longitude, altitude: .unknown, accuracy: accuracy)
    }

    /// The source this choice reads positions from.
    package func source(time: TimeSource) -> any LocationSource {
        switch self {
        case .system: CoreLocationSource(time: time)
        case .fixed(let outcome): FixedLocationSource(outcome)
        }
    }
}
