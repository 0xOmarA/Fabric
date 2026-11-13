internal import Foundation

/// A length of time as a clock shows it, "0:42" under an hour and "1:02:09" from an hour on: a call's running time and a
/// video's length.
///
/// The text is Foundation's time pattern (`minuteSecond`, then `hourMinuteSecond`) in the POSIX locale, so the digits
/// and the colon are the same in every locale, as the call window and the composer have always shown them.
///
/// ```swift
/// ClockText.text(wholeSeconds: 3729)   // "1:02:09"
/// ```
nonisolated package enum ClockText {
    /// The locale of the text: ASCII digits and colons whatever the user's locale.
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// The clock text of `seconds` whole seconds; a negative count reads as zero.
    package static func text(wholeSeconds seconds: Int64) -> String {
        let whole = Duration.seconds(max(0, seconds))
        return whole.formatted(.time(pattern: whole < .seconds(3600) ? .minuteSecond : .hourMinuteSecond).locale(posix))
    }
}
