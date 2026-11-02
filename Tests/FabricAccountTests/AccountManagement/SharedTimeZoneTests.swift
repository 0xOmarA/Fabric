import FabricAccount
import Foundation
import Testing

/// A profile's `m.tz` as a person's details read it (owner decision 7): an IANA name is that person's time zone, whose
/// wall-clock time is their local time; no value, an empty one or a name this Mac does not know shares nothing.
@Suite
struct SharedTimeZoneTests {
    /// `Asia/Tokyo` is shared, and 00:00 UTC is 09:00 there.
    @Test func ianaNameIsTheSharedTimeZoneAndGivesTheLocalTime() throws {
        // Arrange
        let instant = Date(timeIntervalSince1970: 1_700_006_400)
        let calendar = Calendar(identifier: .gregorian)

        // Act
        let shared = SharedTimeZone(profileValue: "Asia/Tokyo")
        let local = shared.localTime(at: instant, calendar: calendar)

        // Assert
        #expect(shared == .shared(try #require(TimeZone(identifier: "Asia/Tokyo"))))
        #expect(local?.hour == 9)
        #expect(local?.minute == 0)
    }

    /// No `m.tz`, an empty one and one that is no time zone name share no time zone and give no local time.
    @Test func missingEmptyAndUnknownValuesShareNothing() {
        // Arrange
        let values: [String?] = [nil, "", "Mars/Olympus_Mons"]

        // Act
        let shared = values.map(SharedTimeZone.init(profileValue:))
        let local = shared.map { $0.localTime(at: Date(timeIntervalSince1970: 0), calendar: Calendar(identifier: .gregorian)) }

        // Assert
        #expect(shared == [.notShared, .notShared, .unrecognized("Mars/Olympus_Mons")])
        #expect(local.allSatisfy { $0 == nil })
    }
}
