import CoreText
import Foundation
import Synchronization
import Testing

@testable import FabricTextLayout

/// Fabric's fonts come from one table (`FontTable`): each face and size made once per process, shared by every thread,
/// Lato made from its file and never found by name, so no view or layout asks Core Text to find a font again (the main
/// thread of a test process was seen inside such a request for four minutes, 2026-11-13).
struct FontTableTests {
    /// A Lato face at a size the process has not used yet, asked for by eight threads at once, is one font object, the
    /// same that a later request gets; and a table asked by eight threads at once makes the font once, inside its lock,
    /// and answers the rest from what it holds. This is the proof the sharing rests on (`KeptFont`): one font object,
    /// made once, used by every thread. The second half counts on a table of its own, since the process's table also
    /// serves the tests running beside this one.
    @Test func aFaceAndSizeIsMadeOnceAndSharedByEveryThread() {
        // Arrange
        let size = CGFloat(31.25)
        let fonts = Mutex<[ObjectIdentifier]>([])
        let table = FontTable()
        let makes = Mutex(0)
        let kept = Mutex<[ObjectIdentifier]>([])

        // Act
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            let font = Typeface.font(weight: .heavy, slant: .upright, size: size)
            fonts.withLock { $0.append(ObjectIdentifier(font)) }
            let own = table.font(.lato(.heavy, size: size)) {
                makes.withLock { $0 += 1 }
                return CTFontCreateCopyWithAttributes(Typeface.font(weight: .heavy, slant: .upright, size: 13), size, nil, nil)
            }
            kept.withLock { $0.append(ObjectIdentifier(own.font)) }
        }
        let again = Typeface.font(weight: .heavy, slant: .upright, size: size)
        let ownAgain = table.font(.lato(.heavy, size: size)) { CTFontCreateCopyWithAttributes(again, size, nil, nil) }
        let counts = table.counts

        // Assert
        #expect(fonts.withLock { $0.count } == 8)
        #expect(fonts.withLock { $0.allSatisfy { $0 == ObjectIdentifier(again) } })
        #expect(makes.withLock { $0 } == 1)
        #expect(kept.withLock { Set($0).count } == 1)
        #expect(!ownAgain.made && kept.withLock { $0.first } == ObjectIdentifier(ownAgain.font))
        #expect(counts.requests == 9 && counts.creations == 1 && counts.creationsByName == 0, "\(counts)")
    }

    /// Every Lato face comes from its file, never by name, and is the face the name would find: the same PostScript name,
    /// metrics and glyph advances as `CTFontCreateWithName` gives, so nothing a person sees changes.
    @Test(arguments: LatoFace.allCases)
    func everyLatoFaceIsMadeFromItsFileAsTheNameWouldFindIt(face: LatoFace) throws {
        // Arrange
        try #require(Typeface.registration.faces.contains(face), "\(Typeface.registration)")
        Self.makeTheSystemFaces()
        let (weight, slant) = Self.weightAndSlant(of: face)
        let named = CTFontCreateWithName(face.postScriptName as CFString, 17.5, nil)
        let before = Typeface.fontCounts

        // Act
        let made = Typeface.font(weight: weight, slant: slant, size: 17.5)
        let counts = Typeface.fontCounts.since(before)

        // Assert
        #expect(CTFontCopyPostScriptName(made) as String == face.postScriptName)
        #expect(CTFontGetAscent(made) == CTFontGetAscent(named))
        #expect(CTFontGetDescent(made) == CTFontGetDescent(named))
        #expect(CTFontGetLeading(made) == CTFontGetLeading(named))
        #expect(CTFontGetCapHeight(made) == CTFontGetCapHeight(named))
        #expect(CTFontGetXHeight(made) == CTFontGetXHeight(named))
        #expect(CTFontGetUnitsPerEm(made) == CTFontGetUnitsPerEm(named))
        #expect(Self.width(of: "Fabric 0123456789 ÅÉÎõü — “quoted”", in: made) == Self.width(of: "Fabric 0123456789 ÅÉÎõü — “quoted”", in: named))
        #expect(counts.creationsByName == 0)
    }

    /// The code face and the emoji face are made at most once each in the process; every other size is a copy of that
    /// font, so asking for new sizes finds nothing by name.
    @Test func theSystemFacesAreFoundByNameOnceAndCopiedForOtherSizes() {
        // Arrange
        Self.makeTheSystemFaces()
        let before = Typeface.fontCounts

        // Act
        let code = [12.5, 14.5, 19.5].map { Typeface.monospaced(size: CGFloat($0)) }
        let emoji = [12.5, 14.5, 19.5].map { Typeface.emoji(size: CGFloat($0)) }
        let counts = Typeface.fontCounts.since(before)

        // Assert
        #expect(code.map { CTFontCopyPostScriptName($0) as String } == Array(repeating: Typeface.monospacedName, count: 3))
        #expect(emoji.map { CTFontCopyPostScriptName($0) as String } == Array(repeating: Typeface.emojiName, count: 3))
        #expect(code.map { CTFontGetSize($0) } == [12.5, 14.5, 19.5])
        #expect(counts.creationsByName == 0)
    }

    /// Makes the code face and the emoji face, the only fonts the process finds by name, once each and kept for the life of the
    /// process: after this no test in the process can find a font by name, so a count of fonts found by name since then
    /// is this test's own even with other tests running beside it.
    static func makeTheSystemFaces() {
        _ = Typeface.monospaced(size: 11)
        _ = Typeface.emoji(size: 11)
    }

    /// The weight and slant `Typeface.font` takes for `face`.
    static func weightAndSlant(of face: LatoFace) -> (LatoWeight, LatoSlant) {
        switch face {
        case .regular: (.regular, .upright)
        case .italic: (.regular, .italic)
        case .medium: (.medium, .upright)
        case .semibold: (.semibold, .upright)
        case .bold: (.bold, .upright)
        case .boldItalic: (.bold, .italic)
        case .heavy: (.heavy, .upright)
        case .black: (.black, .upright)
        }
    }

    /// The typeset width of `text` in `font`.
    static func width(of text: String, in font: CTFont) -> Double {
        let string = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        return CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(string), []).width
    }
}
