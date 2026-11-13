package import FabricCore
package import FabricJSON
package import FabricMCPRelay

/// What a session asks of the server (agent access 3.6). `AccessServer` implements it; small fakes implement it in
/// unit tests and in the protocol-only host mode. Every method is era-neutral: `FabricMCP` turns each era's messages
/// into these calls and their answers back into that era's messages, so no implementation sees the era's wire shapes.
package protocol MCPHandler: Sendable {
    /// Instructions and server info for this peer (capabilities are the protocol layer's, fixed by 3.6).
    func describe(for peer: PeerContext) async -> ServerDescription
    /// One page of the tool listing.
    func listTools(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ToolListing
    /// A call; never throws, because every outcome is typed (a protocol fault is `CallOutcome.fault`).
    func callTool(_ call: ToolCall, for peer: PeerContext) async -> CallOutcome
    /// One page of the resource listing.
    func listResources(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceListing
    /// One page of the resource templates.
    func listResourceTemplates(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceTemplateListing
    /// A resource read, which may also need input.
    func readResource(_ read: ResourceReadRequest, for peer: PeerContext) async -> ReadOutcome
    /// One page of the prompt listing.
    func listPrompts(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> PromptListing
    /// One prompt; `-32602` for an unknown name.
    func getPrompt(_ get: PromptGetRequest, for peer: PeerContext) async throws(MCPFault) -> PromptResult
    /// Changes a listen stream or a legacy session asked for, filtered by the handler at send time; a tracked stream, so
    /// the connection's feed parks at a tracked wait between changes (backbone 3.7).
    func changes(for peer: PeerContext, interest: ChangeInterest) async -> TrackedStream<ServerChange>
    /// `uri` in the handler's canonical form (agent access 9: decoded and re-encoded as RFC 6570 simple expansion
    /// encodes it), so a subscription spelt with lower-case hex or an unencoded character matches the canonical URI of
    /// a `resources/updated`; a URI the handler has no form for, as given.
    func canonicalURI(_ uri: String) -> String
}

extension MCPHandler {
    /// No canonical form: URIs match as given.
    package func canonicalURI(_ uri: String) -> String {
        uri
    }
}

/// Who is on a connection, as the transport measured it (agent access 3.5). The protocol layer carries it without
/// looking inside: the measurement's types live with the measurement (FabricAccount), and the handler reads them.
package protocol PeerPrincipal: Sendable {}

/// The measured peer of one connection (agent access 3.4, 3.5).
package struct PeerMeasurement: Sendable {
    /// The transport's measurement, opaque to the protocol layer.
    package let principal: any PeerPrincipal

    /// Wraps a measurement.
    package init(principal: any PeerPrincipal) {
        self.principal = principal
    }
}

/// Who is on the connection and how it was opened: nothing the client declares and nothing that changes per request
/// (agent access 3.6). The grant is the handler's to look up from the principal at each use, so a revocation reaches
/// the next request without the protocol layer knowing grants exist.
package struct PeerContext: Sendable {
    /// The measured client.
    package let principal: PeerMeasurement
    /// The configured entry the bridge reported.
    package let mode: RelayMode
    /// The bridge's identity, which with a line's number names a call that carries no `client_request_id` (6.3).
    package let relay: RelayIdentity
    /// The connection's number in this process, for `.public` logs.
    package let connection: Int

    /// A context.
    package init(principal: PeerMeasurement, mode: RelayMode, relay: RelayIdentity, connection: Int) {
        self.principal = principal
        self.mode = mode
        self.relay = relay
        self.connection = connection
    }

    /// Whether the connection is a Claude Code channel connection (`--claude-channel`, agent access 8.7), whose legacy
    /// session carries `notifications/claude/channel`.
    package var takesChannelPushes: Bool {
        mode == .claudeChannel
    }
}

/// What one request declared about its client (agent access 3.6): modern requests carry it in their own `_meta`;
/// legacy requests reuse what `initialize` declared.
package struct RequestPeer: Sendable, Hashable {
    /// The era this request is served in.
    package let era: MCPEra
    /// What the request declared it can do.
    package let capabilities: ClientCapabilities
    /// The declared client, for display only; never used in a decision.
    package let declaredClient: DeclaredClientInfo?

    /// A request's peer.
    package init(era: MCPEra, capabilities: ClientCapabilities, declaredClient: DeclaredClientInfo?) {
        self.era = era
        self.capabilities = capabilities
        self.declaredClient = declaredClient
    }
}

/// The client capabilities Fabric reads.
package struct ClientCapabilities: Sendable, Hashable {
    /// The elicitation modes declared.
    package let elicitation: Set<ElicitationMode>
    /// The names of declared `experimental` capabilities (`claude/channel`).
    package let experimental: Set<String>

    /// Capabilities.
    package init(elicitation: Set<ElicitationMode>, experimental: Set<String>) {
        self.elicitation = elicitation
        self.experimental = experimental
    }

    /// No optional capability.
    package static let none = ClientCapabilities(elicitation: [], experimental: [])

    /// Reads a `ClientCapabilities` object; anything unreadable counts as not declared. A legacy `elicitation: {}`
    /// declares form mode, as the 2025-11-25 revision says.
    package init(json: JSONView?) {
        guard let json, json.kind == .object else {
            self = .none
            return
        }
        var modes: Set<ElicitationMode> = []
        if let elicitation = json["elicitation"], elicitation.kind == .object {
            if elicitation["form"]?.kind == .object {
                modes.insert(.form)
            }
            if elicitation["url"]?.kind == .object {
                modes.insert(.url)
            }
            if elicitation.count == 0 {
                modes.insert(.form)
            }
        }
        let experimental = json["experimental"].flatMap { view in try? view.members().map(\.key.rawValue) } ?? []
        self.init(elicitation: modes, experimental: Set(experimental))
    }
}

/// An elicitation mode.
package enum ElicitationMode: String, Sendable, Hashable, CaseIterable {
    /// Form elicitation.
    case form
    /// URL elicitation.
    case url
}

/// The client's self-description (`clientInfo`), kept for display ("Calls itself …") and never trusted.
package struct DeclaredClientInfo: Sendable, Hashable {
    /// The declared name, at most 128 characters.
    package let name: String
    /// The declared version, at most 64 characters.
    package let version: String

    /// Reads an `Implementation` object, capping both members; `nil` when it has no string name.
    package init?(json: JSONView?) {
        guard let json, let name = try? json["name"]?.string() else {
            return nil
        }
        self.name = String(name.prefix(128))
        version = String(((try? json["version"]?.string()) ?? "").prefix(64))
    }
}

/// Server info and instructions.
package struct ServerDescription: Sendable, Hashable {
    /// `name`, `title` and `version`.
    package let info: ServerInfo
    /// The constant instructions (3.8).
    package let instructions: String
    /// The server icon, sent only in `server/discover` and the 2025-11-25 `initialize` result.
    package let icon: ServerIcon?

    /// A description.
    package init(info: ServerInfo, instructions: String, icon: ServerIcon?) {
        self.info = info
        self.instructions = instructions
        self.icon = icon
    }
}

/// The `Implementation` Fabric sends.
package struct ServerInfo: Sendable, Hashable {
    /// `fabric`.
    package let name: String
    /// `Fabric`.
    package let title: String
    /// The build's version.
    package let version: String

    /// Server info.
    package init(name: String, title: String, version: String) {
        self.name = name
        self.title = title
        self.version = version
    }

    /// The `Implementation` object, with the icon when one is given.
    package func jsonValue(icon: ServerIcon?) -> JSONValue {
        var object: JSONObject = ["name": .string(name), "title": .string(title), "version": .string(version)]
        if let icon {
            object["icons"] = [["src": .string(icon.dataURI), "mimeType": "image/png", "sizes": [.string(icon.sizes)]]]
        }
        return .object(object)
    }
}

/// The server icon as a `data:` URI (a generated constant, BB G7).
package struct ServerIcon: Sendable, Hashable {
    /// `data:image/png;base64,...`.
    package let dataURI: String
    /// `64x64`.
    package let sizes: String

    /// An icon.
    package init(dataURI: String, sizes: String) {
        self.dataURI = dataURI
        self.sizes = sizes
    }
}

/// One page of a listing.
package struct ListPage: Sendable, Hashable {
    /// The client's `cursor`, opaque; `nil` for the first page.
    package let cursor: String?

    /// A page.
    package init(cursor: String?) {
        self.cursor = cursor
    }
}

/// One page of tools.
package struct ToolListing: Sendable, Hashable {
    /// The tools in catalog order.
    package let tools: [ToolDescriptor]
    /// The cursor of the next page.
    package let next: String?

    /// A page of tools.
    package init(tools: [ToolDescriptor], next: String?) {
        self.tools = tools
        self.next = next
    }
}

/// A tool as listed.
package struct ToolDescriptor: Sendable, Hashable {
    /// The wire name.
    package let name: String
    /// The title.
    package let title: String
    /// The description.
    package let description: String
    /// The input schema.
    package let inputSchema: JSONValue
    /// The output schema, when the tool has structured output.
    package let outputSchema: JSONValue?
    /// The annotations object.
    package let annotations: JSONValue?

    /// A descriptor.
    package init(
        name: String, title: String, description: String, inputSchema: JSONValue, outputSchema: JSONValue?,
        annotations: JSONValue?
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
    }

    /// The `Tool` object.
    package var jsonValue: JSONValue {
        var object: JSONObject = [
            "name": .string(name), "title": .string(title), "description": .string(description), "inputSchema": inputSchema,
        ]
        if let outputSchema {
            object["outputSchema"] = outputSchema
        }
        if let annotations {
            object["annotations"] = annotations
        }
        return .object(object)
    }
}

/// A call as the handler sees it, in both eras.
package struct ToolCall: Sendable {
    /// The tool's wire name as the client sent it; the handler looks it up once.
    package let name: String
    /// The `arguments` object, when present, undecoded.
    package let arguments: JSONView?
    /// What this request declared.
    package let peer: RequestPeer
    /// The line that carried it, for a call without `client_request_id` (6.3).
    package let line: LineSequence
    /// Answers to an earlier `inputRequired`, by request key, undecoded.
    package let inputResponses: [String: JSONView]
    /// The state token of an earlier `inputRequired`, as the client echoed it.
    package let requestState: String?
    /// Where progress goes, when the request asked for it.
    package let progress: ProgressReporter?

    /// A call.
    package init(
        name: String, arguments: JSONView?, peer: RequestPeer, line: LineSequence, inputResponses: [String: JSONView],
        requestState: String?, progress: ProgressReporter?
    ) {
        self.name = name
        self.arguments = arguments
        self.peer = peer
        self.line = line
        self.inputResponses = inputResponses
        self.requestState = requestState
        self.progress = progress
    }
}

extension ToolCall {
    /// The call a resource read makes of the query tool it mirrors (agent access 9): the read's era, declared client,
    /// answers and state, `arguments` built from the URI's parameters, line 0 (a query names no command, so the line
    /// identifies nothing) and no progress.
    package init(mirroring read: ResourceReadRequest, tool: String, arguments: JSONView) {
        self.init(
            name: tool, arguments: arguments, peer: read.peer, line: LineSequence(0), inputResponses: read.inputResponses,
            requestState: read.requestState, progress: nil)
    }
}

/// Sends `notifications/progress` for one request.
package struct ProgressReporter: Sendable {
    /// The request's progress token.
    let token: JSONValue
    /// Sends one notification.
    let send: @Sendable (JSONValue) async -> Void

    /// A reporter for the request whose `_meta.progressToken` is `token`, sending each notification through `send`: the
    /// connection's outbound queue in production, a recorder where a handler's progress is checked without a
    /// connection (agent access 7.3).
    package init(token: JSONValue, send: @escaping @Sendable (JSONValue) async -> Void) {
        self.token = token
        self.send = send
    }

    /// Reports progress; `total` and `message` are optional, and `message` must be Fabric's own text.
    package func report(progress: Int64, total: Int64?, message: String?) async {
        var params: JSONObject = ["progressToken": token, "progress": .number(JSONNumber(progress))]
        if let total {
            params["total"] = .number(JSONNumber(total))
        }
        if let message {
            params["message"] = .string(message)
        }
        await send(["jsonrpc": "2.0", "method": "notifications/progress", "params": .object(params)])
    }
}

/// The era-neutral result of a call.
package enum CallOutcome: Sendable {
    /// A finished call.
    case complete(ToolResultBody)
    /// The call needs answers: modern sends `InputRequiredResult`; legacy sends `elicitation/create` and calls again.
    case inputRequired(InputRequests, state: SealedToken)
    /// A protocol fault rather than a result: an unknown tool name is `-32602` (agent access 10.1, 5.9 step 1).
    case fault(MCPFault)
}

/// A finished call's result.
package struct ToolResultBody: Sendable, Hashable {
    /// The content blocks.
    package let content: [ContentBlock]
    /// The structured content, absent on errors.
    package let structured: JSONValue?
    /// Whether this is a tool execution error.
    package let status: ResultStatus
    /// The result's own `_meta` members (Fabric's error object), merged with the protocol layer's.
    package let meta: JSONObject

    /// A result body.
    package init(content: [ContentBlock], structured: JSONValue?, status: ResultStatus, meta: JSONObject) {
        self.content = content
        self.structured = structured
        self.status = status
        self.meta = meta
    }
}

/// Whether a call succeeded.
package enum ResultStatus: Sendable, Hashable {
    /// `isError` absent.
    case success
    /// `isError: true`.
    case error
}

/// One content block.
package enum ContentBlock: Sendable, Hashable {
    /// Text.
    case text(String)
    /// An image, base64.
    case image(base64: String, mimeType: String)
    /// A link to a resource.
    case resourceLink(uri: String, name: String, mimeType: String?)

    /// The block's JSON.
    package var jsonValue: JSONValue {
        switch self {
        case .text(let text):
            ["type": "text", "text": .string(text)]
        case .image(let base64, let mimeType):
            ["type": "image", "data": .string(base64), "mimeType": .string(mimeType)]
        case .resourceLink(let uri, let name, let mimeType):
            mimeType.map { ["type": "resource_link", "uri": .string(uri), "name": .string(name), "mimeType": .string($0)] }
                ?? ["type": "resource_link", "uri": .string(uri), "name": .string(name)]
        }
    }
}

/// The input a call or read needs, in key order.
package struct InputRequests: Sendable, Hashable {
    /// The requests by key.
    package let entries: [InputRequestEntry]

    /// Requests.
    package init(entries: [InputRequestEntry]) {
        self.entries = entries
    }

    /// The modes these requests need.
    package var modes: Set<ElicitationMode> {
        Set(entries.map(\.request.mode))
    }
}

/// One keyed input request.
package struct InputRequestEntry: Sendable, Hashable {
    /// The key the answer comes back under.
    package let key: String
    /// The request.
    package let request: InputRequest

    /// An entry.
    package init(key: String, request: InputRequest) {
        self.key = key
        self.request = request
    }
}

/// One elicitation.
package enum InputRequest: Sendable, Hashable {
    /// A form: a message and a flat object schema (never asking for a secret).
    case form(message: String, requestedSchema: JSONValue)
    /// A URL to open; `elicitationId` is sent only on 2025-11-25 sessions.
    case url(message: String, url: String, elicitationId: String)

    /// The request's mode.
    package var mode: ElicitationMode {
        switch self {
        case .form: .form
        case .url: .url
        }
    }
}

/// One page of resources.
package struct ResourceListing: Sendable, Hashable {
    /// The resources (each a `Resource` object).
    package let resources: [JSONValue]
    /// The cursor of the next page.
    package let next: String?

    /// A page.
    package init(resources: [JSONValue], next: String?) {
        self.resources = resources
        self.next = next
    }
}

/// One page of resource templates.
package struct ResourceTemplateListing: Sendable, Hashable {
    /// The templates (each a `ResourceTemplate` object).
    package let templates: [JSONValue]
    /// The cursor of the next page.
    package let next: String?

    /// A page.
    package init(templates: [JSONValue], next: String?) {
        self.templates = templates
        self.next = next
    }
}

/// A read as the handler sees it.
package struct ResourceReadRequest: Sendable {
    /// The URI as the client sent it.
    package let uri: String
    /// What this request declared.
    package let peer: RequestPeer
    /// Answers to an earlier `inputRequired`.
    package let inputResponses: [String: JSONView]
    /// The echoed state token.
    package let requestState: String?

    /// A read.
    package init(uri: String, peer: RequestPeer, inputResponses: [String: JSONView], requestState: String?) {
        self.uri = uri
        self.peer = peer
        self.inputResponses = inputResponses
        self.requestState = requestState
    }
}

/// How long a client may cache a read.
package enum CacheLifetime: Sendable, Hashable {
    /// Lists and other slow-changing reads: 30 seconds.
    case list
    /// Message-bearing reads: never cached.
    case uncached

    /// `ttlMs`.
    package var milliseconds: Int64 {
        switch self {
        case .list: 30_000
        case .uncached: 0
        }
    }
}

/// The outcome of a read.
package enum ReadOutcome: Sendable {
    /// The contents (each a `TextResourceContents` or `BlobResourceContents` object).
    case contents([JSONValue], lifetime: CacheLifetime)
    /// The read needs input.
    case inputRequired(InputRequests, state: SealedToken)
    /// No such resource, or one the client may not see: `-32602` modern, `-32002` legacy.
    case notFound
    /// Any other failure, with its fixed code (10.1).
    case failed(MCPFault)
}

/// One page of prompts.
package struct PromptListing: Sendable, Hashable {
    /// The prompts (each a `Prompt` object).
    package let prompts: [JSONValue]
    /// The cursor of the next page.
    package let next: String?

    /// A page.
    package init(prompts: [JSONValue], next: String?) {
        self.prompts = prompts
        self.next = next
    }
}

/// A `prompts/get`.
package struct PromptGetRequest: Sendable {
    /// The prompt's name as sent.
    package let name: String
    /// What this request declared.
    package let peer: RequestPeer

    /// A get.
    package init(name: String, peer: RequestPeer) {
        self.name = name
        self.peer = peer
    }
}

/// A prompt's messages.
package struct PromptResult: Sendable, Hashable {
    /// The `messages` array.
    package let messages: [JSONValue]

    /// A result.
    package init(messages: [JSONValue]) {
        self.messages = messages
    }
}

/// What a listen stream or legacy session wants to hear about.
package struct ChangeInterest: Sendable, Hashable {
    /// The list changes asked for.
    package let lists: Set<ListKind>
    /// The resource URIs asked for.
    package let resources: ResourceInterest

    /// An interest.
    package init(lists: Set<ListKind>, resources: ResourceInterest) {
        self.lists = lists
        self.resources = resources
    }
}

/// Which resources' updates are wanted.
package enum ResourceInterest: Sendable, Hashable {
    /// Exactly these URIs (a listen stream's honoured subset).
    case only([String])
    /// Every URI the peer may see (a legacy session, which filters by its own subscriptions).
    case every
}

/// A listing whose changes can be announced.
package enum ListKind: Sendable, Hashable, CaseIterable {
    /// `notifications/tools/list_changed`.
    case tools
    /// `notifications/resources/list_changed`.
    case resources
}

/// One change the handler announces.
package enum ServerChange: Sendable, Hashable {
    /// A listing changed.
    case listChanged(ListKind)
    /// A resource changed.
    case resourceUpdated(uri: String)
    /// A legacy URL elicitation finished (2025-11-25 only).
    case elicitationCompleted(elicitationId: String)
    /// A Claude Code channel push (`notifications/claude/channel`), written only on a `--claude-channel` connection.
    case channel(ChannelNotice)
}

/// One `notifications/claude/channel` (agent access 8.7): Fabric's own `content` and the labelled `meta` attributes,
/// each value already checked by the handler, so the protocol layer writes them as given.
package struct ChannelNotice: Sendable, Hashable {
    /// The text Claude Code shows the model.
    package let content: String
    /// The attributes, by their fixed keys.
    package let meta: [String: String]

    /// A notice.
    package init(content: String, meta: [String: String]) {
        self.content = content
        self.meta = meta
    }
}
