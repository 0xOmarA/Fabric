import Foundation
import Testing

/// The generated pictures (a person's default avatar, a room's monogram) are chosen and drawn in one place,
/// `AvatarContent.image(side:locale:)` and the avatar view in `Avatar.swift`, keyed by the user ID or the room ID alone
/// (DESIGN.md C28). A view or menu that called the palettes or the renderers itself could key a person by something else
/// (a room ID, a name, a label) and draw them in another colour than everywhere else, as the sidebar did (the owner's
/// report of 2026-11-17). A direct drawing call outside the component and its room adapter fails here.
struct GeneratedPictureInventoryTests {
    /// The calls that choose or draw a generated picture.
    static let drawingCalls = [
        "DefaultAvatarPalette.pair(", "DefaultAvatarRenderer.image(", "DefaultAvatarRenderer.draw(", "MonogramPalette.hue(", "MonogramRenderer.image(",
        "MonogramRenderer.draw(",
    ]

    /// The files that may: the one function and the definitions it uses.
    static let allowed: Set<String> = [
        "Sources/FabricUI/Design/Components/Avatar.swift", "Sources/FabricUI/Design/Tokens/MonogramPalette.swift",
        "Sources/FabricComponents/Pictures/DefaultAvatar.swift", "Sources/FabricComponents/Pictures/DefaultAvatarPalette.swift",
        "Sources/FabricComponents/Pictures/PersonPictureView.swift",
    ]

    /// The repository's root, from this file's place in it.
    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every Swift file under `Sources` that names a drawing call, with the calls it names, outside the allowed files.
    static func offenders() throws -> [String] {
        let sources = root.appendingPathComponent("Sources")
        guard let walk = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return ["Sources could not be read"]
        }
        var found: [String] = []
        for case let url as URL in walk where url.pathExtension == "swift" {
            let path = String(url.path.dropFirst(root.path.count + 1))
            guard !allowed.contains(path) else {
                continue
            }
            let text = try String(contentsOf: url, encoding: .utf8)
            let calls = drawingCalls.filter { text.contains($0) }
            if !calls.isEmpty {
                found.append("\(path): \(calls.joined(separator: ", "))")
            }
        }
        return found.sorted()
    }

    /// The places that decide whose conversation a room is for a picture: the header's kind, search's mark.
    static let faceSinks = ["kind = .person(", "mark = .person(", "let mark: SearchRoomMark", "var mark: SearchRoomMark"]

    /// Every Swift file under `Sources` that decides a conversation's face without the one rule (`ConversationFaces`, or a
    /// face it already read: the sidebar item's or the shown conversation's `face`).
    static func ownRules() throws -> [String] {
        let sources = root.appendingPathComponent("Sources")
        guard let walk = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return ["Sources could not be read"]
        }
        var found: [String] = []
        for case let url as URL in walk where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let sinks = faceSinks.filter { text.contains($0) }
            if !sinks.isEmpty, !text.contains("ConversationFace"), !text.contains(".face") {
                found.append("\(url.path.dropFirst(root.path.count + 1)): \(sinks.joined(separator: ", "))")
            }
        }
        return found.sorted()
    }

    /// A place that decides whose conversation a room is (the header, search) reads the one rule the sidebar reads, so a
    /// conversation is drawn the same in each (the review of 2026-11-17: search had its own rule and drew a direct
    /// conversation whose person left, an unnamed one-to-one and a group differently from the sidebar).
    @Test func everyPlaceReadsTheOneFaceRule() throws {
        // Arrange
        let sinks = Self.faceSinks

        // Act
        let found = try Self.ownRules()

        // Assert
        #expect(!sinks.isEmpty)
        #expect(found.isEmpty, "decide a conversation's face with ConversationFaces.face, never by a rule of your own: \(found)")
    }

    /// The toolbar's suggestions panel.
    static let searchPanels = ["Sources/FabricUI/Search/SearchPanelView.swift"]

    /// Every line of the search panels that draws a person's default avatar without asking for their photo.
    static func panelAvatarsWithoutPhoto() throws -> [String] {
        var found: [String] = []
        for path in searchPanels {
            let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
            for (number, line) in text.components(separatedBy: "\n").enumerated() where line.contains(".show(.defaultAvatar(") && !line.contains("photo:") {
                found.append("\(path):\(number + 1)")
            }
        }
        return found
    }

    /// The search panels are places that draw people (the owner's report of 2026-11-18: no profile pictures in search,
    /// the fifth place he found without them): each person a panel draws, a recent photo's sender, a person, a message's
    /// sender, a person offered after `from:`, asks for their photo as the conversation list and the timeline do, so it
    /// shows once decoded. Fails if a panel draws a person's default avatar alone.
    @Test func everyPersonTheSearchPanelsDrawAsksForTheirPhoto() throws {
        // Arrange
        let panels = Self.searchPanels

        // Act
        let found = try Self.panelAvatarsWithoutPhoto()

        // Assert
        #expect(panels.count == 1)
        #expect(found.isEmpty, "show a person with show(_:photo:from:), never their default avatar alone: \(found)")
    }

    /// No file but the one function's draws a generated picture itself.
    @Test func onlyTheOneFunctionDrawsAGeneratedPicture() throws {
        // Arrange
        let calls = Self.drawingCalls

        // Act
        let found = try Self.offenders()

        // Assert
        #expect(!calls.isEmpty)
        #expect(found.isEmpty, "draw a generated picture through AvatarContent.image(side:locale:) or an AvatarView, never yourself: \(found)")
    }


    /// Swift source without full-line comments or whitespace.
    static func pictureSources() throws -> [String: String] {
        let sources = root.appendingPathComponent("Sources")
        let walk = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var texts: [String: String] = [:]
        for case let url as URL in walk where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            texts[String(url.path.dropFirst(sources.path.count + 1))] = code.joined().filter { !$0.isWhitespace }
        }
        return texts
    }

    /// Do not draw a person's fallback by handing a renderer an empty dictionary in place of the window's pictures.
    @Test func personRenderersReceiveTheWindowsPictures() throws {
        // Arrange
        let code = try Self.pictureSources()
        let emptyLookup = try NSRegularExpression(pattern: #"TimelinePeoplePhotos\.content\([^{}]*?in:\[:\]"#)

        // Act
        let missing = code.compactMap { path, text -> String? in
            let hasEmptyLookup = emptyLookup.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
            return hasEmptyLookup || text.contains("photos:[:]") ? path : nil
        }.sorted()

        // Assert
        #expect(missing.isEmpty, "Pass the account's loaded pictures to the renderer in \(missing)")
    }
}
