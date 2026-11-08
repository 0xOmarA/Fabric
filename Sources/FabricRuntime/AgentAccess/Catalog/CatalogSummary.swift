package import FabricNotify
package import FabricWork

/// The catalog summary the running agent publishes in `agent.sqlite`'s `access_catalog` at every start (agent access
/// 4.3, 4.2, 5.8): the catalog's digest and build, and per tool its name, title, action classes, whether it takes files
/// and whether it is a command tool. The app reads it for the sheet's generated sentence, a grant's
/// `consentedClasses`, the file option, "New abilities to review" and the activity pane's titles, so what the user is
/// told is what the server that will act offers, also while an update has left the app and the agent on different
/// builds. It grants nothing and carries no MAC: the agent checks every call against its own catalog and the grant, so
/// an edited summary can only make the app describe less or more than the agent offers, never widen what runs.
///
/// ```swift
/// try await store.publishCatalogSummary(summary)               // the agent, once per start, in one transaction
/// guard case .published(let summary) = try await store.catalogSummary() else { showAgentNotStarted() }
/// let sentence = summary.sentence(for: .readAndSend)
/// ```
package struct CatalogSummary: Sendable, Hashable {
    /// The SHA-256 of the catalog's descriptors, which tells two catalogs apart.
    package let digest: CatalogDigest
    /// The build of the agent that published it.
    package let build: BuildStamp
    /// Every tool, in the catalog's listing order.
    package let tools: [CatalogSummaryTool]

    /// A summary from its parts.
    package init(digest: CatalogDigest, build: BuildStamp, tools: [CatalogSummaryTool]) {
        self.digest = digest
        self.build = build
        self.tools = tools
    }

    /// The classes the catalog offers at `scope` (4.2): every class of every tool that `scope` admits in any way,
    /// which is what a grant approved at `scope` consents to.
    package func offeredClasses(at scope: AccessScope) -> Set<ActionClass> {
        Set(tools.flatMap(\.classes).filter { ScopeAdmission.admission(of: $0, at: scope) != .refused })
    }

    /// Whether a tool the catalog offers at `scope` reads files from this Mac, which decides whether the sheet shows
    /// "Ask before sending files from this Mac" (4.2).
    package func takesFiles(at scope: AccessScope) -> FileIntake {
        let offering = tools.contains { tool in
            tool.files == .takesFiles && tool.classes.contains { ScopeAdmission.admission(of: $0, at: scope) != .refused }
        }
        return offering ? .takesFiles : .noFiles
    }

    /// The sheet's generated sentence for `scope` (4.2, 4.5), from the classes the catalog offers there; absent only
    /// for a catalog that offers nothing at `scope`.
    package func sentence(for scope: AccessScope) -> String? {
        ScopeSentence.text(for: scope, offering: offeredClasses(at: scope))
    }

    /// The title of the tool named `name`, for the activity pane; absent for a tool this catalog does not hold.
    package func title(of name: String) -> String? {
        tools.first { $0.name == name }?.title
    }
}

/// The SHA-256 of a catalog's descriptors (agent access 4.3): exactly 32 bytes.
package struct CatalogDigest: Sendable, Hashable {
    /// The 32 bytes.
    package let bytes: [UInt8]

    /// Wraps 32 bytes; any other count is refused, so a damaged stored digest reads as no summary.
    package init?(bytes: [UInt8]) {
        guard bytes.count == 32 else {
            return nil
        }
        self.bytes = bytes
    }
}

/// One tool of the catalog summary (agent access 4.3).
package struct CatalogSummaryTool: Sendable, Hashable {
    /// The wire name.
    package let name: String
    /// The title the activity pane shows.
    package let title: String
    /// Every class the tool may act in: its own, the classes its plans may prepare and each raising rule's (5.5),
    /// in `ActionClass` order.
    package let classes: [ActionClass]
    /// Whether it has a `FileInput` field (7.7).
    package let files: FileIntake
    /// Whether it is a command tool.
    package let kind: CatalogToolKind

    /// A tool from its parts; the classes are kept in `ActionClass` order, once each.
    package init(name: String, title: String, classes: Set<ActionClass>, files: FileIntake, kind: CatalogToolKind) {
        self.name = name
        self.title = title
        self.classes = ActionClass.allCases.filter(classes.contains)
        self.files = files
        self.kind = kind
    }
}

/// Whether a summary's tool submits commands (agent access 4.3): the activity pane lists a command tool's calls one
/// by one and counts the others.
package enum CatalogToolKind: Int64, Sendable, Hashable, CaseIterable {
    /// A `CommandTool`.
    case command = 1
    /// A query, paged or operation tool.
    case query = 2
}

/// Whether `agent.sqlite` holds a catalog summary (agent access 4.3).
package enum PublishedCatalogSummary: Sendable, Hashable {
    /// No agent of a build that publishes one has started yet: the app offers no approval and says "Fabric's agent
    /// hasn't started yet."
    case notPublished
    /// The summary the running agent published at its start.
    case published(CatalogSummary)
}

/// The approval sheet's and Settings' generated sentence (agent access 4.2, 4.5): one clause per offered class, each
/// its class's fixed clause in `ScopeAdmission`, so a new tool in an offered class changes nothing the user reads and a
/// tool in a class not offered before adds a clause.
///
/// Read Only: "Can read your conversations and messages and wait for new ones." Read and Send adds "Can also send
/// messages and files and start conversations, join and leave conversations and answer invitations, change your name
/// and picture, and rename conversations and change their topic and picture." for today's classes.
package enum ScopeSentence {
    /// The sentence for `scope` given the classes the catalog offers there; absent when it offers none.
    package static func text(for scope: AccessScope, offering classes: Set<ActionClass>) -> String? {
        let ordered = ActionClass.allCases.filter(classes.contains)
        let base = ordered.filter { ScopeAdmission.admission(of: $0, at: .read) != .refused }
        let added = ordered.filter { ScopeAdmission.admission(of: $0, at: .read) == .refused && ScopeAdmission.admission(of: $0, at: scope) != .refused }
        var sentences: [String] = []
        if !base.isEmpty {
            sentences.append("Can \(list(base)).")
        }
        if !added.isEmpty {
            sentences.append(base.isEmpty ? "Can \(list(added))." : "Can also \(list(added)).")
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// The clauses of `classes` as an English list: "a", "a and b", "a, b, and c".
    private static func list(_ classes: [ActionClass]) -> String {
        let clauses = classes.map { ScopeAdmission.row($0).clause.description }
        guard let last = clauses.last else {
            return ""
        }
        let head = clauses.dropLast()
        switch head.count {
        case 0: return last
        case 1: return "\(head.joined()) and \(last)"
        default: return head.joined(separator: ", ") + ", and " + last
        }
    }
}
