import FabricCore
import Foundation
import Testing

import FabricStrings

/// Choosing between a translation and the base string (ES 1.8.13, C104, I18N-05).
struct L10nResolverTests {
    /// A resolver with no translations, so every string renders from its base.
    private let base = L10nResolver(translations: [:])

    /// C104: a translation that cannot be formatted safely is dropped and its key renders from the base,
    /// while a sound translation in the same table is used.
    @Test func brokenTranslationFallsBackToBase() {
        // Arrange
        let table = [
            "roomSummary": "Nouveaux messages : %2$d",
            "inviteBody": "%1$s vos a invité",
            "verificationRequestUser": "%1$@ et %2$@ veulent vérifier",
            "previewEmote": "%1$d %2$@",
            "responseNotSent": "   ",
            "previewImage": "Photo (fr)",
            "noSuchKey": "ignored",
        ]
        let resolver = L10nResolver(translations: table)
        let name = UserText("Ada")

        // Act
        let rendered = [
            L10n.roomSummary(room: name, count: 3, resolver: resolver),
            L10n.inviteBody(inviter: name, resolver: resolver),
            L10n.verificationRequestUser(requester: name, resolver: resolver),
            L10n.previewEmote(sender: name, action: name, resolver: resolver),
            L10n.responseNotSent(resolver: resolver),
            L10n.previewImage(resolver: resolver),
        ]

        // Assert
        let ada = StringsFixtures.isolated("Ada")
        #expect(
            rendered == [
                "New messages in \(ada): 3",
                "\(ada) invited you to join",
                "\(ada) wants to verify",
                "* \(ada) \(ada)",
                "Your reply was not sent. Open Fabric to send it again.",
                "Photo (fr)",
            ])
        #expect(
            resolver.rejections == [
                L10nRejection(key: .inviteBody, reason: .unparsable(.unsupportedSpecifier("1$s vo"))),
                L10nRejection(key: .previewEmote, reason: .placeholdersDiffer),
                L10nRejection(key: .responseNotSent, reason: .blank),
                L10nRejection(key: .roomSummary, reason: .placeholdersDiffer),
                L10nRejection(key: .verificationRequestUser, reason: .placeholdersDiffer),
            ])
    }

    /// A translation may move placeholders around, since they are positional.
    @Test func translationThatReordersPlaceholdersIsUsed() {
        // Arrange
        let resolver = L10nResolver(translations: ["roomSummary": "%2$d neue in %1$@"])

        // Act
        let text = L10n.roomSummary(room: UserText("Ops"), count: 4, resolver: resolver)

        // Assert
        #expect(text == "4 neue in \(StringsFixtures.isolated("Ops"))")
        #expect(resolver.rejections == [])
    }

    /// A key a translation does not have renders from the base, silently.
    @Test func keyMissingFromATranslationRendersFromTheBase() {
        // Arrange
        let resolver = L10nResolver(translations: ["previewImage": "Foto"])

        // Act
        let text = L10n.previewVideo(resolver: resolver)

        // Assert
        #expect(text == "Video")
        #expect(resolver.rejections == [])
    }

    /// I18N-05: a bundle that does not offer the user's language gives the base strings, and one that
    /// does gives its translations.
    @Test func missingLocaleFallsBackToBase() throws {
        // Arrange
        let directory = try StringsFixtures.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let german = StringsFixtures.stringsFileText(["previewImage": "Foto"])
        let bundle = try StringsFixtures.bundle(in: directory, tables: ["de": german])

        // Act
        let french = L10nResolver(bundle: bundle, preferredLanguages: ["fr"])
        let preferringGerman = L10nResolver(bundle: bundle, preferredLanguages: ["de"])

        // Assert
        #expect(L10n.previewImage(resolver: french) == "Photo")
        #expect(L10n.previewImage(resolver: preferringGerman) == "Foto")
    }

    /// A strings file that cannot be parsed never reaches the user as a missing string.
    @Test func unreadableTableInABundleFallsBackToBase() throws {
        // Arrange
        let directory = try StringsFixtures.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = try StringsFixtures.bundle(in: directory, tables: ["de": "\"previewImage\" = \"unterminated"])

        // Act
        let resolver = L10nResolver(bundle: bundle, preferredLanguages: ["de"])

        // Assert
        #expect(L10n.previewImage(resolver: resolver) == "Photo")
    }

    /// A strings file holding something other than a table of text fails with the matching error.
    @Test func tableThatIsNotAStringDictionaryIsRefused() throws {
        // Arrange
        let directory = try StringsFixtures.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "Localizable.strings")
        try "{ \"previewImage\" = (\"a\", \"b\"); }".write(to: url, atomically: true, encoding: .utf8)

        // Act
        let read = { try L10nTable.contents(of: url) }

        // Assert
        #expect(throws: L10nTableError.notATextTable, performing: read)
    }

    /// A missing file fails as unreadable rather than yielding an empty table.
    @Test func missingTableFileIsReportedAsUnreadable() throws {
        // Arrange
        let url = try StringsFixtures.scratchDirectory().appending(path: "absent.strings")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        // Act
        let read = { try L10nTable.contents(of: url) }

        // Assert
        #expect(throws: L10nTableError.unreadable, performing: read)
    }
}
