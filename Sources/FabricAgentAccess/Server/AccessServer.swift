package import FabricCore
package import FabricMCP
internal import FabricRuntime
package import FabricSync

/// The agent-access server (agent access 2.1, 5.9): implements `MCPHandler` over a catalog, the grant directory, the
/// gate facts, the rate limiter and the command gateway. It looks a connection's grants up from its measured principal
/// at every request, so a revocation reaches the next request without the protocol layer knowing grants exist. Steps 1
/// to 5 run here; steps 6 to 15 in the tool's typed pipeline (`CallPipeline`), which reads the facts that choose the
/// offered accounts only at step 8. No composition builds one
/// yet: only the framework tests do, until `AgentAccess.compose` lands in W12.7e (CR-W12-102 (4)).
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
    /// The services a call's steps use.
    private let services: CallServices
    /// Calls in flight per connection.
    private var inFlight: [Int: Int] = [:]
    /// Calls in flight in the process.
    private var inFlightTotal = 0

    /// A server; `activity` holds the process awake for each call (`AssertedWork.agentAccessCall`, never during a wait),
    /// `demand` learns the accounts each call is for (2.4) and `confirmations` holds this agent start's epoch and used
    /// set (4.7), and `files` serves step 11 (7.7).
    package init(
        catalog: AccessCatalog, grants: any GrantDirectory, facts: any AccountFactsSource, limiter: AccessRateLimiter, info: ServerInfo,
        commands: CommandGateway, activity: any ActivityAssertions, demand: AccessDemand, confirmations: ConfirmationLedger, files: FileServices
    ) {
        self.catalog = catalog
        self.grants = grants
        self.facts = facts
        self.limiter = limiter
        self.info = info
        services = CallServices(
            gateway: commands, activity: activity, reporters: catalog.reporters, demand: demand, confirmations: confirmations, files: files)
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
            let offering = await CallGrants.offering(
                readsFacts: tool.descriptor.listingReadsAccountFacts, among: Self.holding(tool.descriptor, among: client.grants), facts: facts,
                gate: tool.listingGate)
            if !offering.isEmpty {
                listed.append(tool.descriptor.listed(narrowingAccountTo: offering.map(\.user.rawValue)))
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
        let holding = Self.holding(tool.descriptor, among: client.grants)
        guard !holding.isEmpty else {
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
        // Steps 6 to 15; step 8 reads the facts that choose among exactly the accounts the listing names.
        let invocation = ToolInvocation(
            arguments: call.arguments, client: client, holding: holding, facts: facts, progress: call.progress, peer: call.peer,
            line: .line(call.lineIdentity(on: peer)), inputResponses: call.inputResponses, requestState: call.requestState,
            connection: peer.connection, services: services)
        return await tool.invoke(invocation)
    }

    /// The step runner's pass (4.7): every open Fabric-side step is settled against its answer, so an Allow given while
    /// no call waits submits the step's command, and a step the app submitted is marked done.
    package func settleSteps() async throws(ToolError) {
        try await services.gateway.settleOpenSteps()
    }

    /// A change of agent access (4.6, `agentAccessChanged`): every open Fabric-side step the allow check now refuses
    /// is withdrawn, so a later Allow submits nothing.
    package func accessChanged() async throws(ToolError) {
        try await services.gateway.withdrawStepsAfterAccessChange()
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

    /// The changes announced so far: the completion of each legacy URL elicitation this connection received, once its
    /// step is answered (4.7). List and resource changes join with events and resources (W12.7d).
    package func changes(for peer: PeerContext, interest: ChangeInterest) async -> TrackedStream<ServerChange> {
        await services.gateway.steps.elicitations.feed(for: peer.connection)
    }

    /// The grants that hold `tool`'s base scope and every class listing requires (5.5).
    private static func holding(_ tool: AccessToolDescriptor, among grants: [AccessGrant]) -> [AccessGrant] {
        grants.filter { grant in grant.scope >= tool.baseScope && tool.listedClasses.allSatisfy(grant.admits) }
    }
}
