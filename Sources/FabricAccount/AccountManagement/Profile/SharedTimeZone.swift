package import Foundation

/// The time zone a user shares in their profile (`m.tz`, v1.16 `profile.yaml`; owner decision 7): an IANA time zone
/// name, which a person's details show as that person's local time. Display never depends on the reader's own server:
/// whatever the profile carries is read (owner decision 15 gates only what Fabric offers to change).
///
/// ```swift
/// if case .shared(let zone) = SharedTimeZone(profileValue: response.mTz) { details.showLocalTime(in: zone) }
/// ```
package enum SharedTimeZone: Sendable, Equatable {
    /// The user shares this time zone.
    case shared(TimeZone)
    /// The profile names no time zone.
    case notShared
    /// The profile names a time zone this Mac does not know (not an IANA name), kept as written.
    case unrecognized(String)

    /// The time zone of a profile's `m.tz` value.
    package init(profileValue: String?) {
        guard let value = profileValue, !value.isEmpty else {
            self = .notShared
            return
        }
        guard let zone = TimeZone(identifier: value), zone.identifier == value || TimeZone.knownTimeZoneIdentifiers.contains(value) else {
            self = .unrecognized(value)
            return
        }
        self = .shared(zone)
    }

    /// The user's wall-clock time at `instant`, in `calendar` (whose own time zone is ignored); none when the profile
    /// shares no known time zone.
    package func localTime(at instant: Date, calendar: Calendar) -> DateComponents? {
        guard case .shared(let zone) = self else {
            return nil
        }
        return calendar.dateComponents(in: zone, from: instant)
    }
}
