/// A declaration of the initialisers is not a construction.
package struct ReadEvidence {
    /// Evidence from the attention gate.
    package init(seen at: Int) {}

    /// Evidence from an explicit user action.
    package init(userAction action: Int) {}
}
