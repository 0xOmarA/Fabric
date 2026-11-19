import FabricCore
import FabricE2EE
import Testing

@testable import FabricAppRole

/// The notice line a launch writes once per account (the lead's decision of 2026-11-17): whether the account has key
/// storage and whether this Mac holds its keys, in states only, so the owner's next log says why his history waits.
@MainActor
struct KeyStorageLaunchLineTests {
    /// An account without key storage on a verified Mac, and one whose Mac lacks the backup's key, read as such; the line
    /// is written once per account however often the overview is read, and not while the identity loads.
    @Test func theLineSaysTheStatesOncePerAccount() {
        // Arrange
        let account = "launch-line-\(Int.random(in: 0..<1_000_000))"
        let other = account + "-other"

        // Act
        let none = KeyStorageLaunchLine.text(identity: .verified, recovery: .loaded(.notConfigured), keys: .noSecretStorage)
        let lacking = KeyStorageLaunchLine.text(identity: .verified, recovery: .loaded(.configured), keys: .backupKeyNotHeld)
        let loading = KeyStorageLaunchLine.logOnce(account: account, identity: .loading, recovery: .notLoaded, keys: .loading)
        let first = KeyStorageLaunchLine.logOnce(account: account, identity: .verified, recovery: .loaded(.configured), keys: .consistent)
        let again = KeyStorageLaunchLine.logOnce(account: account, identity: .verified, recovery: .loaded(.configured), keys: .consistent)
        let another = KeyStorageLaunchLine.logOnce(account: other, identity: .verified, recovery: .loaded(.configured), keys: .consistent)

        // Assert
        #expect(none == "key storage at launch: none; this Mac's keys: not held (noSecretStorage); this Mac: verified")
        #expect(lacking == "key storage at launch: set up; this Mac's keys: not held (backupKeyNotHeld); this Mac: verified")
        #expect(!loading, "a line was written while the identity loads")
        #expect(first && !again, "the line was not written exactly once for the account")
        #expect(another, "another account's line was not written")
    }
}
