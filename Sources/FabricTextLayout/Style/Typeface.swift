package import CoreText
package import Foundation

/// Fabric's typefaces, Slack's own (DESIGN.md principle 19, 2.2): Lato for every text role, Monaco for code, Apple
/// Color Emoji for emoji. SF Symbols stay where Fabric draws symbols, as images.
///
/// Lato 2.0 (SIL Open Font License 1.1, from latofonts.com) ships with Fabric in `Resources/Fonts` beside its `OFL.txt`:
/// in the assembled app `scripts/bundle.sh` copies the folder to `Contents/Resources/Fonts`, and under SwiftPM (tests,
/// renders, `swift run`) it is in FabricTextLayout's resource bundle. `registration` registers the faces for this process
/// once (`CTFontManagerRegisterFontsForURL`, process scope, so nothing is installed for the user), and every font
/// request here passes through it first; the app's launch and the design harness also reach it before their first
/// frame. When no face could be registered the fonts fall back to the system's, which the render audit
/// `fontsAreLatoOrMonaco` reports.
///
/// ```swift
/// let name = Typeface.font(weight: .black, slant: .upright, size: 15)    // Lato-Black, 15 pt
/// let code = Typeface.monospaced(size: 13)                                // Monaco, 13 pt
/// ```
nonisolated package enum Typeface {
    /// Lato's family name, as Core Text reports it.
    package static let latoFamily = "Lato"

    /// The PostScript name of the face Fabric draws code in.
    package static let monospacedName = "Monaco"

    /// The PostScript name of the emoji face.
    package static let emojiName = "AppleColorEmoji"

    /// The faces this process registered, read once; reading it registers them on first use.
    package static let registration: TypefaceRegistration = register(from: fontsFolder(main: .main, module: Bundle(for: Marker.self)))

    /// Registers the faces (a no-op after the first call); the app's launch and the design harness call it before any
    /// text is measured or drawn.
    @discardableResult
    package static func registerBundledFaces() -> TypefaceRegistration {
        registration
    }

    /// Lato in `weight` and `slant` at `size`, or the system font when Lato is not registered.
    package static func font(weight: LatoWeight, slant: LatoSlant, size: CGFloat) -> CTFont {
        let face = LatoFace(weight: weight, slant: slant)
        guard registration.faces.contains(face) else {
            return systemFallback(weight: weight, slant: slant, size: size)
        }
        return CTFontCreateWithName(face.postScriptName as CFString, size, nil)
    }

    /// Lato with tabular digits, for counts and times whose digits must not jump as they change.
    package static func tabularDigits(weight: LatoWeight, size: CGFloat) -> CTFont {
        let base = font(weight: weight, slant: .upright, size: size)
        let feature: [CFString: Any] = [kCTFontFeatureTypeIdentifierKey: kNumberSpacingType, kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base), [kCTFontFeatureSettingsAttribute: [feature]] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    /// Monaco at `size`, Slack's code face; Monaco has one weight and no italic.
    package static func monospaced(size: CGFloat) -> CTFont {
        CTFontCreateWithName(monospacedName as CFString, size, nil)
    }

    /// Apple Color Emoji at `size`.
    package static func emoji(size: CGFloat) -> CTFont {
        CTFontCreateWithName(emojiName as CFString, size, nil)
    }

    /// Whether `postScriptName` is one of Fabric's faces: Lato, Monaco or the emoji face.
    package static func isFabricFace(_ postScriptName: String) -> Bool {
        postScriptName.hasPrefix("Lato-") || postScriptName == monospacedName || postScriptName == emojiName
            || postScriptName == ".AppleColorEmojiUI"
    }

    /// The folder holding the faces: `Fonts` in `main`'s resources (the assembled app), else `Fonts` in FabricTextLayout's
    /// resource bundle in `main`'s resources, beside `main` (a tool or test runner in the build products folder), in
    /// `module`'s resources or beside `module`; nil when none holds Lato's regular face.
    package static func fontsFolder(main: Bundle, module: Bundle) -> URL? {
        let bundles = [main.resourceURL, main.bundleURL, module.resourceURL, module.bundleURL.deletingLastPathComponent()].compactMap { folder in
            folder.flatMap { Bundle(url: $0.appending(path: resourceBundleName, directoryHint: .isDirectory)) }
        }
        let candidates = [main.resourceURL] + bundles.map(\.resourceURL)
        return candidates.lazy.compactMap { $0?.appending(path: "Fonts", directoryHint: .isDirectory) }.first { folder in
            FileManager.default.fileExists(atPath: folder.appending(path: LatoFace.regular.fileName).path(percentEncoded: false))
        }
    }

    /// Registers every face of `folder` for this process; what was registered.
    package static func register(from folder: URL?) -> TypefaceRegistration {
        guard let folder else {
            return TypefaceRegistration(faces: [], folder: nil)
        }
        var faces: Set<LatoFace> = []
        for face in LatoFace.allCases {
            let url = folder.appending(path: face.fileName)
            var error: Unmanaged<CFError>?
            let registered = unsafe CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            if registered || isAlreadyRegistered(unsafe error?.takeRetainedValue()) {
                faces.insert(face)
            }
        }
        return TypefaceRegistration(faces: faces, folder: folder)
    }

    /// The name of FabricTextLayout's SwiftPM resource bundle (package `Fabric`, target `FabricTextLayout`).
    package static let resourceBundleName = "Fabric_FabricTextLayout.bundle"

    /// Whether a registration error says the face was registered already (by an earlier registration in this process).
    private static func isAlreadyRegistered(_ error: CFError?) -> Bool {
        guard let error else {
            return false
        }
        return CFErrorGetCode(error) == CTFontManagerError.alreadyRegistered.rawValue
    }

    /// The system font standing in for Lato when it could not be registered.
    private static func systemFallback(weight: LatoWeight, slant: LatoSlant, size: CGFloat) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName(".AppleSystemUIFont" as CFString, size, nil)
        var traits: CTFontSymbolicTraits = []
        if weight >= .bold {
            traits.insert(.traitBold)
        }
        if slant == .italic {
            traits.insert(.traitItalic)
        }
        guard !traits.isEmpty else {
            return base
        }
        return CTFontCreateCopyWithSymbolicTraits(base, 0, nil, traits, traits) ?? base
    }

    /// A class of FabricTextLayout, whose bundle is the image FabricTextLayout is linked into.
    package final class Marker {}
}

/// What `Typeface` registered in this process.
nonisolated package struct TypefaceRegistration: Sendable, Hashable {
    /// The Lato faces Core Text now knows.
    package let faces: Set<LatoFace>
    /// The folder they came from, or nil when none was found.
    package let folder: URL?

    /// Whether every face Fabric ships is registered.
    package var isComplete: Bool {
        faces == Set(LatoFace.allCases)
    }
}

/// Lato's weights Fabric ships (Lato 2.0's Regular to Black, nothing lighter).
nonisolated package enum LatoWeight: Int, Sendable, Hashable, CaseIterable, Comparable {
    /// Regular (400): body text.
    case regular = 400
    /// Medium (500).
    case medium = 500
    /// Semibold (600).
    case semibold = 600
    /// Bold (700).
    case bold = 700
    /// Heavy (800).
    case heavy = 800
    /// Black (900): Slack's sender names, titles and unread rows.
    case black = 900

    /// Orders the weights from the lightest.
    package static func < (lhs: LatoWeight, rhs: LatoWeight) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Upright or italic.
nonisolated package enum LatoSlant: Sendable, Hashable, CaseIterable {
    /// Upright.
    case upright
    /// Italic: Lato's Italic for the weights below bold and its Bold Italic from bold up.
    case italic
}

/// One Lato face file Fabric ships.
nonisolated package enum LatoFace: String, Sendable, Hashable, CaseIterable {
    /// Lato Regular.
    case regular = "Lato-Regular"
    /// Lato Italic.
    case italic = "Lato-Italic"
    /// Lato Medium.
    case medium = "Lato-Medium"
    /// Lato Semibold.
    case semibold = "Lato-Semibold"
    /// Lato Bold.
    case bold = "Lato-Bold"
    /// Lato Bold Italic.
    case boldItalic = "Lato-BoldItalic"
    /// Lato Heavy.
    case heavy = "Lato-Heavy"
    /// Lato Black.
    case black = "Lato-Black"

    /// The face for `weight` and `slant`: italics come in two weights, Italic below bold and Bold Italic from bold up.
    package init(weight: LatoWeight, slant: LatoSlant) {
        switch (weight, slant) {
        case (.regular, .upright): self = .regular
        case (.medium, .upright): self = .medium
        case (.semibold, .upright): self = .semibold
        case (.bold, .upright): self = .bold
        case (.heavy, .upright): self = .heavy
        case (.black, .upright): self = .black
        case (.regular, .italic), (.medium, .italic), (.semibold, .italic): self = .italic
        case (.bold, .italic), (.heavy, .italic), (.black, .italic): self = .boldItalic
        }
    }

    /// The face's PostScript name.
    package var postScriptName: String {
        rawValue
    }

    /// The face's file in the fonts folder.
    package var fileName: String {
        rawValue + ".ttf"
    }
}
