/// A declaration of the initialiser is not a construction.
package struct DestructiveConsent {
    /// The sentence the person typed.
    package let sentence: String

    /// The one initialiser.
    package init(confirming sentence: String) { self.sentence = sentence }
}
