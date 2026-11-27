import Testing

@testable import FabricUI

/// Account Information's email and phone card shows a phone number as one, with its "+" before the international digits
/// the server lists (V1N-5: "447700900123" printed raw); an email, and a number already written with its "+", stay as
/// they are.
@MainActor
struct ContactAddressShownTests {
    @Test func aPhoneNumberShowsItsPlusAndAnEmailStaysAsItIs() {
        // Arrange
        let phone = "447700900123"
        let email = "ada@example.org"

        // Act
        let shown = (
            AccountFormCopy.shown(phone, kind: .phone), AccountFormCopy.shown("+447700900123", kind: .phone),
            AccountFormCopy.shown(email, kind: .email), AccountFormCopy.shown(phone, kind: nil)
        )

        // Assert
        #expect(shown.0 == "+447700900123")
        #expect(shown.1 == "+447700900123")
        #expect(shown.2 == email)
        #expect(shown.3 == phone)
    }
}
