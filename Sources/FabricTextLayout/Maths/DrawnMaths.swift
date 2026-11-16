package import FabricCore
package import FabricRichText

/// The typesetter's decision for a projection that reads formulas as the timeline draws them
/// (`ProjectedMaths.asDrawn`): VoiceOver's label of a message reads a formula the typesetter sets as its LaTeX source and
/// one it cannot set as the fallback the row draws in its place.
///
/// ```swift
/// PlainProjection.text(of: document, for: .accessibility(words), names: names, maths: .asDrawn(DrawnMaths()))
/// ```
package struct DrawnMaths: MathsTypesetting {
    /// The typesetter's decision.
    package init() {}

    /// Whether `source` is typeset (`MathsFormula.typesets`), the decision the text layout draws by.
    package func typesets(_ source: UserText) -> Bool {
        MathsFormula.typesets(source.revealForDisplay())
    }
}
