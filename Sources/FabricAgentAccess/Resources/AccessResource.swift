package import FabricJSON
package import FabricMCP

/// A resource URI in its canonical form (agent access 9): every parameter as RFC 6570 simple expansion encodes it, so a
/// URI Fabric lists, links or sends in `resources/updated` matches a client's subscription byte for byte.
package struct ResourceURI: Sendable, Hashable, CustomStringConvertible {
    /// The URI.
    package let text: String

    /// A URI already canonical (built by expansion).
    package init(canonical text: String) {
        self.text = text
    }

    /// The URI.
    package var description: String {
        text
    }
}

/// Whether `resources/list` lists a resource (agent access 9): only account-level resources are listed.
package enum ResourceListingRule: Sendable, Hashable {
    /// Listed once (`fabric://accounts`).
    case listedOnce
    /// Listed once per granted account, its template expanded with the account.
    case listedPerAccount
    /// Reached only through its template.
    case templateOnly
}

/// What a resource's content is (agent access 9).
package enum ResourceMIMEType: Sendable, Hashable {
    /// `application/json`: a tool's output.
    case json
    /// The media's own type, as a blob.
    case media

    /// The listed `mimeType`, when fixed.
    var listed: String? {
        switch self {
        case .json: "application/json"
        case .media: nil
        }
    }
}

/// How a resource is read (agent access 9): most resources mirror a tool body with fixed arguments, so a resource is
/// never a second code path and inherits the tool's gates, scope (read), audit, rate class and result budget.
package struct ResourceRead: Sendable {
    /// The tool whose body the read runs, or, for a media read, the tool whose scope and rate class it takes.
    package let tool: ToolName
    /// The tool's arguments for the template's parameters.
    let arguments: @Sendable ([String: String]) -> JSONObject
    /// How the read answers.
    package let kind: ResourceReadKind

    /// A read through `tool`'s body with `arguments` built from the template's parameters. Only a query or paged tool,
    /// which has no interaction and submits nothing, can be mirrored, so no read raises a confirmation.
    package static func mirroring<Tool: QueryTool>(_ tool: Tool.Type, arguments: @escaping @Sendable ([String: String]) -> JSONObject) -> ResourceRead {
        ResourceRead(tool: Tool.name, arguments: arguments, kind: .mirroring)
    }

    /// The same for a paged tool, whose first page the read answers.
    package static func mirroring<Tool: PagedTool>(_ tool: Tool.Type, arguments: @escaping @Sendable ([String: String]) -> JSONObject) -> ResourceRead {
        ResourceRead(tool: Tool.name, arguments: arguments, kind: .mirroring)
    }

    /// A media read (9): the bytes of the attachment a `{handle}` names, as a blob, under the scope and rate class of
    /// `tool`, the query tool whose answers issue the handles. It runs no tool body: `MediaReads` resolves the handle
    /// and the event under the grant now and fetches the file.
    package static func media<Tool: QueryTool>(issuedBy tool: Tool.Type) -> ResourceRead {
        ResourceRead(tool: Tool.name, arguments: { _ in [:] }, kind: .media)
    }
}

/// How a resource read answers (agent access 9).
package enum ResourceReadKind: Sendable, Hashable {
    /// The JSON output of the tool it mirrors.
    case mirroring
    /// An attachment's bytes as a blob.
    case media
}

/// A resource or resource template agents can read (agent access 9). Registered in the catalog like a tool: a
/// conforming type in `Resources/Production/` is its whole registration.
package protocol AccessResource: Sendable {
    /// RFC 6570 template under the `fabric` scheme (`fabric://account/{account}/profile`).
    static var template: StaticString { get }
    /// Title for clients; names only the user's own identifiers (4.9).
    static var title: StaticString { get }
    /// `application/json`, or the media's own type.
    static var mimeType: ResourceMIMEType { get }
    /// Whether it is listed by `resources/list` or reached through its template.
    static var listing: ResourceListingRule { get }
    /// The event kinds after which its content changes, for subscriptions.
    static var changedBy: [EventKindName] { get }
    /// The read.
    static var read: ResourceRead { get }
}

/// A resource erased once, when its entry is made (agent access 9, 5.8); the catalog parses its template.
package struct AnyAccessResource: Sendable {
    /// The template's text.
    package let templateText: String
    /// The title.
    package let title: String
    /// The content type.
    package let mimeType: ResourceMIMEType
    /// The listing rule.
    package let listing: ResourceListingRule
    /// The kinds that change it.
    package let changedBy: [EventKindName]
    /// The read.
    package let read: ResourceRead

    /// The erasure of `Resource`.
    package init<Resource: AccessResource>(_ resource: Resource.Type) {
        templateText = Resource.template.description
        title = Resource.title.description
        mimeType = Resource.mimeType
        listing = Resource.listing
        changedBy = Resource.changedBy
        read = Resource.read
    }

    /// The title of the copy listed for one of the user's accounts (agent access 9, 4.9): the static title, then the
    /// account when its user ID passes the strict grammar; only an `OwnIdentifier` can name it, so no other identifier
    /// reaches a title.
    package func title(of account: OwnIdentifier?) -> String {
        guard let account else {
            return "\(title) of an account"
        }
        return "\(title) of \(account.text)"
    }
}

/// A resource the catalog accepted, with its parsed template (agent access 9).
package struct CatalogResource: Sendable {
    /// The resource.
    package let resource: AnyAccessResource
    /// Its template: `{conversation}` takes room IDs only and `{account}` user IDs.
    package let template: URITemplate

    /// The resource with its template parsed; a template that does not parse is refused.
    init(_ resource: AnyAccessResource) throws(CatalogFailure) {
        do {
            template = try URITemplate(resource.templateText, rules: ["conversation": .sigil("!"), "account": .sigil("@")])
        } catch {
            throw .resourceTemplate(resource.templateText)
        }
        self.resource = resource
    }

    /// The `ResourceTemplate` object of `resources/templates/list`.
    var templateObject: JSONValue {
        var object: JSONObject = ["uriTemplate": .string(template.text), "name": .string(resource.title), "title": .string(resource.title)]
        if let type = resource.mimeType.listed {
            object["mimeType"] = .string(type)
        }
        return .object(object)
    }

    /// The `Resource` object of `resources/list` for the canonical `uri`, titled `title`.
    func listed(_ uri: ResourceURI, title: String) -> JSONValue {
        var object: JSONObject = [
            "uri": .string(uri.text), "name": .string(title), "title": .string(title), "annotations": ["audience": ["assistant"]],
        ]
        if let type = resource.mimeType.listed {
            object["mimeType"] = .string(type)
        }
        return .object(object)
    }
}
