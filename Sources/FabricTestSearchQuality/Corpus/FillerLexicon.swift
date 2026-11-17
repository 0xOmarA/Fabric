/// The words and templates of filler messages: the everyday chat around the planted answers. Lists are in frequency
/// order and drawn with Zipf's law, so common words are common and rare words rare, as ranking by term statistics
/// expects of real text.
///
/// No filler word is a word any question searches for, in any form (`QueryBook`'s anchors; `CorpusTests` checks every
/// generated message), but filler does hold those words inside other words ("research", "report", "design",
/// "start", "message"), as real chat does: that is the trap of the owner's report ("search" finding "research").
package enum FillerLexicon {
    /// Things people work on, most talked about first.
    static let components = [
        "api", "build", "dashboard", "staging", "prod", "web app", "ios app", "android app", "login page", "ci", "database",
        "worker", "queue", "cache", "scheduler", "auth service", "notifications", "checkout", "settings page", "onboarding",
        "admin panel", "reports page", "export", "import job", "payments", "email service", "sidebar", "data pipeline",
        "etl job", "metrics", "alerts", "status page", "docs site", "feature flags", "load balancer", "cdn", "dns", "vpn",
        "sso", "ldap sync", "cron", "image resizer", "video player", "chat widget", "help center", "invite flow",
        "team settings", "permissions", "roles", "session store", "token service", "upload service", "file preview",
        "design system", "icon set", "color tokens", "dark mode", "mobile nav", "deep links", "push service", "sdk",
        "cli", "graphql layer", "rest endpoints", "message bus", "event store", "storage bucket", "backup job",
        "kafka consumer", "redis cluster", "nginx config", "helm chart", "ingress", "service mesh", "secrets manager",
        "cost dashboard", "usage export", "partner portal", "customer portal", "analytics", "experiments service",
        "suggestions engine", "ranking model", "spam filter", "moderation queue", "glossary service", "pdf renderer",
        "ical sync", "timezone handling", "currency rounding", "tax engine", "address field", "phone verification",
        "captcha", "password reset", "two factor", "activity trail", "data retention", "gdpr export", "consent banner",
        "cookie banner", "landing page", "blog", "careers page", "press kit", "status emails", "weekly digest",
        "slack bot", "jira sync", "on-call rotation", "incident bot", "release train", "canary", "smoke tests",
        "integration tests", "unit tests", "e2e suite", "flaky test", "test fixtures", "seed data", "dev env",
    ]

    /// Verbs as (base, past, -ing), most used first.
    static let verbs: [(String, String, String)] = [
        ("fix", "fixed", "fixing"), ("check", "checked", "checking"), ("update", "updated", "updating"),
        ("look into", "looked into", "looking into"), ("deploy", "deployed", "deploying"), ("test", "tested", "testing"),
        ("review", "reviewed", "reviewing"), ("merge", "merged", "merging"), ("debug", "debugged", "debugging"),
        ("clean up", "cleaned up", "cleaning up"), ("refactor", "refactored", "refactoring"), ("write", "wrote", "writing"),
        ("move", "moved", "moving"), ("rename", "renamed", "renaming"), ("split", "split", "splitting"),
        ("remove", "removed", "removing"), ("add", "added", "adding"), ("try", "tried", "trying"),
        ("restart", "restarted", "restarting"), ("pair on", "paired on", "pairing on"), ("document", "documented", "documenting"),
        ("profile", "profiled", "profiling"), ("simplify", "simplified", "simplifying"), ("unblock", "unblocked", "unblocking"),
        ("triage", "triaged", "triaging"), ("estimate", "estimated", "estimating"), ("demo", "demoed", "demoing"),
    ]

    /// Short descriptions.
    static let adjectives = [
        "slow", "broken", "flaky", "down", "fine", "green", "red", "weird", "stuck", "noisy", "fast", "stable", "laggy",
        "empty", "stale", "huge", "tiny", "confusing", "outdated", "missing",
    ]

    /// Nouns that follow a component.
    static let things = [
        "issue", "bug", "change", "config", "test", "timeout", "error", "copy", "layout", "deck", "spec", "ticket", "branch",
        "doc", "estimate", "rollout script", "screenshot", "query", "endpoint", "dependency", "warning", "crash", "flag",
        "cleanup", "experiment", "proposal", "draft", "checklist", "estimate sheet", "diagram",
    ]

    /// How a status line ends.
    static let statuses = [
        "all green", "looks good", "still flaky", "waiting on review", "done", "half done", "blocked on infra",
        "should be fine now", "not sure yet", "will follow up", "needs another pass", "ready for qa",
    ]

    /// Meetings.
    static let meetings = ["standup", "1:1", "planning", "sync", "demo", "design review", "all hands", "retro meeting", "kickoff", "interview"]

    /// Days.
    static let days = ["monday", "tuesday", "wednesday", "thursday", "friday", "tomorrow", "today", "next week"]

    /// Times of day.
    static let times = ["9am", "10am", "10:30", "11am", "noon", "1pm", "2pm", "3pm", "3:30", "4pm", "5pm"]

    /// Platforms.
    static let platforms = ["safari", "chrome", "firefox", "ios 18", "android 15", "windows", "the desktop app"]

    /// Emoji, most used first.
    static let emoji = ["👍", "🙏", "🎉", "😅", "👀", "🔥", "✅", "😂", "🚀", "🤔", ":+1:", ":tada:", ":eyes:"]

    /// snake_case and dotted identifiers of the codebase.
    static let identifiers = [
        "enable_new_nav", "user_id", "request_timeout", "max_retries", "batch_size", "cache_ttl", "is_admin", "org_id",
        "created_at", "updated_at", "dry_run", "use_v2_parser", "worker.concurrency", "db.pool_size", "feature.dark_mode",
    ]

    /// Folders and files of the codebase.
    static let folders = ["src/api", "src/web", "src/workers", "lib/auth", "app/models", "config", "scripts", "infra/tf-modules"]
    /// File names.
    static let files = ["handler", "client", "routes", "schema", "utils", "index", "middleware", "settings", "queue", "retry"]
    /// File extensions.
    static let extensions = ["ts", "go", "py", "swift", "rb", "yaml", "sql"]

    /// Hosts of links.
    static let hosts = ["docs.example.com", "github.example.com", "metrics.internal.example.com", "wiki.example.com", "figjam.example.com"]

    /// English filler, each slot in braces (`FillerTemplate`).
    static let english = [
        "can someone take a look at {pr}? it touches the {comp}",
        "{verbed} the {comp} {thing}, {status}",
        "standup: yesterday {verbed} {comp}, today {verbing} {comp2}, no blockers",
        "standup: {verbing} {comp} and {comp2}. blocked on {name}",
        "thanks {name}! {emoji}",
        "lgtm {emoji}",
        "+1",
        "on it",
        "nice work {emoji}",
        "ty",
        "will do",
        "makes sense",
        "agreed",
        "is the {comp} {adj} for anyone else?",
        "{comp} looks {adj} again, {verbing} it now",
        "can we move the {meeting} to {day} {time}?",
        "reminder: {meeting} at {time}",
        "heads up, I'm out {day}, {name} is covering",
        "merged {pr}, {verbing} {comp} next",
        "opened {ticket} for the {comp} {thing}",
        "see {path} line {num}",
        "the {ident} flag is still on in staging",
        "dashboard: {link}",
        "{mention} could you {verb} the {comp} {thing} when you get a chance?",
        "I think we should {verb} the {comp} before {day}",
        "quick question about the {comp}: do we still need {ident}?",
        "{comp} p95 went from {ms}ms to {ms2}ms after the last deploy",
        "deploy of {comp} {status}",
        "rolling back {comp}, the {thing} is {adj}",
        "anyone know who owns the {comp}?",
        "I'll {verb} it after lunch",
        "pushed a fix, can you {verb} it? {link}",
        "did we ever decide on the {comp} {thing}?",
        "a customer says the {comp} is {adj} on {platform}",
        "we have {num} open tickets on the {comp}",
        "design review for the {comp} moved to {day}",
        "I {verbed} {path}, tests are green",
        "the {comp} research from last quarter might help",
        "{name} is doing user research on the {comp} this week",
        "researchers asked for access to the {comp} data",
        "the build is {adj} again {emoji}",
        "sorry, missed this. {verbing} now",
        "pairing with {name} on the {comp} this afternoon",
        "the playbook for the {comp} needs an update",
        "filed {ticket}, low priority",
        "we hit the limit on the {comp} again",
        "is {ident} still used anywhere?",
        "{num} failing tests in the {comp}, looking",
        "OOO {day}",
        "happy friday everyone {emoji}",
        "coffee?",
        "lunch at {time}?",
        "who's in the office {day}?",
        "congrats {name}! {emoji}",
        "the multitenant setup for the {comp} is next quarter",
        "unthrottled requests are hitting the {comp}",
        "please start the {comp} checklist before the release",
        "the {comp} report is in the shared folder, I added a chart",
        "support says the {comp} message is confusing",
        "storage usage on the {comp} is up {num}%",
        "the {comp} page has an empty state now",
        "I'll take the {comp} part of the {thing}",
        "can you share the doc? {link}",
        "{name} and I {verbed} the {comp} together, it was a mess",
        "the backlog for the {comp} is getting long",
        "updated the {comp} {thing} with your comments",
        "{comp}: {verbing} the {thing} now, eta {time}",
        "who can review {pr}? small one",
        "I don't think the {comp} {thing} is ours",
        "moving this to a thread",
        "any update on {ticket}?",
        "the {comp} logic is in {path}",
        "our impact on the {comp} was bigger than expected",
        "let me know if you need anything from me on the {comp}",
        "we should probably {verb} the {comp} {thing} first",
        "the {comp} {thing} is {adj}, I'm on it {emoji}",
        "does the {comp} support {platform}?",
        "kicked off the {comp} build again",
        "the email to customers about the {comp} went out",
        "is the {meeting} still happening {day}?",
        "the {comp} part is done, the rest is {status}",
    ]

    /// German filler.
    static let german = [
        "Kannst du dir {pr} ansehen?", "Ich bin {day} nicht da, {name} übernimmt.", "Das {comp} ist wieder langsam.",
        "Danke {name}! {emoji}", "Das Treffen ist auf {time} verschoben.", "Wer kümmert sich um {ticket}?",
        "Die Tests laufen wieder grün.", "Kurze Frage zum {comp}: brauchen wir {ident} noch?", "Bin gleich da.",
        "Mittagessen um {time}?", "Ich schaue mir das {comp} heute an.", "Der Build ist schon wieder rot {emoji}",
    ]

    /// French filler.
    static let french = [
        "Tu peux regarder {pr} ?", "Je suis absent {day}, {name} me remplace.", "Le {comp} est encore lent.",
        "Merci {name} ! {emoji}", "Le point est décalé à {time}.", "Qui s'occupe de {ticket} ?",
        "Les tests sont de nouveau verts.", "Petite question sur le {comp} : on a encore besoin de {ident} ?", "J'arrive.",
        "Déjeuner à {time} ?", "Je regarde le {comp} cet après-midi.", "Le build est encore cassé {emoji}",
    ]

    /// Spanish filler.
    static let spanish = [
        "¿Puedes revisar {pr}?", "{day} no estoy, {name} me cubre.", "El {comp} va lento otra vez.", "¡Gracias {name}! {emoji}",
        "La llamada se movió a las {time}.", "¿Quién lleva {ticket}?", "Los tests vuelven a estar en verde.",
        "Una pregunta sobre el {comp}: ¿seguimos necesitando {ident}?", "Ya voy.", "¿Comemos a las {time}?",
        "Hoy miro el {comp}.", "El build está roto otra vez {emoji}",
    ]

    /// Arabic filler.
    static let arabic = [
        "هل يمكنك مراجعة {pr}؟", "سأكون غائبا {day}، {name} سيغطي.", "{comp} بطيء مرة أخرى.", "شكرا {name}! {emoji}",
        "تم تأجيل الاجتماع إلى {time}.", "من يتابع {ticket}؟", "الاختبارات ناجحة الآن.", "سؤال سريع عن {comp}",
        "قادم حالا.", "غداء الساعة {time}؟", "سأنظر في {comp} اليوم.",
    ]

    /// Chinese filler.
    static let chinese = [
        "可以帮忙看一下{pr}吗？", "我{day}请假，{name}会接手。", "{comp}又变慢了。", "谢谢{name}！{emoji}", "会议改到{time}了。",
        "谁在跟进{ticket}？", "测试又通过了。", "关于{comp}的一个问题", "马上到。", "{time}一起吃午饭？", "我今天看一下{comp}。",
    ]

    /// Japanese filler.
    static let japanese = [
        "{pr}を見てもらえますか？", "{day}は休みます、{name}さんが対応します。", "{comp}がまた遅いです。", "ありがとう{name}さん！{emoji}",
        "会議を{time}に変更しました。", "{ticket}の担当は誰ですか？", "テストが通りました。", "{comp}について質問です",
        "すぐ行きます。", "{time}にランチどうですか？", "今日{comp}を確認します。",
    ]

    /// Short replies under a quote.
    static let quoteReplies = ["agreed", "this 👆", "+1 to this", "not sure about this part", "yes, exactly", "can you say more?"]

    /// Every word filler can write before typing mistakes, folded: the words of every list and every template's text.
    package static let vocabulary: Set<String> = {
        /// Every list and template.
        let lists: [[String]] = [
            components, verbs.flatMap { [$0.0, $0.1, $0.2] }, adjectives, things, statuses, meetings, days, times, platforms, emoji,
            identifiers, folders, files, extensions, hosts, ["https"], FillerWriter.oldTrackerNotes, quoteReplies, CompanyCast.firstNames, CompanyCast.lastNames,
            CompanyCast.fixed.map(\.name),
        ] + FillerLanguage.allCases.map(templates)
        return Set(lists.flatMap { $0 }.flatMap(ReferenceText.foldedWords))
    }()

    /// The templates of `language`.
    package static func templates(_ language: FillerLanguage) -> [String] {
        switch language {
        case .english: english
        case .german: german
        case .french: french
        case .spanish: spanish
        case .arabic: arabic
        case .chinese: chinese
        case .japanese: japanese
        }
    }
}

/// The languages filler is written in.
package enum FillerLanguage: CaseIterable, Sendable {
    /// Most messages.
    case english
    /// The Berlin office.
    case german
    /// The Paris office.
    case french
    /// The Madrid office.
    case spanish
    /// The Dubai office.
    case arabic
    /// The Shanghai office.
    case chinese
    /// The Tokyo office.
    case japanese
}
