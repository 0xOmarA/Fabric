import FabricAccount
import FabricAppRole
import Testing

/// Two small decisions of the account panes (3.24.2, 3.24.6): which answer of the ignore list's out-of-order reads is
/// shown, and what Change Password's Continue sends.
struct SettingsRequestTests {
    /// The ignore list is read at every account-data change and after every block or unblock, and the reads can finish
    /// out of order: the second read's answer is shown, then the first read's older answer is dropped, so a person just
    /// unblocked is not shown as blocked again; a read started after both is shown.
    @Test func olderBlockedListReadsGiveWayToNewerOnes() {
        // Arrange
        var order = ReadOrder()
        let first = order.begin()
        let second = order.begin()

        // Act
        let secondShown = order.admits(second)
        let firstShown = order.admits(first)
        let third = order.begin()
        let thirdShown = order.admits(third)

        // Assert
        #expect(secondShown)
        #expect(!firstShown)
        #expect(thirdShown)
    }

    /// `changePasswordSendsLogoutDevicesOnlyWhenChecked`: the checkbox off keeps the other sessions (`logout_devices`
    /// false) and on signs them out; an empty Current Password is sent as none, so the server's own stage asks for it.
    @Test func changePasswordSendsLogoutDevicesOnlyWhenChecked() {
        // Arrange
        let fields: [(String, Bool)] = [("", false), ("hunter2", true)]

        // Act
        let requests = fields.map { PasswordChangeRequest(current: $0.0, signOutOthers: $0.1) }

        // Assert
        #expect(requests.map(\.current) == [nil, "hunter2"])
        #expect(requests.map(\.otherSessions) == [.keep, .signOut])
    }
}
