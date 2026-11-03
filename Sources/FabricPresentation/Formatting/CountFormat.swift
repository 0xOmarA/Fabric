package import Foundation

/// The count a pill or badge shows (DESIGN.md C29): 1 to 99 in the locale's digits, "99+" above (the localised 99
/// followed by "+"), nothing at 0. VoiceOver reads the exact number in the row's or tile's label, never this text.
nonisolated package enum CountFormat {
    /// The largest count shown exactly.
    package static let cap = 99

    /// The pill's text for `count` in `locale`, or nil for 0 and below, which show no pill.
    package static func badge(_ count: Int, locale: Locale) -> String? {
        guard count > 0 else {
            return nil
        }
        let shown = min(count, cap).formatted(IntegerFormatStyle<Int>(locale: locale))
        return count > cap ? shown + "+" : shown
    }
}
