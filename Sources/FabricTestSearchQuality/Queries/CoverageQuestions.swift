/// Coverage (spec C1 to C6), after every earlier question so their ids stay. Some conversations are not wholly on this
/// Mac: older history not downloaded (`exec-staff`, `interview-loop`), messages waiting for keys (`security-response`,
/// `offsite-planning`), messages that will never be readable (`launch-war-room`). An engine indexes only what this Mac
/// holds, lists nothing else, and says on every page which conversations of the scope are incomplete and how.
enum CoverageQuestions {
    /// The conversations whose history this Mac holds only from a point, and how many days back it reaches.
    static let heldBack: [String: Int] = ["exec-staff": 300, "interview-loop": 200]
    /// The conversations with messages waiting for keys.
    static let waitingForKeys: Set<String> = ["security-response", "offsite-planning"]
    /// The conversation with messages that will never be readable.
    static let neverReadable: Set<String> = ["launch-war-room"]

    /// Every coverage question.
    static func all() -> [QueryDraft] {
        [
            question("avocet", [
                ("exec-staff", 500, .notDownloaded, .notHeld), ("general", 20, .onThisMac, .answer),
            ]),
            question("brambling", [
                ("security-response", 12, .waitingForKeys, .notHeld), ("engineering", 15, .onThisMac, .answer),
            ]),
            question("chough", [
                ("launch-war-room", 9, .neverReadable, .notHeld), ("product", 11, .onThisMac, .answer),
            ]),
            question("dowitcher", [("general", 6, .onThisMac, .answer), ("design", 40, .onThisMac, .outsideQuery)], scope: "general"),
            question("hoatzin", [("exec-staff", 30, .onThisMac, .answer), ("exec-staff", 450, .notDownloaded, .notHeld)], scope: "exec-staff"),
        ]
    }

    /// A question on `codename` (in `scope` when given), its messages (conversation, age, availability, grade).
    private static func question(_ codename: String, _ messages: [(String, Int, Availability, Grade)], scope: String? = nil) -> QueryDraft {
        QueryDraft(.coverage, codename, filter: FilterDraft(conversation: scope), words: [codename], messages.enumerated().map { offset, item in
            PlantedMessage(item.0, QueryBook.cycle(QueryBook.writers, offset), age: item.1, "\(codename) notes from the review are attached", item.3,
                availability: item.2)
        })
    }
}
