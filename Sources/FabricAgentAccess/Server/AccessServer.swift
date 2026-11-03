package import FabricCore
package import FabricMCP
internal import FabricRuntime

/// The agent-access server (agent access 2.1, 5.9): implements `MCPHandler` over a catalog, the grant directory, the
/// gate facts and the rate limiter. It looks a connection's grants up from its measured principal at every request, so
/// a revocation reaches the next request without the protocol layer knowing grants exist. Only
/// `AgentAccess.compose` builds one in production (lint AA-L5).
package actor AccessServer: MCPHandler {
    /// The most requests in flight per connection, waits not counted (12.2).
    package static let maximumInFlightPerConnection = 8
    /// The most requests in flight in the process.
    package static let maximumInFlight = 64

    /// The tools.
    private let catalog: AccessCatalog
    /// Where standings come from.
    private let grants: any GrantDirectory
    /// Where gate facts come from.
    private let facts: any AccountFactsSource
    /// The token buckets.
    private let limiter: AccessRateLimiter
    /// What `describe` sends.
    private let info: ServerInfo
    /// Calls in flight per connection.
    private var inFlight: [Int: Int] = [:]
    /// Calls in flight in the process.
    private var inFlightTotal = 0

    /// A server.
    package init(
        catalog: AccessCatalog, grants: any GrantDirectory, facts: any AccountFactsSource, limiter: AccessRateLimiter, info: ServerInfo
    ) {
        self.catalog = catalog
        self.grants = grants
        self.facts = facts
        self.limiter = limiter
        self.info = info
    }

    /// Server info and the constant instructions.
    package func describe(for peer: PeerContext) async -> ServerDescription {
        ServerDescription(info: info, instructions: ServerInstructions.text, icon: nil)
    }

    /// The listing (5.6): before approval every tool, ungated; after it, the tools whose scope and classes a grant
    /// holds and whose account gate holds on at least one granted account, each `account` narrowed to those accounts.
    /// A function of the principal and its grants only, so every connection of a principal gets identical bytes.
    package func listTools(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ToolListing {
        guard page.cursor == nil else {
            throw MCPFault(code: .invalidParams, message: "Invalid cursor.")
        }
        guard case .approved(let client) = await grants.standing(of: peer.principal) else {
            return ToolListing(tools: catalog.descriptors.map { $0.listed(narrowingAccountTo: nil) }, next: nil)
        }
        var listed: [ToolDescriptor] = []
        for tool in catalog.tools {
            var accounts: [String] = []
            for grant in Self.holding(tool.descriptor, among: client.grants) {
                guard let capabilities = try? await facts.capabilities(of: grant), tool.listingGate(capabilities) else {
                    continue
                }
                accounts.append(grant.user.rawValue)
            }
            if !accounts.isEmpty {
                listed.append(tool.descriptor.listed(narrowingAccountTo: accounts))
            }
        }
        return ToolListing(tools: listed, next: nil)
    }

    /// A call: steps 1 to 5 here, the typed steps in the tool's pipeline.
    package func callTool(_ call: ToolCall, for peer: PeerContext) async -> CallOutcome {
        // Step 1: the name.
        guard let tool = catalog.tool(named: ToolName(wire: call.name)) else {
            return .fault(MCPFault(code: .invalidParams, message: "Unknown tool."))
        }
        // Step 2: the client.
        let client: ApprovedClient
        switch await grants.standing(of: peer.principal) {
        case .unidentifiable: return .complete(ToolError.clientUnidentifiable.resultBody)
        case .notApproved: return .complete(ToolError.clientNotApproved.resultBody)
        case .denied: return .complete(ToolError.clientDenied.resultBody)
        case .approved(let approved): client = approved
        }
        // Step 3: the base scope and the consented classes.
        let offering = Self.holding(tool.descriptor, among: client.grants)
        guard !offering.isEmpty else {
            return .complete(ToolError.scopeInsufficient(tool.descriptor.baseScope).resultBody)
        }
        // Step 4: the in-flight bounds.
        guard inFlight[peer.connection, default: 0] < Self.maximumInFlightPerConnection, inFlightTotal < Self.maximumInFlight else {
            return .complete(ToolError.busy(retryAfter: .seconds(1)).resultBody)
        }
        // The call counts from here, before the first suspension, so concurrent calls cannot pass the bound together.
        inFlight[peer.connection, default: 0] += 1
        inFlightTotal += 1
        defer {
            inFlight[peer.connection, default: 1] -= 1
            if inFlight[peer.connection] == 0 {
                inFlight[peer.connection] = nil
            }
            inFlightTotal -= 1
        }
        // Step 5: the rate bucket.
        if case .refused(let delay) = await limiter.take(tool.descriptor.rate, for: client.key) {
            return .complete(ToolError.rateLimited(retryAfter: delay).resultBody)
        }
        let invocation = ToolInvocation(
            arguments: call.arguments, client: client, offering: offering, facts: facts, progress: call.progress)
        return .complete(await tool.invoke(invocation))
    }

    /// No resources yet.
    package func listResources(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceListing {
        ResourceListing(resources: [], next: nil)
    }

    /// No resource templates yet.
    package func listResourceTemplates(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> ResourceTemplateListing {
        ResourceTemplateListing(templates: [], next: nil)
    }

    /// Every resource is unknown until resources are registered.
    package func readResource(_ read: ResourceReadRequest, for peer: PeerContext) async -> ReadOutcome {
        .notFound
    }

    /// No prompts.
    package func listPrompts(for peer: PeerContext, page: ListPage) async throws(MCPFault) -> PromptListing {
        PromptListing(prompts: [], next: nil)
    }

    /// Every prompt is unknown.
    package func getPrompt(_ get: PromptGetRequest, for peer: PeerContext) async throws(MCPFault) -> PromptResult {
        throw MCPFault(code: .invalidParams, message: "Unknown prompt.")
    }

    /// No change is announced yet: a stream that ends only when its reader is cancelled.
    package func changes(for peer: PeerContext, interest: ChangeInterest) async -> TrackedStream<ServerChange> {
        TrackedStream<ServerChange>.makeStream().stream
    }

    /// The grants that hold `tool`'s base scope and every class listing requires (5.5).
    private static func holding(_ tool: AccessToolDescriptor, among grants: [AccessGrant]) -> [AccessGrant] {
        grants.filter { grant in grant.scope >= tool.baseScope && tool.listedClasses.allSatisfy(grant.admits) }
    }
}
