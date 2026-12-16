/// DESIGN.md 5.5 `fontsAreLatoOrMonaco` over a render (principle 19): every font a text run of the render's sidecar was
/// drawn in is Lato (Slack's face, which Fabric ships), Roboto Mono (Slack's code face, or Monaco where it is missing),
/// an emoji face or a symbol face. A role that falls back to SF Pro (Lato not registered, or a view that never took its
/// role's font, as an AppKit control left at its default) is flagged, and so is every other family (Helvetica, Menlo,
/// SF Mono). FabricFont's unit test checks the roles' fonts; this audit checks what each render actually drew, AppKit's
/// own controls included.
///
/// A sidecar records a run's font by its PostScript name: `Lato-Regular` to `Lato-Black` and their italics,
/// `RobotoMono-Regular`, `Monaco`, `AppleColorEmoji` (and AppKit's `.AppleColorEmojiUI`), `AppleSymbols` and the maths
/// faces `STIXTwoMath-…` and `STIXTwoText-…` the formula typesetter falls back to. A run of emoji, symbols or private-use
/// characters (an SF Symbol written as text) passes in any face, since Core Text draws it from the emoji or symbol face
/// whatever the run's font.
enum FontAudit {
    /// The PostScript name prefixes of the faces Fabric draws text in.
    static let fabricPrefixes: [String] = ["Lato-", "STIXTwoMath", "STIXTwoText"]

    /// The PostScript names of the other faces Fabric draws text in.
    static let fabricNames: Set<String> = ["RobotoMono-Regular", "Monaco", "AppleColorEmoji", ".AppleColorEmojiUI", "AppleSymbols"]

    /// Whether `font`, a PostScript name, is Lato, Roboto Mono, Monaco, an emoji face or a symbol face.
    static func isFabricFace(_ font: String) -> Bool {
        fabricNames.contains(font) || fabricPrefixes.contains { font.hasPrefix($0) }
    }

    /// Whether `text` holds only emoji, symbols, private-use characters and the spaces and joiners between them.
    static func isSymbolsOnly(_ text: String) -> Bool {
        let scalars = text.unicodeScalars.filter { !$0.properties.isWhitespace }
        return !scalars.isEmpty
            && scalars.allSatisfy { scalar in
                let properties = scalar.properties
                switch properties.generalCategory {
                case .otherSymbol, .mathSymbol, .privateUse, .format, .nonspacingMark, .enclosingMark: return true
                default: return properties.isEmojiPresentation || (properties.isEmoji && scalar.value > 0xFF)
                }
            }
    }

    /// One finding per text run of `sidecar`'s shown views drawn in a font that is none of Fabric's faces.
    static func unexpectedFaces(in sidecar: RenderSidecar, views: Set<Int>) -> [String] {
        sidecar.views.filter { $0.visibility == .shown && views.contains($0.id) }
            .flatMap(\.textRuns)
            .filter { !isFabricFace($0.font) && !isSymbolsOnly($0.text) }
            .map { "\($0.font) for \($0.text)" }
    }
}
