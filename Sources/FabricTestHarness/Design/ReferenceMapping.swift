/// DESIGN.md 5.6's reference mapping (revision 3) as data: which of Slack's captures each surface or component is judged
/// against in light and in dark (primary references first), which have none, the captures whose excluded parts are
/// never imitated, and the captures colour is never taken from.
///
/// Captures are named `area/NNN`: the folder under `.build/design-refs/slack/` and the number their file names start
/// with. The critic cites a capture by that name and a region in the capture's own pixel grid, never by what it shows.
/// Ranges in the table (`dark-extra/003` to `dark-extra/011`) are written `dark-extra/003-011` here and expanded.
package enum ReferenceMapping {
    /// The mapping rows of DESIGN.md 5.6, in the table's order.
    package static let rows: [ReferenceRow] = [
        .row(
            ["s3", "c30", "c31"], light: ["messages/004", "dark-extra/013", "shell/020", "channel-header/001", "sidebar/041"],
            dark: ["visual-language/023", "dark-extra/003-011", "sidebar/042"],
            structure: ["shell/003", "shell/040", "shell/041", "shell/043", "visual-language/012"]),
        .row(
            ["s4", "c29", "c32", "c33", "c34"], light: ["sidebar/041", "sidebar/052", "sidebar/023", "people/015", "people/016"],
            dark: ["sidebar/042", "sidebar/046", "sidebar/043"], structure: ["sidebar/053-055"]),
        .row(
            ["s5"], light: ["shell/020", "people/001", "activity/029", "activity/030", "preferences/063"], dark: ["sidebar/025", "preferences/062"],
            structure: ["sidebar/033"]),
        .row(
            ["s6", "c63", "c64"], light: ["search/004-007", "search/018-021", "search/027"], dark: ["search/022", "search/033-035", "dark-extra/003"]),
        .row(
            ["s7", "c35"],
            light: [
                "channel-header/001", "channel-header/004", "channel-header/005", "channel-header/008", "channel-header/014", "messages/032",
                "messages/036", "messages/037",
            ], dark: ["channel-header/002", "dark-extra/008", "dark-extra/009"], structure: ["channel-header/012"]),
        .row(
            ["s8", "c40", "c41", "c42", "c45", "c46"],
            light: [
                "messages/004", "messages/008", "messages/009", "messages/010", "messages/013", "messages/023", "messages/025", "messages/059",
                "rich-content/002", "rich-content/004", "rich-content/006", "rich-content/019", "rich-content/024", "rich-content/027",
                "rich-content/041",
            ], dark: ["messages/001-003", "messages/063", "search/022", "dark-extra/004"]),
        .row(
            ["s8.4", "s8.5", "c49", "c50", "c51", "c65", "c66"],
            light: [
                "message-actions/002", "message-actions/004", "message-actions/015", "message-actions/016", "message-actions/061-064",
                "composer/033",
            ],
            dark: [
                "message-actions/006", "message-actions/012", "message-actions/026", "message-actions/056", "message-actions/059",
                "message-actions/066",
            ]),
        .row(
            ["s9", "c52", "c53", "c54"],
            light: [
                "threads/001", "threads/002", "threads/006", "threads/009", "threads/010", "threads/014", "threads/017", "threads/019",
                "threads/021",
            ], dark: ["dark-extra/004"]),
        .row(["c43"], light: ["rich-content/041", "rich-content/046", "rich-content/061"]),
        .row(["s10", "c48", "c59"], light: ["threads/021", "composer/043", "composer/045", "composer/054", "composer/055"]),
        .row(
            ["s11", "c55", "c56", "c57", "c58", "c61"],
            light: [
                "composer/001", "composer/004", "composer/009", "composer/010", "composer/016", "composer/018", "composer/020", "composer/026",
                "composer/036", "composer/039", "composer/040",
            ], dark: ["composer/029", "composer/042", "composer/052", "dark-extra/001", "dark-extra/009", "dark-extra/010"]),
        .row(["s12"], light: ["states/039", "rich-content/064"]),
        .row(
            ["s13"],
            light: [
                "channel-management/021", "channel-management/022", "channel-management/025", "channel-header/039", "channel-header/062",
                "people/022", "people/023", "people/027",
            ], dark: ["channel-management/028", "channel-management/030", "channel-management/031", "dark-extra/007"]),
        .row(["s14", "c47"], light: ["messages/026", "messages/027", "states/028", "states/029", "states/046"]),
        .row(
            ["s15", "c60"], light: ["people/066", "channel-management/047", "channel-management/048", "messages/036", "states/066"],
            dark: ["states/068"]),
        .row(["s16"], light: ["channel-management/041", "channel-management/045", "channel-management/046"], dark: ["channel-management/042"]),
        .row(
            ["s17", "s18", "c67"],
            light: [
                "people/069", "composer/049", "channel-management/005", "channel-management/015", "channel-management/022",
                "channel-management/032",
            ], dark: ["channel-management/028", "channel-management/031", "channel-management/034"]),
        .row(["s19"], light: ["shell/018", "shell/022", "preferences/063"], dark: ["sidebar/025", "preferences/062"]),
        .row(
            ["s20", "c36", "c37"], light: ["states/026", "states/033", "states/034", "states/036", "states/037", "states/038"],
            dark: ["states/021"]),
        .row(["s21"], light: ["states/026", "states/030", "states/032", "states/035"]),
        .row(
            ["s22", "s23"],
            light: [
                "states/001", "states/003", "states/004", "states/005", "states/006", "states/009", "states/011", "states/012", "states/017",
                "states/019", "states/061", "states/062", "preferences/072",
            ]),
        .row(
            ["s24"], light: ["preferences/003", "preferences/026", "preferences/040", "preferences/056", "preferences/057", "preferences/059"],
            dark: ["preferences/004", "preferences/027"]),
        .row(
            ["s25"], light: ["huddles/013", "huddles/018", "huddles/020", "huddles/028", "huddles/029", "huddles/053", "glass/077", "glass/078"],
            dark: ["huddles/025", "huddles/026", "huddles/032", "huddles/033"]),
        .row(["s26"], light: ["rich-content/043", "rich-content/061"]),
        .row(["s29"], light: ["message-actions/015", "message-actions/016", "channel-header/017"], dark: ["message-actions/026"]),
        .row(["s30", "c68"], light: ["states/046-050", "states/052", "states/055", "states/057"]),
        .row(
            ["s31", "c38"], light: ["states/063", "states/066", "states/070-072", "states/077"], dark: ["states/069", "states/078"],
            structure: ["dark-extra/006", "dark-extra/012"]),
        .row(["s32"], light: ["visual-language/029", "composer/051", "shell/057"]),
        .row(["glass"], light: ["glass/011", "glass/032", "glass/038", "glass/049"], dark: ["glass/077", "glass/078"]),
    ]

    /// The surfaces and components with no capture, judged against their section, the approved renders and the Slack
    /// parts they are built from (5.6's inventions): blockers only for structure, a wrong component, glass misuse, red
    /// misuse, drift or illegible text.
    package static let withoutCapture: Set<String> = ["c44"]

    /// Captures whose excluded parts (1.4) are never drawn, stubbed or hinted at.
    package static let neverImitated: [String] = expand([
        "shell/005", "shell/006", "shell/031", "shell/033", "shell/034", "shell/044", "shell/048-050", "shell/062", "shell/063",
        "sidebar/010", "sidebar/021", "sidebar/022", "sidebar/029", "sidebar/030", "sidebar/043", "sidebar/045", "sidebar/059",
        "channel-header/006", "channel-header/024", "channel-header/025", "channel-header/053", "channel-header/066",
        "channel-management/003", "channel-management/008", "channel-management/013", "channel-management/023", "channel-management/035",
        "channel-management/036", "channel-management/049", "channel-management/051", "composer/011", "composer/012", "composer/017",
        "composer/025", "composer/057-059", "rich-content/017", "rich-content/022", "rich-content/025", "rich-content/058",
        "rich-content/059", "messages/017", "messages/039", "message-actions/003", "message-actions/044", "message-actions/048",
        "message-actions/073", "threads/016", "threads/025", "threads/026", "threads/028", "threads/042", "activity/002", "activity/006",
        "activity/008", "activity/012", "activity/035-037", "activity/043", "search/008", "search/010", "search/016", "search/026",
        "search/039", "huddles/009", "huddles/014-017", "huddles/023", "people/028", "people/036", "people/048", "people/049", "people/057",
        "people/060", "people/071", "preferences/016", "preferences/019", "preferences/029", "preferences/030", "preferences/034",
        "preferences/046", "states/002", "states/014", "states/040-042", "visual-language/021",
    ])

    /// Captures colour is never taken from (other variants, themes and eras); structure may still count where the
    /// mapping says so.
    package static let colourNeverTakenFrom: [String] = expand([
        "visual-language/005", "visual-language/007", "shell/002", "shell/003", "sidebar/008", "sidebar/010", "sidebar/005", "sidebar/021",
        "visual-language/025", "shell/058", "shell/059", "sidebar/064", "sidebar/065", "threads/048", "channel-header/069", "sidebar/033",
        "sidebar/036", "sidebar/038", "sidebar/039", "sidebar/056", "sidebar/057", "dark-extra/012",
    ])

    /// The captures `subject` is judged against, primary first (light, then dark, then structure-only), or none for a
    /// subject without a capture.
    package static func captures(for subject: String) -> [CaptureReference] {
        rows.first { $0.subjects.contains(subject) }?.captures ?? []
    }

    /// `names` with each range (`area/003-011`) written out (`area/003` to `area/011`).
    package static func expand(_ names: [String]) -> [String] {
        names.flatMap { name -> [String] in
            let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                return [name]
            }
            let bounds = parts[1].split(separator: "-").compactMap { Int($0) }
            guard bounds.count == 2, bounds[0] <= bounds[1] else {
                return [name]
            }
            return (bounds[0]...bounds[1]).map { number in
                let digits = String(number)
                return parts[0] + "/" + String(repeating: "0", count: max(0, 3 - digits.count)) + digits
            }
        }
    }
}

/// One row of the mapping: the surfaces and components it covers and their captures.
package struct ReferenceRow: Sendable, Equatable {
    /// Surface and component names, lower case (`s4`, `c29`, `s8.4`).
    package let subjects: [String]
    /// The captures, primary first.
    package let captures: [CaptureReference]

    /// A row from its parts.
    package init(subjects: [String], captures: [CaptureReference]) {
        self.subjects = subjects
        self.captures = captures
    }

    /// A row for `subjects` from its light, dark and structure-only captures, ranges expanded.
    package static func row(_ subjects: [String], light: [String], dark: [String] = [], structure: [String] = []) -> ReferenceRow {
        let captures =
            ReferenceMapping.expand(light).map { CaptureReference(id: $0, mode: .light) }
            + ReferenceMapping.expand(dark).map { CaptureReference(id: $0, mode: .dark) }
            + ReferenceMapping.expand(structure).map { CaptureReference(id: $0, mode: .structureOnly) }
        return ReferenceRow(subjects: subjects, captures: captures)
    }
}

/// One capture a surface is judged against, and what of it counts.
package struct CaptureReference: Sendable, Equatable {
    /// The capture's name, `area/NNN`.
    package let id: String
    /// The renders it is judged against.
    package let mode: CaptureMode

    /// A reference from its parts.
    package init(id: String, mode: CaptureMode) {
        self.id = id
        self.mode = mode
    }
}

/// Which renders a capture judges (DESIGN.md 5.6, "How each mode is judged").
package enum CaptureMode: String, Sendable, Equatable {
    /// Light renders: structure, placement and colour.
    case light
    /// Dark renders: structure, placement and colour.
    case dark
    /// Layout only; its colours do not count.
    case structureOnly = "structure-only"
}
