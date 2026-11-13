import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `\(cases:)` (requirement 8, "Logging"; backbone 7.2): a value reaches a public log line as its shape alone, and what
/// the unified log shows in clear (`publicText`, what an export holds) never holds an identifier, a URL, text, a file
/// path or a byte, whatever the value carries.
@Suite(.scratchDirectory)
struct LogCasesTests {
    /// Case names, numbers and Booleans are in clear; identifiers hashed; text redacted; a URL hashed; a collection by
    /// its count; a struct by its type name; Foundation's errors by domain and code.
    @Test func aValueShowsItsCasesAndNumbersAndHidesWhatItCarries() throws {
        // Arrange
        let room = try RoomId("!planted-room-4Q:example.org")
        let values: [Any?] = [
            Shape.plain, Shape.counted(404, retry: true), Shape.about(room), Shape.said("planted server text 4Q"),
            Shape.fetched(URL(string: "https://planted.example/_matrix/rooms/!planted-room-4Q:example.org?access_token=planted")!),
            Shape.bytes(Array(repeating: 9, count: 16)), Shape.nested(.counted(7, retry: false)), Shape.boxed(Box(secret: "planted box 4Q")),
            NSError(domain: NSCocoaErrorDomain, code: 513, userInfo: [NSFilePathErrorKey: "/Users/planted-home-4Q/Library"]),
            Optional<Shape>.none,
        ]

        // Act
        let shown = values.map(LogCases.publicText(of:))

        // Assert
        #expect(
            shown == [
                "plain", "counted(404, retry: true)", "about(<mask.hash>)", "said(<private>)", "fetched(<mask.hash>)", "bytes([16])",
                "nested(counted(7, retry: false))", "boxed(Box)", "NSError(NSCocoaErrorDomain 513)", "nil",
            ])
        #expect(shown.allSatisfy { !$0.contains("planted") })
    }

    // The test reads `LogTap`, which exists in debug builds only (backbone 7.6); the report suites' release build
    // compiles this file without it.
    #if DEBUG
    /// An account folder that cannot be made (its account directory is read-only) logs the failure with its domain and
    /// code: the line's public text holds neither the path of the folder nor the home folder above it, which the
    /// error's description quotes.
    @Test func accountFolderFailureLogsNoPath() async throws {
        // Arrange
        let account = try TestScratch.newFolder(named: "planted-account-4Q")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: account.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: account.path(percentEncoded: false)) }
        let folder = AccountFolder(["planted-folder-4Q"], in: account)

        // Act
        let lines = await LogTap.listen { tap in
            #expect(throws: AccountFolderFailure.refused) { try folder.create(.standard) }
            return tap.records.filter { $0.category == .store && $0.text.hasPrefix("an account folder could not be created") }
        }

        // Assert
        #expect(!lines.isEmpty)
        #expect(lines.allSatisfy { !$0.publicText.contains("planted") && !$0.publicText.contains(NSHomeDirectory()) }, "\(lines.map(\.publicText))")
    }
    #endif
}

/// The shapes `aValueShowsItsCasesAndNumbersAndHidesWhatItCarries` renders.
private indirect enum Shape {
    /// No payload.
    case plain
    /// Numbers and a Boolean.
    case counted(Int, retry: Bool)
    /// An identifier.
    case about(RoomId)
    /// Text.
    case said(String)
    /// A URL.
    case fetched(URL)
    /// Bytes.
    case bytes([UInt8])
    /// Another shape.
    case nested(Shape)
    /// A struct.
    case boxed(Box)
}

/// A struct holding text.
private struct Box {
    /// The text.
    let secret: String
}
