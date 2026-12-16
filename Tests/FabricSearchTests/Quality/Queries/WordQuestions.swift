/// The questions about words: one word, several, a phrase, inflections, a word's beginning, misspellings, an old
/// answer, a rarely opened conversation.
enum WordQuestions {
    /// Every word question.
    static func all() -> [QueryDraft] {
        oneWord() + inflection() + wordBeginning() + misspelling() + twoWords()
    }

    // MARK: One word

    /// A word, its other forms, words that hold it inside, and a word that starts with it.
    private struct Anchor {
        /// The word.
        let word: String
        /// Other forms of it.
        let forms: [String]
        /// Words that hold it inside.
        let inside: [String]
        /// A word that starts with it.
        let beginning: String?
    }

    /// One-word anchors. The owner's own report is the first: "search" must not find "research" first.
    private static let anchors: [Anchor] = [
        Anchor(word: "search", forms: ["searches", "searching"], inside: ["research", "researchers"], beginning: "searchlight"),
        Anchor(word: "port", forms: ["ports", "ported"], inside: ["report", "support"], beginning: "portal"),
        Anchor(word: "form", forms: ["forms"], inside: ["platform", "inform"], beginning: "format"),
        Anchor(word: "tenant", forms: ["tenants"], inside: ["multitenant", "subtenant"], beginning: nil),
        Anchor(word: "fetch", forms: ["fetched", "fetching"], inside: ["prefetch", "refetch"], beginning: nil),
        Anchor(word: "lock", forms: ["locked", "locks"], inside: ["deadlock", "unlock"], beginning: "locksmith"),
        Anchor(word: "invoice", forms: ["invoices", "invoiced"], inside: ["reinvoiced"], beginning: nil),
        Anchor(word: "throttle", forms: ["throttled", "throttling"], inside: ["unthrottled"], beginning: nil),
        Anchor(word: "tag", forms: ["tagged", "tags"], inside: ["hashtag"], beginning: "tagline"),
        Anchor(word: "log", forms: ["logs", "logged"], inside: ["backlog", "catalog"], beginning: "login"),
        Anchor(word: "ship", forms: ["shipped", "shipping"], inside: ["ownership", "relationship"], beginning: "shipment"),
        Anchor(word: "mail", forms: ["mailed", "mails"], inside: ["email", "voicemail"], beginning: "mailbox"),
        Anchor(word: "key", forms: ["keys"], inside: ["monkey", "turnkey"], beginning: "keyboard"),
        Anchor(word: "pin", forms: ["pinned", "pins"], inside: ["spin", "opinion"], beginning: "ping"),
        Anchor(word: "bill", forms: ["billed", "bills"], inside: ["rebill"], beginning: "billion"),
        Anchor(word: "scale", forms: ["scaled", "scaling"], inside: ["upscale"], beginning: nil),
        Anchor(word: "sign", forms: ["signed", "signs"], inside: ["design", "assign"], beginning: "signal"),
        Anchor(word: "view", forms: ["views", "viewed"], inside: ["review", "interview"], beginning: "viewport"),
        Anchor(word: "rate", forms: ["rates", "rated"], inside: ["generate", "accurate"], beginning: nil),
        Anchor(word: "pod", forms: ["pods"], inside: ["tripod"], beginning: "podcast"),
        Anchor(word: "cap", forms: ["capped", "caps"], inside: ["recap", "escape"], beginning: "capacity"),
        Anchor(word: "art", forms: ["arts"], inside: ["start", "chart"], beginning: "article"),
        Anchor(word: "act", forms: ["acted", "acting"], inside: ["impact", "contact"], beginning: "action"),
        Anchor(word: "age", forms: ["ages", "aged"], inside: ["message", "usage"], beginning: "agenda"),
    ]

    /// The answer's wording, by question.
    private static let answers = [
        "decision: we keep the current %@ setup until Q3, Priya owns it",
        "final call on the %@ question: going with option B, details in the doc",
        "the %@ change is live in prod now, thanks everyone",
        "summary of the %@ discussion: no changes this quarter, we look again in March",
    ]

    /// An older message about the same thing.
    private static let abouts = [
        "does anyone have context on the %@ issue from last spring?",
        "old thread but the %@ thing came up again in planning",
        "I put some thoughts on %@ in the wiki, comments welcome",
        "who was looking at %@ before the reorg?",
    ]

    /// One-word questions: the answer holds the word, the newest messages hold it only inside other words.
    private static func oneWord() -> [QueryDraft] {
        anchors.enumerated().map { index, anchor in
            let word = anchor.word
            var messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: 20 + index,
                    fill(answers[index % answers.count], word), .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index), QueryBook.cycle(QueryBook.writers, index + 1), age: 150 + 3 * index,
                    fill(abouts[index % abouts.count], word), .about),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 4), QueryBook.cycle(QueryBook.writers, index + 2), age: 45 + index,
                    "long update from the weekly sync: the release went out on time, two small bugs in checkout, the \(anchor.forms[0]) came up at the end but nobody had numbers, and the team dinner is confirmed",
                    .mentions),
            ]
            for (offset, inside) in anchor.inside.enumerated() {
                messages.append(
                    PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 1 + offset), QueryBook.cycle(QueryBook.writers, index + 3 + offset),
                        age: 1 + offset, minute: 700 + index, offset == 0 ? "the \(inside) for the api is due friday" : "can someone pick up the \(inside) item from the last sync?",
                        .insideWord))
            }
            if let beginning = anchor.beginning {
                messages.append(
                    PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 6), QueryBook.cycle(QueryBook.writers, index + 5), age: 3,
                        "is the \(beginning) thing still in use?", .wordBeginning))
            }
            messages.append(
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 3), QueryBook.cycle(QueryBook.writers, index + 6), age: 2, "", .removed,
                    history: .deleted(previous: "the \(word) plan above is wrong, ignore it")))
            messages.append(
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 4), QueryBook.cycle(QueryBook.writers, index + 7), age: 4,
                    "quick question for later", .removed, history: .edited(previous: "quick \(word) question for later")))
            return QueryDraft(.oneWord, word, messages)
        }
    }

    // MARK: Inflection

    /// A verb's forms: base, -s, past, -ing.
    private static let verbs: [(base: String, s: String, past: String, ing: String)] = [
        ("migrate", "migrates", "migrated", "migrating"), ("refund", "refunds", "refunded", "refunding"),
        ("archive", "archives", "archived", "archiving"), ("escalate", "escalates", "escalated", "escalating"),
        ("reboot", "reboots", "rebooted", "rebooting"), ("approve", "approves", "approved", "approving"),
        ("cancel", "cancels", "canceled", "canceling"), ("benchmark", "benchmarks", "benchmarked", "benchmarking"),
        ("patch", "patches", "patched", "patching"), ("translate", "translates", "translated", "translating"),
        ("license", "licenses", "licensed", "licensing"), ("bundle", "bundles", "bundled", "bundling"),
        ("provision", "provisions", "provisioned", "provisioning"), ("deprecate", "deprecates", "deprecated", "deprecating"),
    ]

    /// Inflection questions: the first half types the base form and no message holds it; the second half types the
    /// -ing form and the answer holds the past.
    private static func inflection() -> [QueryDraft] {
        verbs.enumerated().map { index, verb in
            let typed = index < verbs.count / 2 ? verb.base : verb.ing
            let held = index < verbs.count / 2 ? [verb.past, verb.ing, verb.s] : [verb.past, verb.base, verb.s]
            let messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: 30 + index,
                    "we \(held[0]) the old trial accounts last night, no issues, thanks for the help", .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index), QueryBook.cycle(QueryBook.writers, index + 1), age: 90 + index,
                    index < verbs.count / 2 ? "\(held[1]) the staging accounts today, should take an hour" : "we \(held[1]) the staging accounts every quarter",
                    .about),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 5), QueryBook.cycle(QueryBook.writers, index + 2), age: 12 + index,
                    "summary of the ops sync: on-call was quiet, the vpn contract is pending, the team \(held[2]) things only when asked, and lunch is on thursday",
                    .mentions),
            ]
            return QueryDraft(.inflection, typed, anchors: [verb.base], messages)
        }
    }

    // MARK: A word's beginning

    /// Tools named by their beginning.
    private static let tools: [(prefix: String, name: String)] = [
        ("kuber", "kubernetes"), ("terraf", "terraform"), ("postgr", "postgres"), ("grafa", "grafana"), ("jenki", "jenkins"),
        ("redsh", "redshift"), ("snowfl", "snowflake"), ("zendes", "zendesk"), ("salesfo", "salesforce"), ("figm", "figma"),
        ("elasti", "elasticsearch"), ("datad", "datadog"),
    ]

    /// Questions typed halfway with `*` (M15: after Return a word's beginning matches only with `*`): the answer holds
    /// the whole name.
    private static func wordBeginning() -> [QueryDraft] {
        tools.enumerated().map { index, tool in
            let messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 2), QueryBook.cycle(QueryBook.writers, index), age: 9 + index,
                    "the \(tool.name) upgrade is done, I watched the dashboards for an hour", .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 1), QueryBook.cycle(QueryBook.writers, index + 4), age: 70 + 2 * index,
                    "does anyone have \(tool.name) admin access?", .about),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 7), QueryBook.cycle(QueryBook.writers, index + 8), age: 200 + index,
                    "\(tool.name) costs went up again this month", .about),
            ]
            return QueryDraft(.wordBeginning, tool.prefix + "*", words: [tool.prefix], anchors: [tool.name], messages)
        }
    }

    // MARK: Misspellings

    /// Words and how people misspell them.
    private static let misspelt: [(right: String, wrong: String)] = [
        ("calendar", "calender"), ("separate", "seperate"), ("necessary", "neccessary"), ("definitely", "definately"),
        ("occurred", "occured"), ("embarrassing", "embarassing"), ("accommodate", "accomodate"), ("privilege", "priviledge"),
        ("maintenance", "maintainance"), ("guarantee", "guarentee"), ("questionnaire", "questionaire"), ("recommend", "reccomend"),
        ("threshold", "threshhold"), ("liaison", "liason"),
    ]

    /// Questions typed with a mistake (rule 8, T1 to T5). Even questions: the mistake is written nowhere, so the
    /// results are the corrected query's (T4) and the answer holds the word spelt right. Odd questions: one person made
    /// the same mistake, so the typed query finds that message and shows it as typed; the correctly spelt messages are
    /// not mixed in (T3) and are outside the query.
    private static func misspelling() -> [QueryDraft] {
        misspelt.enumerated().map { index, pair in
            let rightAnswer = PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 1), QueryBook.cycle(QueryBook.writers, index + 3),
                age: 25 + index, "the \(pair.right) for the q3 planning is final, I shared it with everyone", index % 2 == 0 ? .answer : .outsideQuery)
            let rightOlder = PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 2), QueryBook.cycle(QueryBook.writers, index + 5),
                age: 140 + index, "the old \(pair.right) is in the shared drive", index % 2 == 0 ? .about : .outsideQuery)
            let messages =
                index % 2 == 0
                ? [rightAnswer, rightOlder]
                : [
                    rightAnswer, rightOlder,
                    PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 4), QueryBook.cycle(QueryBook.writers, index + 6), age: 60 + index,
                        "where is the \(pair.wrong) for the vendor review?", .answer),
                ]
            return QueryDraft(.misspelling, pair.wrong, anchors: [pair.right, pair.wrong], messages)
        }
    }

    // MARK: Several words

    /// Word pairs as the answer writes them; each first word belongs to its question alone, the second is common.
    private static let inOrder: [(String, String)] = [
        ("rollback", "plan"), ("hotfix", "branch"), ("postmortem", "doc"), ("runbook", "owner"), ("failover", "test"),
        ("backfill", "job"), ("checksum", "mismatch"), ("webhook", "retries"), ("sandbox", "account"), ("quota", "increase"),
        ("watermark", "logic"), ("handshake", "timeout"), ("outage", "window"), ("renewal", "date"),
    ]
    /// Pairs typed the other way round.
    private static let outOfOrder: [(String, String)] = [
        ("payroll", "cutoff"), ("offsite", "agenda"), ("vendor", "contract"), ("audit", "findings"), ("compliance", "training"),
        ("certificate", "expiry"), ("firewall", "rule"), ("badge", "access"), ("parking", "garage"), ("visa", "letter"),
        ("relocation", "package"), ("referral", "bonus"), ("promotion", "cycle"), ("survey", "results"),
    ]
    /// Pairs searched as a quoted phrase.
    private static let phrases: [(String, String, String)] = [
        ("escalation", "path", "paths"), ("chargeback", "dispute", "disputes"), ("subscription", "tier", "tiers"),
        ("discount", "code", "codes"), ("coupon", "expiry", "expiring"), ("newsletter", "issue", "issues"),
        ("webinar", "recording", "recordings"), ("booth", "layout", "layouts"), ("sponsor", "deck", "decks"),
        ("reseller", "margin", "margins"), ("churn", "analysis", "analyses"), ("cohort", "retention", "retentions"),
        ("funnel", "drop", "drops"), ("pricing", "experiment", "experiments"),
    ]
    /// Pairs whose answer is old.
    private static let oldAnswers: [(String, String)] = [
        ("snapshot", "schedule"), ("replica", "lag"), ("shard", "rebalance"), ("registry", "mirror"), ("installer", "crash"),
        ("profiler", "trace"), ("linter", "config"), ("toolchain", "upgrade"),
    ]
    /// Pairs whose answer sits in a conversation the viewer rarely opens.
    private static let rarelyOpened: [(String, String)] = [
        ("simulator", "crash"), ("tooltip", "copy"), ("carousel", "autoplay"), ("thumbnail", "cache"), ("mascot", "costume"),
        ("hoodie", "order"), ("sticker", "sheet"), ("lanyard", "colors"),
    ]

    /// The several-word classes.
    private static func twoWords() -> [QueryDraft] {
        var drafts: [QueryDraft] = []
        for (index, pair) in inOrder.enumerated() {
            drafts.append(QueryDraft(.wordsInOrder, "\(pair.0) \(pair.1)", anchors: [pair.0], pairMessages(pair, index: index, answerAge: 90)))
        }
        for (index, pair) in outOfOrder.enumerated() {
            // R5: typed "cutoff payroll", "the cutoff for the payroll" (in the typed order, within eight words) comes before
            // "payroll cutoff" (side by side, the other order); the answer is also newer and in a conversation used more,
            // so no weighting of the signals can put the other first.
            let shared = pairMessages(pair, index: index + 3, answerAge: 80)
            let messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 3), QueryBook.cycle(QueryBook.writers, index + 3), age: 40 + index,
                    "the \(pair.1) for the \(pair.0) needs one more pass", .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 3), QueryBook.cycle(QueryBook.writers, index + 4), age: 120 + index,
                    "the \(pair.0) \(pair.1) is final, I put it in the channel topic", .about),
            ] + shared.dropFirst(2)
            drafts.append(QueryDraft(.wordsOutOfOrder, "\(pair.1) \(pair.0)", anchors: [pair.0], messages))
        }
        for (index, phrase) in phrases.enumerated() {
            let (first, second, otherForm) = phrase
            let messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: 80 + index,
                    "agreed: the \(first) \(second) goes in the handbook this week", .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index + 3), QueryBook.cycle(QueryBook.writers, index + 2), age: 220 + index,
                    "is the \(first) \(second) written down anywhere?", .about),
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 2), QueryBook.cycle(QueryBook.writers, index + 4), age: 2,
                    "the \(second) for \(first) is still open", .outsideQuery),
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 3), QueryBook.cycle(QueryBook.writers, index + 5), age: 3,
                    "\(first) came up twice today, and the old \(second) too", .outsideQuery),
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 4), QueryBook.cycle(QueryBook.writers, index + 6), age: 1,
                    "the \(first) \(otherForm) are on the board", .outsideQuery),
            ]
            drafts.append(QueryDraft(.exactPhrase, "\"\(first) \(second)\"", words: [first, second], phrases: [[first, second]], anchors: [first], messages))
        }
        for (index, pair) in oldAnswers.enumerated() {
            let messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: 600 - 10 * index,
                    "decision for the record: the \(pair.0) \(pair.1) stays as it is, see the design doc", .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.medium, index), QueryBook.cycle(QueryBook.writers, index + 1), age: 300 - 5 * index,
                    "any news on the \(pair.1) of the \(pair.0)?", .about),
            ] + (1...3).map { day in
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + day), QueryBook.cycle(QueryBook.writers, index + day + 2), age: day,
                    "busy day: lots of questions in support, a \(pair.0) alert that cleared itself, the release blog post is late again, coffee machine is fixed, and someone asked about the \(pair.1) for next year",
                    .mentions)
            }
            drafts.append(QueryDraft(.oldAnswer, "\(pair.0) \(pair.1)", anchors: [pair.0], messages))
        }
        for (index, pair) in rarelyOpened.enumerated() {
            let messages = [
                PlantedMessage(QueryBook.cycle(QueryBook.rare, index), QueryBook.cycle(QueryBook.writers, index + 2), age: 30 + index,
                    "for anyone asking: the \(pair.0) \(pair.1) is settled, the details are in the folder", .answer),
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index + 3), age: 20 + index,
                    "the \(pair.1) question for the \(pair.0) is with legal", .about),
                PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 1), QueryBook.cycle(QueryBook.writers, index + 4), age: 2,
                    "long day: two launches, a \(pair.0) demo for sales, the printer is broken again, and the \(pair.1) came up at lunch",
                    .mentions),
            ]
            drafts.append(QueryDraft(.rarelyOpened, "\(pair.0) \(pair.1)", anchors: [pair.0], messages))
        }
        return drafts
    }

    /// The answer holds the pair adjacent and in order (old), "about" holds both close in the other order, "mentions"
    /// holds both far apart in a long recent message, and two recent messages hold one word each.
    private static func pairMessages(_ pair: (String, String), index: Int, answerAge: Int) -> [PlantedMessage] {
        [
            PlantedMessage(QueryBook.cycle(QueryBook.frequent, index), QueryBook.cycle(QueryBook.writers, index), age: answerAge + index,
                "the \(pair.0) \(pair.1) is final, I put it in the channel topic", .answer),
            PlantedMessage(QueryBook.cycle(QueryBook.medium, index), QueryBook.cycle(QueryBook.writers, index + 1), age: 40 + index,
                "the \(pair.1) for the \(pair.0) needs one more pass", .about),
            PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 2), QueryBook.cycle(QueryBook.writers, index + 2), age: 5,
                "weekly roundup: the \(pair.0) came up in two calls, the hiring loop is full, the new laptops arrived, the team lunch moved, and the \(pair.1) is still unclear",
                .mentions),
            PlantedMessage(QueryBook.cycle(QueryBook.frequent, index + 3), QueryBook.cycle(QueryBook.writers, index + 3), age: 1,
                "the \(pair.0) is on the board for tomorrow", nil),
        ]
    }

    /// `template` with its `%@` replaced by `word`.
    static func fill(_ template: String, _ word: String) -> String {
        template.replacing("%@", with: word)
    }
}
