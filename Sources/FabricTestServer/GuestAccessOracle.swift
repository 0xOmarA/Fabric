package import FabricAPI
package import Foundation

/// The operations the specification gives guest accounts, read from the spec copy's `guest_access.md` ("Client
/// behaviour") and resolved through the Client-Server OpenAPI files: the server model's strict guest rule and a test's
/// oracle of it, never built from Fabric's own table (EI 1.36, ES 1.13.3; the Swift port of the fault proxy's
/// `guest_rules.py`).
///
/// Each list entry links an operation by its page anchor (`#get_matrixclientv3roomsroomidstate`, the method and the full
/// path lower-cased without punctuation); the anchor is resolved to a path template of the OpenAPI files, and a link that
/// names no operation is an error, so a renamed endpoint is never silently dropped. An entry keeps the version of its
/// `added-in` marker and the restrictions the prose adds: a path parameter the link spells as a literal (the
/// `displayname` of `{keyName}`), and `GET /events` "as used for room previews", which needs `room_id`. A request is
/// listed when an entry matches its method, its path (`r0` read as `v3`; an empty trailing state key allowed) and its
/// restriction, and the entry was added in a version no newer than the newest one the server advertises.
///
/// ```swift
/// let oracle = try GuestAccessOracle(specRoot: specDirectory)   // the checkout holding `content/` and `data/`
/// oracle.allows(.get, "/_matrix/client/v3/sync", query: [], advertising: SpecVersion(major: 1, minor: 12))  // true
/// ```
package struct GuestAccessOracle: Sendable, Equatable {
    /// The list, in the module's order.
    package let entries: [GuestAccessEntry]

    /// The list of the spec checkout at `specRoot`.
    package init(specRoot: URL) throws(GuestAccessOracleError) {
        let module = specRoot.appending(path: "content/client-server-api/modules/guest_access.md")
        let apiFolder = specRoot.appending(path: "data/api/client-server", directoryHint: .isDirectory)
        let text: String
        let files: [URL]
        do {
            text = try String(contentsOf: module, encoding: .utf8)
            files = try FileManager.default.contentsOfDirectory(at: apiFolder, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "yaml" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } catch {
            throw .unreadable(path: module.path(percentEncoded: false))
        }
        var operations: [String: [OpenAPIOperation]] = [:]
        for file in files {
            let document: String
            do {
                document = try String(contentsOf: file, encoding: .utf8)
            } catch {
                throw .unreadable(path: file.path(percentEncoded: false))
            }
            for operation in OpenAPIPaths.operations(in: document) {
                operations[operation.anchor, default: []].append(operation)
            }
        }
        try self.init(module: text, operations: operations)
    }

    /// The list of the module text `module`, with link anchors resolved through `operations`.
    init(module: String, operations: [String: [OpenAPIOperation]]) throws(GuestAccessOracleError) {
        let sections = module.components(separatedBy: "#### Client behaviour")
        guard sections.count > 1 else {
            throw .noClientBehaviour
        }
        let behaviour = sections[1].components(separatedBy: "####")[0]
        var entries: [GuestAccessEntry] = []
        for line in behaviour.split(separator: "\n") {
            guard let link = GuestListLink(line.trimmingCharacters(in: .whitespaces)) else {
                continue
            }
            let candidates = operations[link.anchor] ?? []
            /* Two operations share a path (`GET /events`): the prose means the one not deprecated. */
            guard let operation = candidates.first(where: { !$0.deprecated }) ?? candidates.first else {
                throw .unresolvedLink(anchor: link.anchor)
            }
            entries.append(
                GuestAccessEntry(
                    method: operation.method, template: operation.template, since: link.since,
                    restriction: GuestRestriction(template: operation.template, shown: link.shown, prose: link.rest)))
        }
        guard !entries.isEmpty else {
            throw .noClientBehaviour
        }
        self.entries = entries
    }

    /// Whether a guest may call `method` on `path` with `query`, on a server whose newest advertised version is
    /// `advertising`.
    package func allows(_ method: HTTPMethod, _ path: String, query: [QueryItem], advertising: SpecVersion) -> Bool {
        let normalised = path.hasPrefix("/_matrix/client/r0/") ? "/_matrix/client/v3/" + path.dropFirst(19) : path
        return entries.contains { entry in
            entry.method == method && entry.matches(path: normalised) && entry.restriction.admits(query: query)
                && (entry.since.map { $0 <= advertising } ?? true)
        }
    }
}

/// One entry of the guest list.
package struct GuestAccessEntry: Sendable, Equatable {
    /// The method.
    package let method: HTTPMethod
    /// The OpenAPI path template, `/_matrix/client/v3/rooms/{roomId}/state`.
    package let template: String
    /// The version of the entry's `added-in` marker; absent for entries listed from the start.
    package let since: SpecVersion?
    /// What the prose restricts.
    package let restriction: GuestRestriction

    /// Whether `path` (percent-encoded, as on the wire) fills the template: each `{parameter}` one segment, a literal
    /// of the restriction in its place, and a state key that may be empty.
    func matches(path: String) -> Bool {
        let wanted = template.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        var given = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if wanted.last == "{stateKey}", given.count == wanted.count &- 1 {
            given.append("")
        }
        guard wanted.count == given.count else {
            return false
        }
        return zip(wanted, given).allSatisfy { template, segment in
            guard template.hasPrefix("{"), template.hasSuffix("}") else {
                return template == segment
            }
            let name = String(template.dropFirst().dropLast())
            if let literal = restriction.fixedParameters[name] {
                return segment == literal
            }
            return name == "stateKey" || !segment.isEmpty
        }
    }
}

/// What the module's prose restricts about an entry.
package struct GuestRestriction: Sendable, Equatable {
    /// Path parameters the link text spells as literals: `keyName` = `displayname`.
    package let fixedParameters: [String: String]
    /// Query parameters the request must carry: `room_id` for the room-preview `GET /events`.
    package let requiredQuery: [String]

    /// The restriction of an entry whose template is `template`, shown in the link as `shown`, with the prose `prose`
    /// after the link.
    init(template: String, shown: String, prose: String) {
        let shownParts = shown.split(separator: "/").map(String.init)
        let templateParts = template.split(separator: "/").map(String.init).suffix(shownParts.count)
        var fixed: [String: String] = [:]
        for (templatePart, shownPart) in zip(templateParts, shownParts)
        where templatePart.hasPrefix("{") && !shownPart.hasPrefix("{") {
            fixed[String(templatePart.dropFirst().dropLast())] = shownPart
        }
        fixedParameters = fixed
        requiredQuery = prose.contains("room previews") ? ["room_id"] : []
    }

    /// Whether `query` carries every required parameter.
    func admits(query: [QueryItem]) -> Bool {
        requiredQuery.allSatisfy { name in query.contains { $0.name == name } }
    }
}

/// A version of the specification, `v1.12`.
package struct SpecVersion: Sendable, Hashable, Comparable {
    /// The major number.
    package let major: Int
    /// The minor number.
    package let minor: Int

    /// The version `major.minor`.
    package init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }

    /// The version a marker or a `/versions` entry spells, `1.12` or `v1.12`; absent for any other text (`r0.6.1`).
    package init?(_ text: String) {
        let parts = (text.hasPrefix("v") ? String(text.dropFirst()) : text).split(separator: ".")
        guard parts.count == 2, let major = Int(parts[0]), let minor = Int(parts[1]) else {
            return nil
        }
        self.init(major: major, minor: minor)
    }

    /// Orders by major, then minor.
    package static func < (lhs: SpecVersion, rhs: SpecVersion) -> Bool {
        lhs.major != rhs.major ? lhs.major < rhs.major : lhs.minor < rhs.minor
    }
}

/// Why the guest list could not be read.
package enum GuestAccessOracleError: Error, Sendable, Equatable {
    /// A file of the spec checkout could not be read.
    case unreadable(path: String)
    /// The module has no "Client behaviour" section with links.
    case noClientBehaviour
    /// A link names no operation of the OpenAPI files.
    case unresolvedLink(anchor: String)
}

/// One link line of the module's list: `* {{% added-in v="1.1" %}} [GET /rooms/{roomId}/members](#anchor) prose`.
struct GuestListLink {
    /// The version of the `added-in` marker.
    let since: SpecVersion?
    /// The link text after the method, `/rooms/{roomId}/members`.
    let shown: String
    /// The anchor.
    let anchor: String
    /// The text after the link.
    let rest: String

    /// The link of `line`, or `nil` for a line that is not a list link.
    init?(_ line: String) {
        guard line.hasPrefix("*") else {
            return nil
        }
        var remainder = Substring(line.dropFirst()).drop { $0 == " " }
        var since: SpecVersion?
        if remainder.hasPrefix("{{% added-in v=\"") {
            let version = remainder.dropFirst("{{% added-in v=\"".count).prefix { $0 != "\"" }
            since = SpecVersion(String(version))
            guard let close = remainder.range(of: "%}}") else {
                return nil
            }
            remainder = remainder[close.upperBound...].drop { $0 == " " }
        }
        guard remainder.hasPrefix("["), let closeText = remainder.firstIndex(of: "]") else {
            return nil
        }
        let text = remainder[remainder.index(after: remainder.startIndex)..<closeText]
        let afterText = remainder[remainder.index(after: closeText)...]
        guard afterText.hasPrefix("(#"), let closeLink = afterText.firstIndex(of: ")") else {
            return nil
        }
        let words = text.split(separator: " ", maxSplits: 1)
        guard words.count == 2, HTTPMethod(rawValue: String(words[0])) != nil else {
            return nil
        }
        self.since = since
        shown = String(words[1])
        anchor = String(afterText[afterText.index(afterText.startIndex, offsetBy: 2)..<closeLink])
        rest = String(afterText[afterText.index(after: closeLink)...])
    }
}

/// One operation of the Client-Server OpenAPI files.
struct OpenAPIOperation: Sendable {
    /// The method.
    let method: HTTPMethod
    /// The full path template: the file's `basePath` and the path key.
    let template: String
    /// Whether the operation is marked deprecated.
    let deprecated: Bool

    /// The spec page's anchor of the operation: the method and the full path, lower-cased, letters and digits only.
    var anchor: String {
        method.rawValue.lowercased() + "_" + String(template.lowercased().filter { $0.isLetter || $0.isNumber })
    }
}

/// The operations of one OpenAPI document, read from its indentation: the path keys of `paths:` (two spaces), their
/// methods (four), a method's `deprecated: true` (six) and the `basePath` default of `servers:`. The files are the spec
/// project's, formatted by its own tooling, so this subset of YAML is all they use for these keys.
enum OpenAPIPaths {
    /// The operations of `document`.
    static func operations(in document: String) -> [OpenAPIOperation] {
        let lines = document.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let base = basePath(in: lines)
        var operations: [OpenAPIOperation] = []
        var inPaths = false
        var path: String?
        var method: HTTPMethod?
        var deprecated = false
        func flush() {
            if let path, let method {
                operations.append(OpenAPIOperation(method: method, template: base + path, deprecated: deprecated))
            }
            method = nil
            deprecated = false
        }
        for line in lines {
            let indent = line.prefix { $0 == " " }.count
            let content = line.trimmingCharacters(in: .whitespaces)
            if indent == 0, !content.isEmpty {
                flush()
                inPaths = content == "paths:"
                path = nil
                continue
            }
            guard inPaths, !content.isEmpty, !content.hasPrefix("#") else {
                continue
            }
            if indent == 2, content.hasSuffix(":") {
                flush()
                path = String(content.dropLast()).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                    .trimmingCharacters(in: .whitespaces)
            } else if indent == 4, content.hasSuffix(":") {
                flush()
                method = HTTPMethod(rawValue: String(content.dropLast()).uppercased())
            } else if indent == 6, content == "deprecated: true" {
                deprecated = true
            }
        }
        flush()
        return operations
    }

    /// The `default:` under `basePath:` of the document's `servers:`; empty when it has none.
    private static func basePath(in lines: [String]) -> String {
        guard let index = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "basePath:" }) else {
            return ""
        }
        for line in lines[index...].dropFirst() {
            let content = line.trimmingCharacters(in: .whitespaces)
            if content.hasPrefix("default:") {
                return content.dropFirst("default:".count).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }
}
