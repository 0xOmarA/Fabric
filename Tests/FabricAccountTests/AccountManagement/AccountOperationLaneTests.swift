import FabricAccount
import FabricWork
import Testing

/// Which serial lane each account operation runs in (row K11, 2026-11-18). An operation that asks for authentication or
/// that changes the account's own standing (removing devices, the password, deactivation, signing out everywhere, the
/// administrative contact) stays in `.serial(.accountSecurity)`, with this Mac's identity operations. Everything that
/// needs neither runs in a lane of its own, so it never waits behind an identity upload that waits for the person or
/// that the server keeps refusing: the profile's edits and picture, device renames, and a server administrator's locks
/// and suspensions.
struct AccountOperationLaneTests {
    /// The operations that stay with the identity, each in the account-security lane and declaring only it.
    @Test func operationsThatAskForAuthenticationStayInTheAccountSecurityLane() {
        // Arrange
        let expected = LaneKey.accountSecurity

        // Act
        let lanes = [
            DeleteDevicesOperation.lane, ChangePasswordOperation.lane, DeactivateAccountOperation.lane, LogoutAllOperation.lane,
            AdministrativeContactOperation.lane,
        ]
        let permitted = AccountOperationKind<DeleteDevicesOperation>.permittedLanes

        // Assert
        #expect(lanes == Array(repeating: expected, count: 5))
        #expect(permitted == [expected.kind])
    }

    /// The operations that need neither authentication nor the identity, each in its own lane, which its kind declares
    /// alone, and none of them the account-security lane.
    @Test func operationsThatNeedNoAuthenticationNeverShareTheIdentitysLane() {
        // Arrange
        let expected: [LaneKey] = [.profile, .deviceRenames, .administration]

        // Act
        let lanes = [ProfileEditOperation.lane, RenameDeviceOperation.lane, AdminModerationOperation.lane]
        let permitted = [
            AccountOperationKind<ProfileEditOperation>.permittedLanes, AccountOperationKind<RenameDeviceOperation>.permittedLanes,
            AccountOperationKind<AdminModerationOperation>.permittedLanes,
        ]
        let photo = ProfilePhotoKind.permittedLanes

        // Assert
        #expect(lanes == expected)
        #expect(permitted == expected.map { Set([$0.kind]) })
        #expect(photo == [.profile])
    }

    /// The new lanes keep their stored names, which a newer build must read back, and are user-interactive like the
    /// account-security lane (a failed head shows with Retry; none of their kinds parks).
    @Test func theNewLanesStoreTheirNamesAndAreUserInteractive() throws {
        // Arrange
        let keys: [LaneKey] = [.profile, .deviceRenames, .administration]

        // Act
        let stored = keys.map(\.encoded)
        let decoded = try stored.map(LaneKey.init(encoded:))

        // Assert
        #expect(decoded == keys)
        #expect(keys.map(\.laneClass) == [.userInteractive, .userInteractive, .userInteractive])
        #expect(stored == [#"["profile"]"#, #"["deviceRenames"]"#, #"["administration"]"#])
    }
}
