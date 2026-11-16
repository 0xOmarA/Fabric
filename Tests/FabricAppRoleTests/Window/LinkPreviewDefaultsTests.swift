import FabricAppRole
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The link preview settings the running app reads from its user defaults (`DefaultsWindowPreferences`, ES 1.5.8): with
/// nothing stored, previews show in unencrypted conversations only, so no link of an encrypted conversation goes to the
/// homeserver (which fetches the page from the site) until the person turns "Also in encrypted conversations" on. The
/// stored values are read by `LinkPreviewSettings(storedShown:storedInEncryptedRooms:)`; the defaults read here are a
/// domain of the test's scratch folder (`TestScratch.newDefaultsDomain`) that nothing is written to, so nothing reaches
/// `~/Library/Preferences` or the scratch folder, and the test checks both.
///
/// Breakage (third test-strength audit, A11): the encrypted switch read like the shown one (a missing value reading on),
/// and every link in every encrypted conversation is asked for with no setting changed.
@MainActor
@Suite(.scratchDirectory)
struct LinkPreviewDefaultsTests {
    /// A stored state of the two values, and what it reads as.
    struct Stored: Sendable, CustomTestStringConvertible {
        /// What the case shows.
        let testDescription: String
        /// `FabricLinkPreviewsShown`, nil when not stored.
        let shown: StoredValue
        /// `FabricLinkPreviewsInEncryptedRooms`, nil when not stored.
        let encrypted: StoredValue
        /// The settings read.
        let expected: LinkPreviewSettings
    }

    /// A value as user defaults may hold it.
    enum StoredValue: Sendable {
        /// Nothing stored.
        case none
        /// A Boolean, as this build writes it.
        case bool(Bool)
        /// Text, which no build writes.
        case text(String)

        /// The value as `UserDefaults.object(forKey:)` returns it.
        var object: Any? {
            switch self {
            case .none: nil
            case .bool(let value): NSNumber(value: value)
            case .text(let value): value as NSString
            }
        }
    }

    /// The cases.
    nonisolated static let cases = [
        Stored(testDescription: "nothing stored", shown: .none, encrypted: .none, expected: LinkPreviewSettings(shown: .on, inEncryptedRooms: .off)),
        Stored(testDescription: "previews turned off", shown: .bool(false), encrypted: .none, expected: LinkPreviewSettings(shown: .off, inEncryptedRooms: .off)),
        Stored(testDescription: "encrypted turned on", shown: .none, encrypted: .bool(true), expected: LinkPreviewSettings(shown: .on, inEncryptedRooms: .on)),
        Stored(testDescription: "both stored on", shown: .bool(true), encrypted: .bool(true), expected: LinkPreviewSettings(shown: .on, inEncryptedRooms: .on)),
        Stored(testDescription: "encrypted stored off", shown: .bool(true), encrypted: .bool(false), expected: LinkPreviewSettings(shown: .on, inEncryptedRooms: .off)),
        Stored(testDescription: "text stored", shown: .text("NO"), encrypted: .text("YES"), expected: LinkPreviewSettings(shown: .on, inEncryptedRooms: .off)),
    ]

    /// Each stored state reads as the settings it stands for, and nothing stored keeps encrypted conversations off.
    @Test(arguments: cases)
    func storedLinkPreviewValuesReadAsTheyWereMade(_ stored: Stored) {
        // Arrange
        let shown = stored.shown.object
        let encrypted = stored.encrypted.object

        // Act
        let read = LinkPreviewSettings(storedShown: shown, storedInEncryptedRooms: encrypted)

        // Assert
        #expect(read == stored.expected)
    }

    /// The app's preferences over user defaults that hold neither value read the defaults: previews on, and off in
    /// encrypted conversations.
    @Test func preferencesWithNothingStoredKeepEncryptedConversationsWithoutPreviews() throws {
        // Arrange
        let domain = try TestScratch.newDefaultsDomain(named: "link-previews")
        let defaults = try #require(UserDefaults(suiteName: domain))
        let preferences = try #require(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first)
            .appending(path: "Preferences", directoryHint: .isDirectory)
        let before = try FileManager.default.contentsOfDirectory(atPath: preferences.path(percentEncoded: false))

        // Act
        let read = DefaultsWindowPreferences(defaults: defaults).linkPreviewSettings
        let after = try FileManager.default.contentsOfDirectory(atPath: preferences.path(percentEncoded: false))

        // Assert
        #expect(read == LinkPreviewSettings(shown: .on, inEncryptedRooms: .off))
        #expect(!FileManager.default.fileExists(atPath: domain + ".plist"))
        #expect(Set(after).subtracting(before).filter { $0.contains("link-previews") }.isEmpty)
    }
}
