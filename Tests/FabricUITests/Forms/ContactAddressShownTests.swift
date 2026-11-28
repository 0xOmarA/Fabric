import Testing

@testable import FabricUI

/// Account Information's email and phone card shows a phone number grouped as people write it, after its "+" and its
/// country's calling code (V1N-5: "447700900123" printed raw, then "+447700900123" in one run); an email stays as it is,
/// and an address of no known kind is left alone.
@MainActor
struct ContactAddressShownTests {
    @Test func aPhoneNumberShowsGroupedAfterItsCountryCodeAndAnEmailStaysAsItIs() {
        // Arrange
        let email = "ada@example.org"

        // Act
        let shown = (
            AccountFormCopy.shown("447700900123", kind: .phone), AccountFormCopy.shown("+447700900123", kind: .phone),
            AccountFormCopy.shown("12025550123", kind: .phone), AccountFormCopy.shown("4915123456789", kind: .phone),
            AccountFormCopy.shown(email, kind: .email), AccountFormCopy.shown("447700900123", kind: nil)
        )

        // Assert
        #expect(shown.0 == "+44 7700 900 123")
        #expect(shown.1 == "+44 7700 900 123")
        #expect(shown.2 == "+1 202 555 0123")
        #expect(shown.3 == "+49 15 123 456 789")
        #expect(shown.4 == email)
        #expect(shown.5 == "447700900123")
    }
}
