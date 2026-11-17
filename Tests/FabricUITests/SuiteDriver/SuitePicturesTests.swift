import AppKit
import CoreImage
@testable import FabricPlatform
import FabricCore
import FabricUI
import Foundation
import Testing

/// The in-app driver's read of drawn pictures (`pictures`), which the real-app row K15 reads to judge that one person's
/// generated picture has one colour in every place: a person's generated picture reads its owner and the colour of its
/// square at any size; another person's reads another colour; a conversation's monogram reads as one; a photo names no
/// owner. The tests read their own window (other suites of the target show windows at the same time) and ask the
/// command once for its wiring.
@MainActor
@Suite(.serialized)
struct SuitePicturesTests {
    /// A window holding `views` side by side.
    static func window(_ views: [NSView]) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120), styleMask: [.titled], backing: .buffered, defer: true)
        var x: CGFloat = 10
        for view in views {
            view.frame.origin = CGPoint(x: x, y: 10)
            window.contentView?.addSubview(view)
            x += view.frame.width + 10
        }
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// Two user IDs whose generated pictures have different colours.
    static func twoPeople() throws -> (UserId, UserId) {
        let first = try UserId("@ava:example.org")
        let other = (0..<200).lazy.compactMap { try? UserId("@person\($0):example.org") }.first {
            DefaultAvatarPalette.pair(for: $0).background != DefaultAvatarPalette.pair(for: first).background
        }
        return (first, try other ?? UserId("@bo:example.org"))
    }

    /// The sRGB components of `value`, to compare with a read.
    static func components(_ value: SRGBValue) -> [Double] {
        [Double(value.red), Double(value.green), Double(value.blue)]
    }

    /// Whether two colours read alike, within rounding.
    static func alike(_ a: [Double], _ b: [Double]) -> Bool {
        a.count >= 3 && b.count >= 3 && zip(a.prefix(3), b.prefix(3)).allSatisfy { abs($0 - $1) < 0.02 }
    }

    /// One person's generated picture at 20 pt in a list and at 36 pt on a card reads the colour of that person's square
    /// both times; another person's reads another colour; a conversation's monogram reads as a monogram.
    @Test func aPersonsGeneratedPictureReadsOneColourAtEverySizeAndAnotherPersonsAnother() throws {
        // Arrange
        let (ava, other) = try Self.twoPeople()
        let small = AvatarView(side: 20, surface: .listPane)
        small.show(.defaultAvatar(userID: ava))
        let large = AvatarView(side: 36, surface: .card)
        large.show(.defaultAvatar(userID: ava))
        let theirs = AvatarView(side: 36, surface: .card)
        theirs.show(.defaultAvatar(userID: other))
        let room = AvatarView(side: 36, surface: .card)
        room.show(.roomMonogram(roomID: "!plans:example.org", name: "Plans"))
        let window = Self.window([small, large, theirs, room])

        // Act
        let read = SuitePictures.pictures(in: [window])
        let answered = SuiteDriverCommands.answer(["pictures", "\(ProcessInfo.processInfo.processIdentifier)"], pid: ProcessInfo.processInfo.processIdentifier) {
            NSApplication.shared
        }.answer

        // Assert
        let avas = read.filter { ($0["owner"] as? String) == ava.rawValue }
        let colours = avas.compactMap { $0["colour"] as? [Double] }
        let expected = Self.components(DefaultAvatarPalette.pair(for: ava).background)
        #expect(avas.count == 2 && avas.allSatisfy { ($0["kind"] as? String) == "generated" }, "read \(read)")
        #expect(colours.count == 2 && colours.allSatisfy { Self.alike($0, expected) }, "ava's pictures read \(colours), her square is \(expected)")
        let otherColour = read.first { ($0["owner"] as? String) == other.rawValue }?["colour"] as? [Double] ?? []
        // Another person's picture reads another colour; which pixel of the square the read meets on their figure is the
        // drawing's business, so only the difference is asked.
        #expect(otherColour.count == 4 && !Self.alike(otherColour, expected),
                "\(other) read \(otherColour), \(ava) read \(expected); \(other)'s square is \(Self.components(DefaultAvatarPalette.pair(for: other).background))")
        #expect(read.contains { ($0["owner"] as? String) == "!plans:example.org" && ($0["kind"] as? String) == "monogram" })
        #expect(answered.status == 0)
    }

    /// A view's look reads one digest while it does not change, and another digest and mean colour once its fill changes
    /// (as a hover look changes a control's).
    @Test func aLookChangesOnlyWhenTheViewDrawsDifferently() throws {
        // Arrange
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 30, height: 20))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.cgColor
        _ = Self.window([view])

        // Act
        let first = SuitePictures.look(of: view)
        let again = SuitePictures.look(of: view)
        view.layer?.backgroundColor = NSColor.black.cgColor
        let changed = SuitePictures.look(of: view)

        // Assert
        #expect(first?["digest"] as? String == again?["digest"] as? String)
        #expect(first?["digest"] as? String != changed?["digest"] as? String)
        #expect(((first?["mean"] as? [Double])?.first ?? 0) > 0.9 && ((changed?["mean"] as? [Double])?.first ?? 1) < 0.1, "\(String(describing: first)) then \(String(describing: changed))")
    }

    /// A photo reads as a photo and names nobody.
    @Test func aPhotoNamesNoOwner() throws {
        // Arrange
        let pink = CIImage(color: CIColor(red: 1, green: 0.2, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(CIContext().createCGImage(pink, from: pink.extent))
        let photo = AvatarView(side: 36, surface: .card)
        photo.show(.photo(image))
        let window = Self.window([photo])

        // Act
        let read = SuitePictures.pictures(in: [window])

        // Assert
        #expect(read.count == 1 && (read.first?["kind"] as? String) == "photo" && (read.first?["owner"] as? String) == "", "read \(read)")
    }
}
