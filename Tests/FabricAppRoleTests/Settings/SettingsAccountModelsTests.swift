import FabricAccount
import FabricCore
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
        #expect(recorded == nil)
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
