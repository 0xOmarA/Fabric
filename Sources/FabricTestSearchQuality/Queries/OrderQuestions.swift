/// The must-rules of order (spec R4 to R9), R10's four worked pairs, and R11. Each pair is two messages that differ in
/// the named signal only: the same conversation, sender, hour and length within 20%, unless the statement names one of
/// those. The spec's own examples are used as written where they are given. Where the statement is not about time, the
/// message that must come second is 15 to 30 minutes newer, so an engine that orders by time breaks the pair.
enum OrderQuestions {
    /// Every order question.
    static func all() -> [QueryDraft] {
        pairs() + [deepAnswer()]
    }

    /// A message of a pair: in `conversation` from `sender`, `age` days old at `minute`.
    private static func message(_ text: String, in conversation: String = "general", from sender: String = "praman", age: Int = 3, minute: Int = 600)
        -> PlantedMessage
    {
        PlantedMessage(conversation, sender, age: age, minute: minute, text, nil)
    }

    /// The pair questions.
    private static func pairs() -> [QueryDraft] {
        [
            QueryDraft(.orderPair, "café", pairs: [(0, 1, "R4")], [message("the café order is in"), message("the cafe order is in", minute: 630)]),
            QueryDraft(.orderPair, "kiwi", pairs: [(0, 1, "R4")], [message("kiwi rollout starts today"), message("kiwi_rollout starts today", minute: 630)]),
            QueryDraft(.orderPair, "mango", pairs: [(0, 1, "R4")], [message("mango_flag is on in staging"), message("mangos flag is on in staging", minute: 630)]),
            QueryDraft(.orderPair, "deploy plan", pairs: [(0, 1, "R4")], [message("deploy plan for Friday"), message("deploying the planned fix", minute: 630)]),
            QueryDraft(.orderPair, "deploy*", words: ["deploy"], pairs: [(0, 1, "R4"), (1, 2, "R4")],
                [message("deploy now"), message("deploying now", minute: 615), message("deployment now", minute: 630)]),
            QueryDraft(.orderPair, "release notes", pairs: [(0, 1, "R5"), (1, 2, "R5"), (3, 4, "R10.3")], [
                message("the release notes are out"), message("notes from the release", minute: 615),
                message(
                    "release is Friday, and before that we still have the usual round of checks on staging, a last look at the open bugs, the go-ahead from support, the update for the help center, the changelog draft, and then the meeting notes",
                    minute: 630),
                message("release notes are ready for review", age: 30),
                message("release is done and everyone did great work on it, thanks again to all, and do read the notes", age: 0),
            ]),
            QueryDraft(.orderPair, "quince tart", pairs: [(0, 1, "R5")],
                [message("quince and pear tart for today"), message("tart with pear and quince today", minute: 630)]),
            QueryDraft(.orderPair, "nectarine", pairs: [(0, 1, "R6")],
                [message("nectarine tasting at noon in the kitchen", age: 2), message("nectarine tasting at noon in the kitchen", age: 40)]),
            QueryDraft(.orderPair, "papaya", pairs: [(0, 1, "R7")], [
                message("papaya smoothies for the team", in: "standup", age: 10), message("papaya smoothies for the team", in: "old-website", age: 10, minute: 630),
            ]),
            QueryDraft(.orderPair, "guava", pairs: [(0, 1, "R8")], [
                message("guava juice is in the fridge", from: "praman", age: 10), message("guava juice is in the fridge", from: "qmarsh", age: 10, minute: 630),
            ]),
            QueryDraft(.orderPair, "lychee", pairs: [(0, 1, "R9")], [message("lychee box in the kitchen"), message("lychee box in the kitchen")]),
            QueryDraft(.orderPair, "fig", pairs: [(0, 1, "R9")],
                [message("fig cake by the window", minute: 610), message("fig cake by the window", minute: 600)]),
            QueryDraft(.orderPair, "budget", pairs: [(0, 1, "R10.1"), (2, 3, "R10.2")], [
                message("the budgeting for next year is done", age: 0), message("the budget for next year is done", age: 365),
                message("budget review on thursday", age: 7), message("budgeting review on thursday", age: 7),
            ]),
            QueryDraft(.orderPair, "standup", pairs: [(0, 1, "R10.4")], [
                message("standup moved to the big room", in: "general", age: 30), message("standup moved to the big room", in: "old-website", age: 7),
            ]),
        ]
    }

    /// R11: the best match is a year old and 600 weaker matches are newer (both words only in other forms, far apart),
    /// all in one conversation from one sender. An engine that ranks only the newest few hundred matches misses it.
    private static func deepAnswer() -> QueryDraft {
        var messages = [
            PlantedMessage("facilities", "hnovak", age: 365, minute: 600, "persimmon harvest is confirmed for the fall", .answer)
        ]
        for index in 0..<600 {
            messages.append(
                PlantedMessage("facilities", "hnovak", age: 2 + index / 2, minute: 300 + index % 2 * 300,
                    "persimmons were on the list again today, along with the usual items, and somebody also mentioned harvests",
                    .mentions))
        }
        return QueryDraft(.deepAnswer, "persimmon harvest", messages)
    }
}
