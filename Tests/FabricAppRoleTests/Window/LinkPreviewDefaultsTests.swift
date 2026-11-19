import FabricAppRole
import FabricMedia
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The link preview setting the running app reads from its user defaults (`DefaultsWindowPreferences`, ES 1.5.8): with
/// nothing stored, previews show in unencrypted conversations; encrypted conversations never preview, so a value an
/// older build kept for "Also in encrypted conversations" is ignored and dropped (fourth audit S-C4). The defaults read
/// here are a domain of the test's scratch folder (`TestScratch.newDefaultsDomain`), so nothing reaches
/// `~/Library/Preferences`, which the tests check.
@MainActor
@Suite(.scratchDirectory)
struct LinkPreviewDefaultsTests {
    /// A stored value of "Show link previews", and what it reads as.
    struct Stored: Sendable, CustomTestStringConvertible {
        /// What the case shows.
        let testDescription: String
        /// `FabricLinkPreviewsShown`.
        let shown: StoredValue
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
        Stored(testDescription: "nothing stored", shown: .none, expected: LinkPreviewSettings(shown: .on)),
        Stored(testDescription: "previews turned off", shown: .bool(false), expected: LinkPreviewSettings(shown: .off)),
        Stored(testDescription: "previews stored on", shown: .bool(true), expected: LinkPreviewSettings(shown: .on)),
        Stored(testDescription: "text stored", shown: .text("NO"), expected: LinkPreviewSettings(shown: .on)),
    ]

    /// Each stored value reads as the setting it stands for.
    @Test(arguments: cases)
    func storedLinkPreviewValuesReadAsTheyWereMade(_ stored: Stored) {
        // Arrange
        let shown = stored.shown.object

        // Act
        let read = LinkPreviewSettings(storedShown: shown)

        // Assert
        #expect(read == stored.expected)
    }

    /// An older build's "Also in encrypted conversations" stored on is ignored and dropped when the preferences open: the
    /// settings read are the defaults and the old value is gone from the domain.
    @Test func anOlderBuildsEncryptedPreviewValueIsIgnoredAndDropped() throws {
        // Arrange
        let domain = try TestScratch.newDefaultsDomain(named: "link-previews-old")
        let defaults = try #require(UserDefaults(suiteName: domain))
        defaults.set(true, forKey: "FabricLinkPreviewsInEncryptedRooms")
        let preferences = try #require(FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first)
            .appending(path: "Preferences", directoryHint: .isDirectory)
        let before = try FileManager.default.contentsOfDirectory(atPath: preferences.path(percentEncoded: false))

        // Act
        let read = DefaultsWindowPreferences(defaults: defaults).linkPreviewSettings
        let left = defaults.object(forKey: "FabricLinkPreviewsInEncryptedRooms")
        let after = try FileManager.default.contentsOfDirectory(atPath: preferences.path(percentEncoded: false))

        // Assert
        #expect(read == .standard)
        #expect(left == nil)
        #expect(Set(after).subtracting(before).filter { $0.contains("link-previews") }.isEmpty)
    }

    /// The app's preferences over user defaults that hold nothing read the default: previews on.
    @Test func preferencesWithNothingStoredShowPreviews() throws {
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
        #expect(read == LinkPreviewSettings(shown: .on))
        #expect(!FileManager.default.fileExists(atPath: domain + ".plist"))
        #expect(Set(after).subtracting(before).filter { $0.contains("link-previews") }.isEmpty)
    }
}
