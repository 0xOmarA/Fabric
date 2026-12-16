/// The fixed people and conversations of the generated company, and the generated people around them. Every name is
/// invented for the corpus.
enum CompanyCast {
    /// The people every seed has, by handle: the viewer, the look-alike names the name questions search for, the writers
    /// of the planted messages, and one person the viewer has never exchanged a message with (R8).
    static let fixed: [(name: String, handle: String)] = [
        ("Robin Hale", "robin"),
        ("Daniel Kim", "dkim"), ("Daniel Kim", "dkim2"), ("Sara Lopez", "slopez"), ("Sarah Lopez", "sarahl"), ("Jon Berg", "jberg"),
        ("John Berg", "johnb"), ("Mohammed Haddad", "mhaddad"), ("Muhammad Haddad", "muhammadh"), ("Li Wei", "liwei"),
        ("Wei Li", "weili"), ("Ana Costa", "acosta"), ("Anna Costa", "annac"),
        ("Priya Raman", "praman"), ("Tomás Ortega", "tortega"), ("Grace Okafor", "gokafor"), ("Lukas Weber", "lweber"),
        ("Chloé Martin", "cmartin"), ("Yuki Tanaka", "ytanaka"), ("Hana Novak", "hnovak"), ("Diego Ramos", "dramos"),
        ("Fatima Zahra", "fzahra"), ("Mei Chen", "mchen"), ("Noah Fischer", "nfischer"), ("Ivan Petrov", "ipetrov"),
        ("Carmen Vidal", "cvidal"),
        ("Quentin Marsh", "qmarsh"),
    ]

    /// Positions of the people whose names questions search for: their names never appear in filler text.
    static let searchedNames = 1...12
    /// The handle of the person nobody exchanges messages with.
    static let stranger = "qmarsh"

    /// First names of generated people (none is a searched name or a searched word).
    static let firstNames = [
        "Alex", "Sam", "Jordan", "Taylor", "Morgan", "Casey", "Riley", "Jamie", "Avery", "Quinn", "Maya", "Nina", "Lena", "Mira",
        "Tara", "Ines", "Lucia", "Sofia", "Emma", "Olivia", "Ethan", "Lucas", "Mateo", "Leo", "Felix", "Hugo", "Oscar", "Theo",
        "Max", "Ben", "Tom", "Nils", "Jonas", "Erik", "Lars", "Anton", "Pavel", "Igor", "Dmitri", "Rania", "Yara", "Layla", "Nour",
        "Karim", "Samir", "Tariq", "Hamza", "Bilal", "Zainab", "Amara", "Chidi", "Ngozi", "Tunde", "Kwame", "Akira", "Haruto",
        "Sakura", "Jun", "Hiro", "Xin", "Lan", "Ming", "Hao", "Yan", "Arjun", "Rohan", "Kavya", "Ananya", "Diya", "Isha", "Vikram",
        "Neha", "Pedro", "Joao", "Rafael", "Camila", "Valentina", "Bruno", "Marco", "Giulia", "Paolo", "Chiara", "Sven", "Astrid",
        "Freya", "Ingrid", "Bjorn", "Kai", "Noa", "Eli", "Ari", "Dana", "Gil", "Tal", "Yael",
    ]

    /// Last names of generated people.
    static let lastNames = [
        "Andersen", "Becker", "Brooks", "Carter", "Chang", "Clarke", "Diaz", "Evans", "Fernandes", "Garcia", "Gupta", "Hansen",
        "Hayes", "Hoffmann", "Ibrahim", "Ito", "Jensen", "Kaur", "Khan", "Kowalski", "Kumar", "Larsen", "Lindqvist", "Mendes",
        "Meyer", "Moreau", "Murphy", "Nakamura", "Nguyen", "Olsen", "Patel", "Perez", "Reyes", "Richter", "Rivera", "Schmidt",
        "Silva", "Singh", "Suzuki", "Torres", "Wagner", "Walsh", "Yamamoto", "Zhou", "Abara", "Bianchi", "Conti", "Dahl",
        "Eriksen", "Ferrari", "Greco", "Holm", "Ivanova", "Jovanovic", "Kovacs", "Lund", "Moretti", "Ortiz", "Pham", "Santos",
        "Tran", "Vargas", "Weiss", "Yilmaz", "Zimmer",
    ]

    /// How many people the company has.
    static let headcount = 160

    /// Public channels, most active first, with the days of the last 14 the viewer opened each.
    static let channels: [(name: String, openDays: Int)] = [
        ("general", 14), ("engineering", 12), ("eng-backend", 10), ("deploys", 9), ("infra", 8), ("standup", 14), ("product", 6),
        ("random", 4), ("design", 2), ("support", 2), ("sales", 2), ("data", 2), ("platform", 2), ("docs", 2), ("qa", 2),
        ("release", 2), ("api", 2), ("growth", 2), ("marketing", 2), ("incidents", 5), ("security", 1), ("eng-frontend", 3),
        ("eng-mobile", 1), ("hiring", 1), ("people-ops", 1), ("finance", 1), ("customer-success", 1), ("oncall", 3),
        ("announcements", 2), ("watercooler", 1), ("eng-backend-alerts", 1), ("infra-costs", 1), ("design-crit", 1),
        ("support-escalations", 1), ("sales-ops", 1), ("data-eng", 1), ("berlin-office", 1), ("paris-office", 1),
        ("madrid-office", 1), ("dubai-office", 1), ("shanghai-office", 1), ("tokyo-office", 1), ("legal", 0), ("partnerships", 0),
        ("old-website", 0), ("facilities", 0),
    ]

    /// Private channels with the viewer's open days.
    static let privateGroups: [(name: String, openDays: Int)] = [
        ("leads", 6), ("exec-staff", 1), ("launch-war-room", 2), ("offsite-planning", 1), ("comp-review", 0), ("security-response", 1),
        ("board-prep", 0), ("interview-loop", 1),
    ]

    /// The language each office channel is mostly written in.
    static let officeLanguages: [String: FillerLanguage] = [
        "berlin-office": .german, "paris-office": .french, "madrid-office": .spanish, "dubai-office": .arabic,
        "shanghai-office": .chinese, "tokyo-office": .japanese,
    ]
}
