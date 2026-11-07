/// The texts of burst messages: the index in brackets, so no message's text contains another's.
enum BurstText {
    /// The text of message `index` of the burst `prefix`.
    static func text(_ prefix: String, _ index: Int) -> String {
        "\(prefix) [\(index)]"
    }
}
