/// Dates in the viewer's time zone (spec Q12), after every earlier question so their ids stay. The corpus's zone is
/// Europe/Berlin, which changes to summer time on 2025-03-30 (a day of 23 hours) and back on 2025-10-26 (25 hours).
/// Each question's messages lie on both sides of a local midnight that UTC places on the other side; their grades are
/// written by hand, and `CorpusTests` checks the date modifiers' rule against them.
enum TimeZoneQuestions {
    /// Every time-zone question.
    static func all() -> [QueryDraft] {
        [
            question("woodcock", FilterDraft(on: age(2025, 3, 30)), [
                (2025, 3, 30, 30, true), (2025, 3, 30, 1_410, true), (2025, 3, 29, 1_410, false), (2025, 3, 31, 15, false),
            ]),
            question("redpoll", FilterDraft(on: age(2025, 10, 26)), [
                (2025, 10, 26, 30, true), (2025, 10, 26, 1_410, true), (2025, 10, 25, 1_410, false), (2025, 10, 27, 15, false),
            ]),
            question("stonechat", FilterDraft(before: age(2025, 3, 30)), [
                (2025, 3, 29, 1_410, true), (2025, 3, 30, 30, false), (2025, 3, 28, 600, true),
            ]),
            question("whinchat", FilterDraft(after: age(2025, 10, 25)), [
                (2025, 10, 26, 30, true), (2025, 10, 25, 1_410, false), (2025, 10, 27, 600, true),
            ]),
            question("woodlark", FilterDraft(duringMonth: age(2025, 10, 15)), [
                (2025, 10, 1, 30, true), (2025, 11, 1, 30, false), (2025, 10, 15, 600, true), (2025, 9, 30, 1_410, false),
            ]),
        ]
    }

    /// Days before the corpus's last day of `year`-`month`-`day`.
    private static func age(_ year: Int, _ month: Int, _ day: Int) -> Int {
        CorpusGenerator.lastDay.number - CivilDay(year: year, month: month, day: day).number
    }

    /// A question on `codename` with `filter`, its messages at local (year, month, day, minute), in the set or not.
    private static func question(_ codename: String, _ filter: FilterDraft, _ times: [(Int, Int, Int, Int, Bool)]) -> QueryDraft {
        QueryDraft(.timeZoneDates, codename, filter: filter, words: [codename], times.enumerated().map { offset, time in
            PlantedMessage("general", QueryBook.cycle(QueryBook.writers, offset), age: age(time.0, time.1, time.2), minute: time.3,
                "\(codename) checkpoint \(offset + 1) is done", time.4 ? .answer : .outsideQuery)
        })
    }
}
