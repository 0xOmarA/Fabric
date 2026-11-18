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
        #expect(DeleteDevicesOperation.lane == .accountSecurity)
        #expect(ChangePasswordOperation.lane == .accountSecurity)
        #expect(DeactivateAccountOperation.lane == .accountSecurity)
        #expect(LogoutAllOperation.lane == .accountSecurity)
        #expect(AdministrativeContactOperation.lane == .accountSecurity)
        #expect(AccountOperationKind<DeleteDevicesOperation>.permittedLanes == [.accountSecurity])
    }

    /// The operations that need neither authentication nor the identity, each in its own lane, which its kind declares
    /// alone, and none of them the account-security lane.
    @Test func operationsThatNeedNoAuthenticationNeverShareTheIdentitysLane() {
        #expect(ProfileEditOperation.lane == .profile)
        #expect(RenameDeviceOperation.lane == .deviceRenames)
        #expect(AdminModerationOperation.lane == .administration)
        #expect(AccountOperationKind<ProfileEditOperation>.permittedLanes == [.profile])
        #expect(AccountOperationKind<RenameDeviceOperation>.permittedLanes == [.deviceRenames])
        #expect(AccountOperationKind<AdminModerationOperation>.permittedLanes == [.administration])
        #expect(ProfilePhotoKind.permittedLanes == [.profile])
    }

    /// The new lanes keep their stored names, which a newer build must read back, and are user-interactive like the
    /// account-security lane (a failed head shows with Retry; none of their kinds parks).
    @Test func theNewLanesStoreTheirNamesAndAreUserInteractive() throws {
        for key in [LaneKey.profile, .deviceRenames, .administration] {
            #expect(try LaneKey(encoded: key.encoded) == key)
            #expect(key.laneClass == .userInteractive)
        }
        #expect(LaneKey.deviceRenames.encoded == #"["deviceRenames"]"#)
        #expect(LaneKey.administration.encoded == #"["administration"]"#)
        #expect(LaneKey.profile.encoded == #"["profile"]"#)
    }
}
