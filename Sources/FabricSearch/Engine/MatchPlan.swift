/// How the reader asks FTS5 for an `EngineQuery`'s matches and reads each match's grade and positions (search engine
/// options 4.5; spec R4, R5).
///
/// The plan writes the MATCH expression and remembers what each of its phrases stands for: FTS5 numbers phrases in
/// the order they appear in the expression, and `fabric_instances(search_text)` (FabricSQLite's `FTS5Bridge`) reports
/// every matched instance as that number, the column and the position. `evaluate` turns a row's instances into the
/// grade of each clause at each position and the closeness of the clauses.
///
/// ```swift
/// let plan = MatchPlan(query)
/// // SELECT rowid, fabric_instances(search_text) FROM search_text WHERE search_text MATCH ?1 ORDER BY rowid DESC
/// let matches = plan.evaluate(try MatchInstances(blob: row.instances))
/// let points = matches.quality.map(\.rawValue) + matches.closeness.rawValue   // R10's first two terms
/// ```
package struct MatchPlan: Sendable, Equatable {
    /// What one phrase of the expression stands for.
    package enum Role: Sendable, Equatable {
        /// An alternative of clause `clause`: a match earns `grade`; a match of a compound-part mark (`partMark`)
        /// marks the position as a part, which caps the clause's grade there at `part` (M11).
        case clause(Int, grade: MatchGrade, partMark: Bool)
        /// A field token or an excluded clause: it decides the match set and earns nothing.
        case filter
    }

    /// The MATCH text, or nil when the query has nothing that must match (only exclusions, or nothing at all).
    package let expression: String?
    /// The role of each phrase, by phrase number.
    package let roles: [Role]
    /// How many token positions each clause spans: 1 for a term, the number of words for a phrase (adjacency, R5).
    package let clauseLengths: [Int]

    /// The plan of `query`.
    package init(_ query: EngineQuery) {
        var roles: [Role] = []
        var positives: [String] = []
        var lengths: [Int] = []
        var impossible = false
        for (index, clause) in query.clauses.enumerated() {
            guard let (text, length) = Self.clause(clause, index: index, roles: &roles, filter: false) else {
                impossible = true
                continue
            }
            positives.append(text)
            lengths.append(length)
        }
        for group in query.fieldGroups where !group.isEmpty {
            let alternatives = group.map { field -> String in
                roles.append(.filter)
                return "f : " + SearchTextColumns.quoted(field.stored)
            }
            positives.append("(" + alternatives.joined(separator: " OR ") + ")")
        }
        var expression = positives.isEmpty || impossible ? nil : positives.joined(separator: " AND ")
        if expression != nil {
            for exclusion in query.exclusions {
                if let (text, _) = Self.clause(exclusion, index: -1, roles: &roles, filter: true) {
                    expression? += " NOT " + text
                }
            }
        }
        self.expression = expression
        self.roles = roles
        clauseLengths = lengths
    }

    /// The expression of one clause, appending its phrases' roles, and its length in positions; nil for a clause
    /// that can match nothing (a term without alternatives or parts, an empty phrase), which empties the query.
    private static func clause(_ clause: EngineClause, index: Int, roles: inout [Role], filter: Bool) -> (String, Int)? {
        func role(_ grade: MatchGrade, partMark: Bool) -> Role {
            filter ? .filter : .clause(index, grade: grade, partMark: partMark)
        }
        switch clause {
        case .term(let term):
            var alternatives = term.alternatives.map { alternative -> String in
                roles.append(role(alternative.grade, partMark: alternative.token.mark == .part))
                return "t : " + SearchTextColumns.quoted(alternative.token.stored) + (alternative.beginning ? " *" : "")
            }
            let words = term.parts.compactMap { part in part.first { $0.token.mark == .word } }
            if words.count > 1, words.count == term.parts.count {
                roles.append(role(.folded, partMark: false))
                alternatives.append("t : " + SearchTextColumns.phrase(words.map(\.token.stored)))
            }
            guard !alternatives.isEmpty else {
                return nil
            }
            return ("(" + alternatives.joined(separator: " OR ") + ")", 1)
        case .phrase(let terms):
            let words = terms.compactMap { term in term.alternatives.first { $0.token.mark == .word } }
            guard !words.isEmpty, words.count == terms.count else {
                return nil
            }
            roles.append(role(.folded, partMark: false))
            return ("(t : " + SearchTextColumns.phrase(words.map(\.token.stored)) + ")", max(1, words.count))
        }
    }

    /// The grades and positions of one row's instances.
    package func evaluate(_ instances: MatchInstances) -> ClauseMatches {
        let clauses = clauseLengths.count
        var best = Array(repeating: [Int32: MatchGrade](), count: clauses)
        var parts = Array(repeating: Set<Int32>(), count: clauses)
        for instance in instances.all where instance.column == 0 && instance.phrase < roles.count {
            guard case .clause(let clause, let grade, let partMark) = roles[instance.phrase], clause < clauses else {
                continue
            }
            if partMark {
                parts[clause].insert(instance.position)
            } else {
                best[clause][instance.position] = max(best[clause][instance.position] ?? grade, grade)
            }
        }
        var grades: [MatchGrade?] = []
        var positions: [[Int32]] = []
        for clause in 0..<clauses {
            let at = Set(best[clause].keys).union(parts[clause])
            let graded = at.map { position -> MatchGrade in
                let grade = best[clause][position] ?? .part
                return parts[clause].contains(position) ? min(grade, .part) : grade
            }
            grades.append(graded.max())
            positions.append(at.sorted())
        }
        return ClauseMatches(grades: grades, positions: positions, lengths: clauseLengths)
    }
}

/// One row's matched instances, decoded from `fabric_instances` (7 bytes each, FabricSQLite's `FTS5Bridge`).
package struct MatchInstances: Sendable, Equatable {
    /// One matched token instance.
    package struct Instance: Sendable, Hashable {
        /// The phrase number in the MATCH expression.
        package let phrase: Int
        /// The column: 0 for `t`, 1 for `f`.
        package let column: Int
        /// The token position in that column.
        package let position: Int32
    }

    /// The instances in FTS5's order.
    package let all: [Instance]

    /// Decodes the function's blob.
    package init(blob: [UInt8]) throws(MatchInstancesError) {
        guard blob.count % 7 == 0 else {
            throw .length(blob.count)
        }
        var all: [Instance] = []
        all.reserveCapacity(blob.count / 7)
        var index = 0
        while index < blob.count {
            let phrase = Int(blob[index]) | Int(blob[index + 1]) << 8
            let position = UInt32(blob[index + 3]) | UInt32(blob[index + 4]) << 8 | UInt32(blob[index + 5]) << 16
                | UInt32(blob[index + 6]) << 24
            all.append(Instance(phrase: phrase, column: Int(blob[index + 2]), position: Int32(bitPattern: position)))
            index += 7
        }
        self.all = all
    }
}

/// A blob that is not a whole number of instances.
package enum MatchInstancesError: Error, Equatable {
    /// The blob's length.
    case length(Int)
}

/// How close a row's clauses are (spec R5), worth its points in R10.
package enum Closeness: Int, Sendable, Hashable, Comparable {
    /// Further apart, or a single clause.
    case apart = 0
    /// All within a span of eight words, in any order.
    case withinEightAnyOrder = 3
    /// All within a span of eight words, in query order.
    case withinEightInOrder = 4
    /// Adjacent, in query order.
    case adjacentInOrder = 6

    /// Orders by points.
    package static func < (lhs: Closeness, rhs: Closeness) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One row's grades and positions per clause.
package struct ClauseMatches: Sendable, Equatable {
    /// Each clause's best grade at any position, nil when it matched nowhere in column `t`.
    package let grades: [MatchGrade?]
    /// Each clause's matched positions, ascending (a phrase's first word).
    package let positions: [[Int32]]
    /// The weakest clause's grade (R4), nil when a clause matched nowhere.
    package let quality: MatchGrade?
    /// The clauses' closeness (R5).
    package let closeness: Closeness

    /// Matches from per-clause grades and positions; `lengths` are the clauses' spans.
    init(grades: [MatchGrade?], positions: [[Int32]], lengths: [Int]) {
        self.grades = grades
        self.positions = positions
        quality = grades.contains(nil) ? nil : grades.compactMap(\.self).min()
        closeness = Self.closeness(positions, lengths: lengths)
    }

    /// R5's classes over the clauses' positions.
    static func closeness(_ positions: [[Int32]], lengths: [Int]) -> Closeness {
        guard positions.count > 1, positions.allSatisfy({ !$0.isEmpty }) else {
            return .apart
        }
        let sets = positions.map(Set.init)
        var offsets: [Int32] = [0]
        for length in lengths.dropLast() {
            offsets.append((offsets.last ?? 0) + Int32(length))
        }
        for start in positions[0] where (1..<positions.count).allSatisfy({ sets[$0].contains(start + offsets[$0]) }) {
            return .adjacentInOrder
        }
        for start in positions[0] {
            var previous = start + Int32(lengths[0]) - 1
            var inOrder = true
            for clause in 1..<positions.count {
                guard let next = positions[clause].first(where: { $0 > previous }) else {
                    inOrder = false
                    break
                }
                previous = next + Int32(lengths[clause]) - 1
            }
            if inOrder && previous - start <= 7 {
                return .withinEightInOrder
            }
        }
        var cursor = Array(repeating: 0, count: positions.count)
        while true {
            var low = Int32.max
            var high = Int32.min
            var lowClause = 0
            for clause in 0..<positions.count {
                let value = positions[clause][cursor[clause]]
                if value < low {
                    low = value
                    lowClause = clause
                }
                high = max(high, value + Int32(lengths[clause]) - 1)
            }
            if high - low <= 7 {
                return .withinEightAnyOrder
            }
            cursor[lowClause] += 1
            if cursor[lowClause] >= positions[lowClause].count {
                return .apart
            }
        }
    }
}
