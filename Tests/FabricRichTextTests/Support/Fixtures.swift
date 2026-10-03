import FabricCore

@testable import FabricRichText

/// Shared values of the rich-text tests.
enum Fixtures {
    /// A vocabulary whose words are easy to spot in projections.
    static let vocabulary = ProjectionVocabulary(
        spoiler: "[spoiler]", hiddenSpoiler: "[hidden spoiler]", quote: "[quote]", codeBlock: "[code]", listItem: "[item]")

    /// A vocabulary that inserts empty structure lines and the same word for both spoiler forms, so the
    /// accessibility text reduces to the lines every surface shares.
    static let neutralVocabulary = ProjectionVocabulary(spoiler: "[s]", hiddenSpoiler: "[s]", quote: "", codeBlock: "", listItem: "")

    /// The projection of `document` for `purpose`, revealed for comparison.
    static func project(_ document: RichDocument, _ purpose: ProjectionPurpose, names: some MentionNameLookup = NoMentionNames()) -> String {
        PlainProjection.text(of: document, for: purpose, names: names).revealForDisplay()
    }
}

/// A name lookup over a fixed table, standing in for DC's member store.
struct TableMentionNames: MentionNameLookup {
    /// Display names by user ID text.
    let users: [String: String]

    /// The name of a mentioned user, when listed.
    func name(for target: MentionTarget) -> MentionName {
        guard case .user(let user) = target, let name = users[user.rawValue] else {
            return .unknown
        }
        return .known(UserText(name))
    }
}
