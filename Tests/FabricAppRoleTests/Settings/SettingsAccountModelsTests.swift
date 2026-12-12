import FabricAPI
import FabricAccount
import FabricCore
import FabricMedia
import FabricPresentation
import FabricUI
import FabricWork
import Foundation
import Testing

@testable import FabricAppRole

/// What an account's Settings forms make of the server's answers (DESIGN.md 3.24.1, 3.24.2, 3.24.6): how the password
/// changes, how the Change Password sheet ends, and the line a failed write or block leaves under its row.
@MainActor
struct SettingsAccountModelsTests {
    /// A legacy server that allows it offers Change Password…, drawn disabled until the server's facts were read; OAuth
    /// offers the account page or says it has none; a server that refuses it manages the password.
    @Test func passwordRowFollowsTheServer() throws {
        // Arrange
        let page = try #require(URL(string: "https://account.example.org"))

        // Act
        let offers = [
            SettingsAccountModels.passwordOffer(.native), SettingsAccountModels.passwordOffer(.unknown), SettingsAccountModels.passwordOffer(.accountPage(page)),
            SettingsAccountModels.passwordOffer(.notOffered(.noAccountManagementPage)), SettingsAccountModels.passwordOffer(.notOffered(.capability(.changePassword))),
            SettingsAccountModels.passwordOffer(.needsFullAccount),
        ]

        // Assert
        #expect(offers == [.change, .unknown, .accountPage, .noAccountPage, .managed, nil])
    }

    /// The Change Password sheet ends "changed", names a weak password's missing parts or the server's refusal under New
    /// Password, keeps its fields after the user cancelled the server's step, and closes when the account page took over.
    @Test func changePasswordSheetSaysEveryEnd() throws {
        // Arrange
        let shortfall = try #require(PasswordShortfall([.digit, .symbol]))
        let page = try #require(URL(string: "https://account.example.org"))

        // Act
        let changed = SettingsAccountModels.passwordSheet(after: .changed, server: "example.org")
        let weak = SettingsAccountModels.passwordSheet(after: .tooWeak(shortfall), server: "example.org")
        let refused = SettingsAccountModels.passwordSheet(after: .refusedAsWeakByServer, server: "example.org")
        let cancelled = SettingsAccountModels.passwordSheet(after: .cancelled, server: "example.org")
        let opened = SettingsAccountModels.passwordSheet(after: .openedAccountPage(page), server: "example.org")
        let unknown = SettingsAccountModels.passwordSheet(after: .serverFactsUnknown, server: "example.org")

        // Assert
        #expect(changed == .changed)
        #expect(weak == .editing(newPassword: "Add a number and a symbol.", other: nil))
        #expect(refused == .editing(newPassword: "example.org says this password is too weak.", other: nil))
        #expect(cancelled == .editing(newPassword: nil, other: nil))
        #expect(opened == nil)
        #expect(unknown == .editing(newPassword: nil, other: AccountFormCopy.passwordFailed))
    }

    /// A refused password change says why under the buttons, as the profile rows do (C-426), and a run with no reason
    /// to name keeps the plain sentence.
    @Test func aRefusedPasswordChangeSaysWhy() throws {
        // Arrange
        let refusal = PasswordChangeOutcome.ended(.ended(.failed(.rejected(try ErrorCode("M_FORBIDDEN")))))
        let noAnswer = PasswordChangeOutcome.ended(.interrupted(.mayHaveLeft))
        let queued = PasswordChangeOutcome.ended(.interrupted(.held(.queued)))

        // Act
        let refused = SettingsAccountModels.passwordSheet(after: refusal, server: "example.org")
        let unanswered = SettingsAccountModels.passwordSheet(after: noAnswer, server: "example.org")
        let held = SettingsAccountModels.passwordSheet(after: queued, server: "example.org")

        // Assert
        #expect(refused == .editing(newPassword: nil, other: AccountFormCopy.passwordFailed + " " + AuthCopy.connection(.refused(.forbidden))))
        #expect(unanswered == .editing(newPassword: nil, other: AccountFormCopy.passwordFailed + " " + AuthCopy.connection(.noAnswer)))
        #expect(held == .editing(newPassword: nil, other: AccountFormCopy.passwordFailed))
    }

    /// A failed write leaves a line under its row: a connection failure with Try Again repeating it, a refusal by the
    /// server without, and nothing once a write succeeded.
    @Test func failedWritesSayWhyUnderTheirRow() {
        // Arrange
        let retry = AccountFormAction.setName("Ava Chen")

        // Act
        let offline = SettingsAccountModels.failure(of: .failed(.offline), row: .name, retry: retry, server: "example.org", attempt: 1)
        let managed = SettingsAccountModels.failure(of: .notPermittedByServer(.capability(.changePassword)), row: .name, retry: retry, server: "example.org", attempt: 2)
        let done = SettingsAccountModels.failure(of: .done, row: .name, retry: retry, server: "example.org", attempt: 3)
        let presence = SettingsAccountModels.failure(of: .notRecorded(.diskFull), row: .showOnline, retry: .showOnline(false), attempt: 4)
        let tooLong = SettingsAccountModels.failure(of: .invalidStatus, row: .status, retry: .setStatus("x"), attempt: 5)
        let recorded = SettingsAccountModels.failure(of: .recorded, row: .status, retry: .setStatus("x"), attempt: 6)

        // Assert
        #expect(offline == AccountFormFailure(row: .name, sentence: AccountFormCopy.nameFailed + " " + AuthCopy.connection(.offline), retry: retry, attempt: 1))
        #expect(managed == AccountFormFailure(row: .name, sentence: AccountFormCopy.nameManaged("example.org"), retry: nil, attempt: 2))
        #expect(done == nil)
        #expect(presence == AccountFormFailure(row: .showOnline, sentence: AccountFormCopy.showOnlineFailed, retry: .showOnline(false), attempt: 4))
        #expect(tooLong?.retry == nil)
        #expect(tooLong?.sentence == "Use 256 characters or fewer.")
        #expect(recorded == nil)
    }

    /// The profile photo's menu follows the server (3.24.1): Choose Photo… where the server lets the photo change,
    /// Remove Photo besides only while there is a photo and the server removes fields (v1.16), the managed line only
    /// once the server said it manages the photo, and nothing for a guest or while the facts are unread.
    @Test func photoMenuFollowsTheProfileFieldsCapability() throws {
        // Arrange
        let photo = OwnProfileState.loaded(OwnProfile(displayName: "Ava Chen", avatar: try MxcUri("mxc://example.org/ava"), timeZone: .notShared))
        let none = OwnProfileState.loaded(OwnProfile(displayName: "Ava Chen", avatar: nil, timeZone: .notShared))

        // Act
        let withPhoto = SettingsAccountModels.photoOffer(.editable(.offered), profile: photo, guest: false)
        let withoutPhoto = SettingsAccountModels.photoOffer(.editable(.offered), profile: none, guest: false)
        let olderServer = SettingsAccountModels.photoOffer(.editable(.notOffered), profile: photo, guest: false)
        let managed = SettingsAccountModels.photoOffer(.managedByServer(.capability(.profileFields)), profile: photo, guest: false)
        let unread = SettingsAccountModels.photoOffer(.unknown, profile: .notLoaded, guest: false)
        let guest = SettingsAccountModels.photoOffer(.editable(.offered), profile: photo, guest: true)

        // Assert
        #expect(withPhoto == PhotoOffer(editable: true, managed: false, removable: true))
        #expect(withoutPhoto == PhotoOffer(editable: true, managed: false, removable: false))
        #expect(olderServer == PhotoOffer(editable: true, managed: false, removable: false))
        #expect(managed == PhotoOffer(editable: false, managed: true, removable: false))
        #expect(unread == PhotoOffer(editable: false, managed: false, removable: false))
        #expect(guest == PhotoOffer(editable: false, managed: false, removable: false))
    }

    /// A photo write that failed says why under the photo: too large for the server's upload limit or not a picture
    /// without Try Again, a server that manages the photo, a connection failure with Try Again.
    @Test func failedPhotoWritesSayWhyUnderThePhoto() throws {
        // Arrange
        let retry = AccountFormAction.savePhoto(.whole)

        // Act
        let tooLarge = SettingsAccountModels.failure(of: .tooLarge, row: .photo, retry: retry, server: "example.org", attempt: 1)
        let unreadable = SettingsAccountModels.failure(of: .unreadableImage, row: .photo, retry: retry, server: "example.org", attempt: 2)
        let managed = SettingsAccountModels.failure(of: .notPermittedByServer(.capability(.profileFields)), row: .photo, retry: retry, server: "example.org", attempt: 3)
        let offline = SettingsAccountModels.failure(of: .failed(.offline), row: .photo, retry: retry, server: "example.org", attempt: 4)

        // Assert
        #expect(tooLarge == AccountFormFailure(row: .photo, sentence: "This photo is larger than example.org accepts.", retry: nil, attempt: 1))
        #expect(unreadable == AccountFormFailure(row: .photo, sentence: AccountFormCopy.photoUnreadable, retry: nil, attempt: 2))
        #expect(managed == AccountFormFailure(row: .photo, sentence: "example.org manages your photo.", retry: nil, attempt: 3))
        #expect(offline == AccountFormFailure(row: .photo, sentence: AccountFormCopy.photoFailed + " " + AuthCopy.connection(.offline), retry: retry, attempt: 4))
    }

    /// A block or unblock that could not be recorded says so with Try Again; one refused for the account's own user or a
    /// guest says why without it; a recorded one says nothing.
    @Test func blockFailuresSayWhy() {
        // Arrange
        let unblock = PrivacyAction.unblock("@ben:example.org")

        // Act
        let failed = SettingsAccountModels.blockFailure(of: .failed, action: unblock, sentence: PrivacyCopy.unblockFailed("@ben:example.org"))
        let own = SettingsAccountModels.blockFailure(of: .refusedOwnUser, action: unblock, sentence: "")
        let guest = SettingsAccountModels.blockFailure(of: .needsFullAccount, action: unblock, sentence: "")
        let recorded = SettingsAccountModels.blockFailure(of: .recorded, action: unblock, sentence: "")

        // Assert
        #expect(failed == BlockFailure(sentence: "Fabric couldn't unblock @ben:example.org.", retry: unblock))
        #expect(own == BlockFailure(sentence: PrivacyCopy.blockSelf, retry: nil))
        #expect(guest == BlockFailure(sentence: PrivacyCopy.blockNeedsFullAccount, retry: nil))
        #expect(recorded == nil)
    }
}
