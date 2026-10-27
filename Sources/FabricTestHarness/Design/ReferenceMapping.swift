/// DESIGN.md 5.6's reference mapping as data: which of the owner's Messages captures each surface or component is
/// judged against (primary references first), which surfaces have none, and which captures show excluded features and
/// are never imitated.
///
/// Captures are named by their number (`09`, `10a`), the prefix of their file names in the owner's folder; the critic
/// cites them by that number and a region in points, never by what they show.
package enum ReferenceMapping {
    /// The mapping rows of DESIGN.md 5.6, in the table's order.
    package static let rows: [ReferenceRow] = [
        ReferenceRow(subjects: ["s3"], captures: [.of("09"), .of("10a"), .of("08"), .of("12"), .of("33", note: "with Details")]),
        ReferenceRow(
            subjects: ["s4", "c2", "c3", "c4"],
            captures: [
                .of("08"), .of("09"), .of("42"), .of("50b", note: "pinned selection"), .of("41b", note: "filtered"),
                .of("28", note: "inactive selection"), .of("44", note: "scope caption only"),
            ]),
        ReferenceRow(subjects: ["s5"], captures: [.of("41a"), .of("41b")]),
        ReferenceRow(subjects: ["s6"], captures: [.of("38"), .of("39"), .of("40")]),
        ReferenceRow(subjects: ["s7", "c16", "c23"], captures: [.of("09"), .of("50a"), .of("18"), .of("33")]),
        ReferenceRow(
            subjects: ["s8", "c5", "c6", "c7", "c8", "c11"],
            captures: ["09", "10a", "10b", "19a", "20", "23c", "24d", "24j", "26a", "29b", "30b", "50a"].map { .of($0) }),
        ReferenceRow(subjects: ["c9"], captures: ["12", "13", "14", "50a", "50c"].map { .of($0) }),
        ReferenceRow(subjects: ["s9", "c10", "c27"], captures: ["09", "16", "17", "19b"].map { .of($0) }),
        ReferenceRow(subjects: ["c24"], captures: ["24a", "49a", "49b", "49c", "49d"].map { .of($0) }),
        ReferenceRow(subjects: ["c25"], captures: ["10a", "27b", "27d", "27e", "27h", "33"].map { .of($0) }),
        ReferenceRow(subjects: ["c26"], captures: ["18", "19a", "19b"].map { .of($0) }),
        ReferenceRow(subjects: ["s10"], captures: [.of("06"), .of("09", note: "Delivered only")]),
        ReferenceRow(
            subjects: ["s11", "c13"],
            captures: ["04", "09", "16", "17", "21", "22", "23a", "24a", "24c", "25", "27a", "29a", "30a"].map { .of($0) }),
        ReferenceRow(subjects: ["s12"], captures: [.of("06", note: "Delivered only")]),
        ReferenceRow(subjects: ["s13", "c17"], captures: ["33", "34a", "34b", "50b"].map { .of($0) }),
        ReferenceRow(subjects: ["s17"], captures: ["01", "02", "03"].map { .of($0) }),
        ReferenceRow(subjects: ["s24"], captures: [.of("45a", note: "structure and form style only")]),
        ReferenceRow(subjects: ["s26"], captures: ["27e", "27f", "27g", "28"].map { .of($0) }),
        ReferenceRow(subjects: ["s29"], captures: [.of("12"), .of("22"), .of("24a"), .of("41a"), .of("10a", note: "the menu bar")]),
        ReferenceRow(subjects: ["s30"], captures: [.of("43")]),
        ReferenceRow(subjects: ["s31", "c21"], captures: [.of("40"), .of("44")]),
    ]

    /// The surfaces with no capture, judged against the spec, LANG and the HIG only (blockers only for structure,
    /// wrong components, glass misuse, red misuse and illegible text).
    package static let withoutCapture: Set<String> = [
        "s14", "s15", "s16", "s18", "s19", "s20", "s21", "s22", "s23", "s25", "s27", "s28", "c12",
    ]

    /// Captures of features DESIGN.md 1.4 excludes, which the critic never imitates.
    package static let neverImitated: [String] = [
        "22", "23a", "23b", "23c", "31", "32a", "32b", "35a", "35b", "36a", "37a", "37b", "37c", "44", "45b", "45c",
    ]

    /// The captures `subject` is judged against, primary first, or none for a surface without a capture.
    package static func captures(for subject: String) -> [CaptureReference] {
        rows.first { $0.subjects.contains(subject) }?.captures ?? []
    }
}

/// One row of the mapping: the surfaces and components it covers and their captures.
package struct ReferenceRow: Sendable, Equatable {
    /// Surface and component names, lower case (`s4`, `c2`).
    package let subjects: [String]
    /// The captures, primary first.
    package let captures: [CaptureReference]

    /// A row from its parts.
    package init(subjects: [String], captures: [CaptureReference]) {
        self.subjects = subjects
        self.captures = captures
    }
}

/// One capture a surface is judged against, with the part of it that counts.
package struct CaptureReference: Sendable, Equatable {
    /// The capture's number (`09`, `10a`).
    package let id: String
    /// What of the capture counts, when not all of it does ("Delivered only").
    package let note: String?

    /// A reference from its parts.
    package init(id: String, note: String?) {
        self.id = id
        self.note = note
    }

    /// A reference to capture `id`, with a note when only part of it counts.
    package static func of(_ id: String, note: String? = nil) -> CaptureReference {
        CaptureReference(id: id, note: note)
    }
}
