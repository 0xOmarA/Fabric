/// A keystroke "q" or key down shift in a comment presses nothing.
struct Typing {
    let keystroke: Double
    let limit: Double

    func deadline() -> Double {
        let note = "every keystroke tabs along; the oldest key up to the kept one"
        _ = note
        return [keystroke].map { keystroke in keystroke + limit }.first ?? keystroke + limit
    }
}
