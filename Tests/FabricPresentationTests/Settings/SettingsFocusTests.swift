import FabricCore
import FabricPresentation
import Testing

/// A destination's focus request (3.24, `settingsDestinationsLandOnTheirRow`) ends when the row it names answers,
/// whether or not the row could take the focus, so a request the row could not take never lands on a row shown later.
@MainActor
struct SettingsFocusTests {
    /// The profile menu's Status… while Show when I'm online is off: the disabled Status field claims the request
    /// without the focus, and the request is gone, so the next account's Status field does not take it; an enabled field
    /// takes it, and a row the request does not name leaves it.
    @Test func statusFieldEndsTheRequestItCannotTake() throws {
        // Arrange
        let account = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let model = SettingsModel()
        model.open(.account(account, tab: .accountInformation), focus: .statusField, account: account)

        // Act
        let disabled = model.claimFocus(.statusField, available: false)
        let afterDisabled = model.focus
        let later = model.claimFocus(.statusField, available: true)
        model.open(.account(account, tab: .accountInformation), focus: .statusField, account: account)
        let enabled = model.claimFocus(.statusField, available: true)
        let afterEnabled = model.focus

        // Assert
        #expect(disabled == false)
        #expect(afterDisabled == nil)
        #expect(later == false)
        #expect(enabled == true)
        #expect(afterEnabled == nil)
    }
}
