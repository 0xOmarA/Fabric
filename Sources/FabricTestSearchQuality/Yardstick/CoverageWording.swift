/// The coverage note's words as the spec writes them (section 4.2, C4 to C6), from a page's coverage entries: the
/// reference a window's note and an engine that words its own note are compared with. English, the spec's language;
/// singular forms where the spec gives only the plural are the yardstick's ("1 message in 1 conversation").
package enum CoverageWording {
    /// The note's lines, in the spec table's order, for `coverage` read on `clock` at `now`: history not downloaded,
    /// messages waiting for keys, messages never readable. No line when everything in scope was searched (C5).
    package static func lines(for coverage: [YardstickCoverage], clock: ViewerClock, now: Int64) -> [String] {
        var lines: [String] = []
        let partial = coverage.compactMap { entry in entry.searchedBackTo.map { (entry, $0) } }
        if let leastCovered = partial.map(\.1).max() {
            lines.append(
                "Searched back to \(noteDate(leastCovered, clock: clock, now: now)) in \(count(partial.count, "conversation")). Older messages are still downloading.")
        }
        let waiting = coverage.filter { $0.waitingForKeys > 0 }
        if !waiting.isEmpty {
            let messages = waiting.map(\.waitingForKeys).reduce(0, +)
            lines.append("\(count(messages, "message")) in \(count(waiting.count, "conversation")) can't be read yet, so they weren't searched.")
        }
        let never = coverage.filter { $0.neverReadable > 0 }
        if !never.isEmpty {
            let messages = never.map(\.neverReadable).reduce(0, +)
            lines.append("\(count(messages, "message")) in \(count(never.count, "conversation")) can't be decrypted, so they weren't searched.")
        }
        return lines
    }

    /// The limit "Show conversations" lists for one entry (C4): how far back it was searched, and what cannot be read.
    package static func limit(of entry: YardstickCoverage, clock: ViewerClock) -> [String] {
        var parts: [String] = []
        if let back = entry.searchedBackTo {
            parts.append("Searched back to \(fullDate(back, clock: clock))")
        }
        if entry.waitingForKeys > 0 {
            parts.append("\(count(entry.waitingForKeys, "message")) can't be read yet")
        }
        if entry.neverReadable > 0 {
            parts.append("\(count(entry.neverReadable, "message")) can't be decrypted")
        }
        return parts
    }

    /// C6: month and year when older than this year ("March 2024"), day and month this year ("12 March").
    package static func noteDate(_ time: Int64, clock: ViewerClock, now: Int64) -> String {
        let (year, month, day) = clock.day(containing: time).civil
        return year < clock.day(containing: now).civil.year ? "\(months[month - 1]) \(year)" : "\(day) \(months[month - 1])"
    }

    /// "12 March 2024", the date of a conversation's own limit.
    package static func fullDate(_ time: Int64, clock: ViewerClock) -> String {
        let (year, month, day) = clock.day(containing: time).civil
        return "\(day) \(months[month - 1]) \(year)"
    }

    /// "1 message", "12 messages".
    private static func count(_ value: Int, _ noun: String) -> String {
        "\(value) \(noun)\(value == 1 ? "" : "s")"
    }

    /// English month names.
    private static let months = [
        "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December",
    ]
}
