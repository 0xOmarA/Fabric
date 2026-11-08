import Foundation
import Testing

/// One composer path for the interface and agent access (agent access 6.5): the composer and the agent's message tools
/// build their sends through FabricSync's `ComposerContent` and nowhere else, so an agent's message is the message the
/// composer would send (its body, formatted body, mentions and relations), never a second builder's.
struct ComposerPathTests {
    /// No source file of agent access or of the interface's composer builds a `SendRoomEventCommand` itself (decoding one
    /// is no building); the composer, `send_message` and `message_person` each go through `ComposerContent`.
    @Test func uiAndAgentAccessShareOneComposerPath() throws {
        // Arrange
        let folders = ["Sources/FabricAgentAccess", "Sources/FabricPresentation/Composer"]
        let callers = [
            "Sources/FabricPresentation/Composer/ComposerModel.swift": "ComposerContent.command(",
            "Sources/FabricAgentAccess/Tools/SendMessage.swift": "ComposerContent.command(",
            "Sources/FabricAgentAccess/Tools/MessagePerson.swift": "ComposerContent.messageContent(",
        ]

        // Act
        var builders: [String] = []
        for folder in folders {
            for file in try Self.swiftFiles(in: Self.root.appending(path: folder, directoryHint: .isDirectory)) {
                let code = try Self.code(of: file)
                if Self.builder.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil {
                    builders.append(file.lastPathComponent)
                }
            }
        }
        let routed = try callers.filter { path, call in try Self.code(of: Self.root.appending(path: path)).contains(call) }.map(\.key).sorted()

        // Assert
        #expect(builders.isEmpty)
        #expect(routed == callers.keys.sorted())
    }

    /// The repository root, found from this file's place (`Tests/FabricAgentAccessTests/Composition/`).
    static var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// A construction of a send command: its initialiser called with anything but the decoder's `json:`.
    static let builder = try! NSRegularExpression(pattern: #"SendRoomEventCommand\((?!json:)"#)

    /// Every Swift file under `folder`, recursively.
    static func swiftFiles(in folder: URL) throws -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return []
        }
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    }

    /// The lines of `file` that are code: comment lines (`//`, `///`) left out, so a documentation mention is no builder.
    static func code(of file: URL) throws -> String {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }
}
