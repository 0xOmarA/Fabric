import FabricCore
@testable import FabricNotify
import FabricStringsBase
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The payload a notification carries at each of the three preview levels (DESIGN.md 3.27, C-229), recorded without
/// posting anything or asking for any permission: every notification text of `NotificationRenderingTests.texts` as
/// `NotificationText.shown(at:account:)` keeps it at Full, Sender Only and Hidden, rendered to its title, subtitle and
/// body and written as one table, `notification-payloads.md`, into the scratch folder, or into the folder
/// `FABRIC_NOTIFICATION_MATRIX` names, for a review to read beside the renders.
@Suite(.scratchDirectory)
struct NotificationPayloadMatrixTests {
    /// The words of a preview that the Sender Only and Hidden levels must never carry.
    static let previewWords = ["hello", "waves", "Lunch?", "report.pdf"]

    /// Hidden says the account's activity alone for every text; Sender Only keeps a message's room and sender and drops
    /// every preview word; Full keeps the preview; the table holds one row per text and level.
    @Test func everyTextAtEveryPreviewLevelIsRecorded() throws {
        // Arrange
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        let account = NotificationRenderingTests.me
        let levels: [(String, NotificationPrivacy)] = [("Full", .full), ("Sender Only", .senderOnly), ("Hidden", .hidden)]

        // Act
        var rows: [(level: String, text: NotificationText, shown: RenderedNotificationText)] = []
        for (name, level) in levels {
            for text in NotificationRenderingTests.texts {
                rows.append((name, text, renderer.render(text.shown(at: level, account: account))))
            }
        }
        let table = Self.table(rows.map { ($0.level, "\($0.text)", $0.shown) })
        let url = try Self.folder().appending(path: "notification-payloads.md")
        try table.write(to: url, atomically: true, encoding: .utf8)
        let activity = renderer.render(.activity(account))
        let hidden = rows.filter { $0.level == "Hidden" }.map(\.shown)
        let senderOnly = rows.filter { $0.level == "Sender Only" }.map(\.shown)
        let full = rows.filter { $0.level == "Full" }.map(\.shown)

        // Assert
        #expect(rows.count == NotificationRenderingTests.texts.count * 3)
        #expect(hidden.allSatisfy { $0 == activity })
        #expect(senderOnly.allSatisfy { shown in !Self.previewWords.contains { Self.words(of: shown).contains($0) } })
        #expect(full.contains { Self.words(of: $0).contains("hello") })
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    /// The title, subtitle and body of `shown` as one string, the bidirectional isolates around names removed.
    static func words(of shown: RenderedNotificationText) -> String {
        [shown.title, shown.subtitle ?? "", shown.body].joined(separator: "\n").filter { $0 != "\u{2068}" && $0 != "\u{2069}" }
    }

    /// The Markdown table of `rows`: level, text case, title, subtitle and body, line breaks shown as `⏎`.
    static func table(_ rows: [(String, String, RenderedNotificationText)]) -> String {
        func cell(_ text: String) -> String {
            text.replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "|", with: "\\|")
        }
        let lines = rows.map { level, text, shown in
            "| \(level) | \(cell(text)) | \(cell(shown.title)) | \(cell(shown.subtitle ?? "")) | \(cell(shown.body)) |"
        }
        return (["| Level | Text | Title | Subtitle | Body |", "| --- | --- | --- | --- | --- |"] + lines).joined(separator: "\n") + "\n"
    }

    /// Where the table goes: the folder `FABRIC_NOTIFICATION_MATRIX` names, else a new scratch folder.
    static func folder() throws -> URL {
        if let root = ProcessInfo.processInfo.environment["FABRIC_NOTIFICATION_MATRIX"], !root.isEmpty {
            let url = URL(filePath: root, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return try TestScratch.newFolder(named: "notification-payloads")
    }
}
