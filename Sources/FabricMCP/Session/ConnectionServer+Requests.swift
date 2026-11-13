import FabricCore
import FabricJSON
import FabricMCPRelay
import Foundation
import os

extension ConnectionServer {
    /// Runs one piece of connection work in the connection's task group.
    func perform(_ item: ConnectionWork) async {
        guard let context else {
            return
        }
        switch item {
        case .request(let request, let peer, let seq, let stop):
            let handler = handler
            let info = info
            let reply = await stop.race { [self] in
                await self.answerBytes(for: request, peer: peer, seq: seq, context: context, handler: handler, info: info)
            }
            finish(request.id, seq: seq, reply: reply)
        case .listen(let id, let interest, let stop, let announcement):
            let feed = await handler.changes(for: context, interest: interest)
            announce(announcement, subscription: id)
            _ = await stop.race { [self] in
                for await change in feed {
                    await self.deliver(change, subscription: id, interest: interest)
                }
            }
        case .legacyFeed(let revision, let stop, let announcement):
            let interest = ChangeInterest(lists: [.tools, .resources], resources: .every)
            let feed = await handler.changes(for: context, interest: interest)
            announce(announcement, subscription: nil)
            _ = await stop.race { [self] in
                for await change in feed {
                    await self.deliverLegacy(change, revision: revision)
                }
            }
        case .close(let reason):
            await connection.close(reason)
        }
    }

    /// Queues a finished request's answer; a cancelled one gets none (its drop answer was settled at the cancel).
    private func finish(_ id: RPCID, seq: LineSequence, reply: [UInt8]?) {
        let wasInFlight = inFlight.removeValue(forKey: id) != nil
        guard let reply else {
            return
        }
        answer(reply, id: id, settling: wasInFlight ? seq : nil)
    }

    /// The answer to one request, built from the handler's era-neutral answer.
    private nonisolated func answerBytes(
        for request: IncomingRequest, peer: RequestPeer, seq: LineSequence, context: PeerContext, handler: any MCPHandler,
        info: ServerInfo
    ) async -> [UInt8] {
        let id = request.id
        let params = request.params
        let page = ListPage(cursor: try? params?["cursor"]?.string())
        switch request.method {
        case .initialize:
            return await initializeResult(id: id, peer: peer, context: context, handler: handler)
        case .discover:
            let description = await handler.describe(for: context)
            let members: JSONObject = [
                "supportedVersions": .array(Wire.supportedVersions.map { .string($0.rawValue) }),
                "capabilities": Wire.capabilities(channel: false), "instructions": .string(description.instructions),
            ]
            return Wire.result(
                id: id,
                Wire.envelope(members, era: .modern, info: info, cache: .cacheable(milliseconds: 300_000), icon: description.icon))
        case .toolsList:
            do {
                let listing = try await handler.listTools(for: context, page: page)
                var members: JSONObject = ["tools": .array(listing.tools.map(\.jsonValue))]
                members["nextCursor"] = listing.next.map { .string($0) }
                return Wire.result(id: id, Wire.envelope(members, era: peer.era, info: info, cache: .cacheable(milliseconds: 30_000)))
            } catch {
                return Wire.error(id: id, error)
            }
        case .resourcesList:
            do {
                let listing = try await handler.listResources(for: context, page: page)
                var members: JSONObject = ["resources": .array(listing.resources)]
                members["nextCursor"] = listing.next.map { .string($0) }
                return Wire.result(id: id, Wire.envelope(members, era: peer.era, info: info, cache: .cacheable(milliseconds: 30_000)))
            } catch {
                return Wire.error(id: id, error)
            }
        case .resourceTemplatesList:
            do {
                let listing = try await handler.listResourceTemplates(for: context, page: page)
                var members: JSONObject = ["resourceTemplates": .array(listing.templates)]
                members["nextCursor"] = listing.next.map { .string($0) }
                return Wire.result(id: id, Wire.envelope(members, era: peer.era, info: info, cache: .cacheable(milliseconds: 30_000)))
            } catch {
                return Wire.error(id: id, error)
            }
        case .promptsList:
            do {
                let listing = try await handler.listPrompts(for: context, page: page)
                var members: JSONObject = ["prompts": .array(listing.prompts)]
                members["nextCursor"] = listing.next.map { .string($0) }
                return Wire.result(id: id, Wire.envelope(members, era: peer.era, info: info, cache: .cacheable(milliseconds: 30_000)))
            } catch {
                return Wire.error(id: id, error)
            }
        case .promptsGet:
            guard let name = try? params?["name"]?.string() else {
                return Wire.error(id: id, MCPFault(code: .invalidParams, message: "prompts/get needs a name."))
            }
            do {
                let prompt = try await handler.getPrompt(PromptGetRequest(name: name, peer: peer), for: context)
                return Wire.result(id: id, Wire.envelope(["messages": .array(prompt.messages)], era: peer.era, info: info, cache: .none))
            } catch {
                return Wire.error(id: id, error)
            }
        case .resourcesRead:
            return await readResult(request, peer: peer, context: context, handler: handler, info: info)
        case .toolsCall:
            return await callResult(request, peer: peer, seq: seq, context: context, handler: handler, info: info)
        case .ping, .subscriptionsListen, .resourcesSubscribe, .resourcesUnsubscribe, .unsupported, .unknown:
            return Wire.error(id: id, MCPFault(code: .methodNotFound, message: "Method not found."))
        }
    }

    /// The `initialize` result: the negotiated legacy revision, Fabric's fixed capabilities and the icon only on
    /// 2025-11-25, since 2025-06-18 defines no `icons`.
    private nonisolated func initializeResult(
        id: RPCID, peer: RequestPeer, context: PeerContext, handler: any MCPHandler
    ) async -> [UInt8] {
        let description = await handler.describe(for: context)
        let revision: ProtocolRevision = if case .legacy(let negotiated) = peer.era { negotiated } else { .legacy }
        let icon = revision.hasIconsAndURLElicitation ? description.icon : nil
        let members: JSONObject = [
            "protocolVersion": .string(revision.rawValue),
            "capabilities": Wire.capabilities(channel: context.mode == .claudeChannel),
            "serverInfo": description.info.jsonValue(icon: icon), "instructions": .string(description.instructions),
        ]
        return Wire.result(id: id, members)
    }

    /// A `resources/read`: contents, the modern `InputRequiredResult`, or the era's error.
    private nonisolated func readResult(
        _ request: IncomingRequest, peer: RequestPeer, context: PeerContext, handler: any MCPHandler, info: ServerInfo
    ) async -> [UInt8] {
        guard let uri = try? request.params?["uri"]?.string() else {
            return Wire.error(id: request.id, MCPFault(code: .invalidParams, message: "resources/read needs a uri."))
        }
        let read = ResourceReadRequest(
            uri: uri, peer: peer, inputResponses: Self.inputResponses(request.params),
            requestState: try? request.params?["requestState"]?.string())
        switch await handler.readResource(read, for: context) {
        case .contents(let contents, let lifetime):
            return Wire.result(
                id: request.id,
                Wire.envelope(["contents": .array(contents)], era: peer.era, info: info, cache: .cacheable(milliseconds: lifetime.milliseconds)))
        case .inputRequired(let requests, let state):
            guard case .modern = peer.era, requests.modes.isSubset(of: peer.capabilities.elicitation) else {
                return Wire.error(id: request.id, Self.missingCapability(requests))
            }
            return Wire.result(id: request.id, Self.inputRequired(requests, state: state, info: info))
        case .notFound:
            let code: RPCErrorCode = if case .modern = peer.era { .invalidParams } else { .resourceNotFound }
            return Wire.error(id: request.id, MCPFault(code: code, message: "Resource not found.", data: ["uri": .string(uri)]))
        case .failed(let fault):
            return Wire.error(id: request.id, fault)
        }
    }

    /// A `tools/call`: the handler's result in the era's shape. In the legacy era an `inputRequired` becomes one
    /// `elicitation/create` per request, whose answers are passed to the handler again, so tool bodies see one model.
    private nonisolated func callResult(
        _ request: IncomingRequest, peer: RequestPeer, seq: LineSequence, context: PeerContext, handler: any MCPHandler,
        info: ServerInfo
    ) async -> [UInt8] {
        guard let name = try? request.params?["name"]?.string() else {
            return Wire.error(id: request.id, MCPFault(code: .invalidParams, message: "tools/call needs a name."))
        }
        let arguments = request.params?["arguments"]
        if let arguments, arguments.kind != .object {
            return Wire.error(id: request.id, MCPFault(code: .invalidParams, message: "arguments must be an object."))
        }
        let progress = progressReporter(request)
        var responses = Self.inputResponses(request.params)
        var state = try? request.params?["requestState"]?.string()
        for _ in 0..<4 {
            let call = ToolCall(
                name: name, arguments: arguments, peer: peer, line: seq, inputResponses: responses, requestState: state,
                progress: progress)
            switch await handler.callTool(call, for: context) {
            case .complete(let body):
                return Wire.result(id: request.id, Self.callToolResult(body, era: peer.era, info: info))
            case .fault(let fault):
                return Wire.error(id: request.id, fault)
            case .inputRequired(let requests, let sealed):
                guard requests.modes.isSubset(of: Self.modes(of: peer)) else {
                    return Wire.error(id: request.id, Self.missingCapability(requests))
                }
                guard case .legacy(let revision) = peer.era else {
                    return Wire.result(id: request.id, Self.inputRequired(requests, state: sealed, info: info))
                }
                responses = await elicit(requests, revision: revision, for: request.id)
                state = sealed.text
            }
        }
        return Wire.error(id: request.id, MCPFault(code: .internalError, message: "Too many rounds of input."))
    }

    /// The modes a request may be asked for: what it declared, and on 2025-06-18 never URL mode.
    private nonisolated static func modes(of peer: RequestPeer) -> Set<ElicitationMode> {
        if case .legacy(let revision) = peer.era, !revision.hasIconsAndURLElicitation {
            return peer.capabilities.elicitation.subtracting([.url])
        }
        return peer.capabilities.elicitation
    }

    /// Sends one legacy `elicitation/create` per request, in key order, and collects the answers by key. Each
    /// message has exactly the members its revision defines: on 2025-06-18 no `mode`.
    private func elicit(_ requests: InputRequests, revision: ProtocolRevision, for call: RPCID) async -> [String: JSONView] {
        var answers: [String: JSONView] = [:]
        for entry in requests.entries {
            let id = RPCID(text: "fabric-e\(nextElicitation)")
            nextElicitation += 1
            var params: JSONObject = [:]
            switch entry.request {
            case .form(let message, let schema):
                if revision.hasIconsAndURLElicitation {
                    params["mode"] = "form"
                }
                params["message"] = .string(message)
                params["requestedSchema"] = schema
            case .url(let message, let url, let elicitationId):
                params["mode"] = "url"
                params["message"] = .string(message)
                params["elicitationId"] = .string(elicitationId)
                params["url"] = .string(url)
            }
            let answer: ElicitationAnswer = await TrackedContinuation.wait { (resumer: TrackedResumer<ElicitationAnswer, Never>) in
                elicitations[id] = PendingElicitation(request: call, answer: resumer)
                outbound.yield(.line(Wire.request(id: id, method: "elicitation/create", params: params), settles: nil))
            }
            switch answer {
            case .result(let view): answers[entry.key] = view
            case .cancelled: answers[entry.key] = CancelledElicitation.view
            }
        }
        return answers
    }

    /// A `CallToolResult` in the era's shape; an error result carries no `structuredContent`.
    private nonisolated static func callToolResult(_ body: ToolResultBody, era: MCPEra, info: ServerInfo) -> JSONObject {
        var members: JSONObject = ["content": .array(body.content.map(\.jsonValue))]
        switch body.status {
        case .success:
            if let structured = body.structured {
                members["structuredContent"] = structured
            }
        case .error:
            members["isError"] = true
        }
        return Wire.envelope(members, era: era, info: info, cache: .none, ownMeta: body.meta)
    }

    /// A modern `InputRequiredResult`; no `elicitationId` (2026-07-28 removed it).
    private nonisolated static func inputRequired(_ requests: InputRequests, state: SealedToken, info: ServerInfo) -> JSONObject {
        var entries = JSONObject()
        for entry in requests.entries {
            let params: JSONValue =
                switch entry.request {
                case .form(let message, let schema): ["mode": "form", "message": .string(message), "requestedSchema": schema]
                case .url(let message, let url, _): ["mode": "url", "message": .string(message), "url": .string(url)]
                }
            entries[JSONKey(entry.key)] = ["method": "elicitation/create", "params": params]
        }
        return Wire.envelope(
            ["inputRequests": .object(entries), "requestState": .string(state.text)], era: .modern, info: info, cache: .none,
            resultType: .inputRequired)
    }

    /// `-32021` naming the elicitation capability a request would need.
    private nonisolated static func missingCapability(_ requests: InputRequests) -> MCPFault {
        var modes = JSONObject()
        for mode in ElicitationMode.allCases where requests.modes.contains(mode) {
            modes[JSONKey(mode.rawValue)] = [:]
        }
        return MCPFault(
            code: .missingClientCapability, message: "The request did not declare the elicitation this call needs.",
            data: ["requiredCapabilities": ["elicitation": .object(modes)]])
    }

    /// A request's `inputResponses`, by key.
    private nonisolated static func inputResponses(_ params: JSONView?) -> [String: JSONView] {
        guard let members = try? params?["inputResponses"]?.members() else {
            return [:]
        }
        var responses: [String: JSONView] = [:]
        for member in members {
            responses[member.key.rawValue] = member.value
        }
        return responses
    }

    /// The reporter for a request that carries `_meta.progressToken`.
    private nonisolated func progressReporter(_ request: IncomingRequest) -> ProgressReporter? {
        guard let token = request.meta?["progressToken"], token.kind == .string || token.kind == .number,
            let value = try? token.value()
        else {
            return nil
        }
        let queue = outbound
        return ProgressReporter(token: value) { notification in
            queue.yield(.line(notification.encoded(), settles: nil))
        }
    }

    /// The announcements of a feed restored after a reconnect.
    private func announce(_ announcement: ResumeAnnouncement, subscription: RPCID?) {
        guard case .restored(let uris, let lists) = announcement else {
            return
        }
        let meta: JSONObject = subscription.map { [Wire.subscriptionIdKey: $0.jsonValue] } ?? [:]
        for uri in uris {
            notify("notifications/resources/updated", Self.params(["uri": .string(uri)], meta: meta))
        }
        if lists.contains(.tools) {
            notify("notifications/tools/list_changed", Self.params([:], meta: meta))
        }
        if lists.contains(.resources) {
            notify("notifications/resources/list_changed", Self.params([:], meta: meta))
        }
    }

    /// One change on a listen stream: only kinds the stream asked for, each carrying its `subscriptionId`. A subscribed URI
    /// matches an update in the handler's canonical form, so a client that spelt it otherwise is told (agent access 9).
    private func deliver(_ change: ServerChange, subscription: RPCID, interest: ChangeInterest) {
        guard listens[subscription] != nil else {
            return
        }
        let meta: JSONObject = [Wire.subscriptionIdKey: subscription.jsonValue]
        switch change {
        case .listChanged(.tools) where interest.lists.contains(.tools):
            notify("notifications/tools/list_changed", Self.params([:], meta: meta))
        case .listChanged(.resources) where interest.lists.contains(.resources):
            notify("notifications/resources/list_changed", Self.params([:], meta: meta))
        case .resourceUpdated(let uri) where Self.uris(of: interest).contains(where: { handler.canonicalURI($0) == uri }):
            notify("notifications/resources/updated", Self.params(["uri": .string(uri)], meta: meta))
        case .listChanged, .resourceUpdated, .elicitationCompleted, .channel:
            break
        }
    }

    /// One change on a legacy session: list changes unsolicited, updates for subscribed URIs only,
    /// `notifications/elicitation/complete` only on 2025-11-25, and `notifications/claude/channel` only on a
    /// `--claude-channel` connection (agent access 8.7), whose `meta` values are written as Claude Code's labelled
    /// attributes.
    private func deliverLegacy(_ change: ServerChange, revision: ProtocolRevision) {
        guard let session = legacy, session.revision == revision else {
            return
        }
        switch change {
        case .listChanged(.tools):
            notify("notifications/tools/list_changed", [:])
        case .listChanged(.resources):
            notify("notifications/resources/list_changed", [:])
        case .resourceUpdated(let uri) where session.subscriptions.keys.contains(where: { handler.canonicalURI($0) == uri }):
            notify("notifications/resources/updated", ["uri": .string(uri)])
        case .elicitationCompleted(let elicitationId) where revision.hasIconsAndURLElicitation:
            notify("notifications/elicitation/complete", ["elicitationId": .string(elicitationId)])
        case .channel(let notice) where context?.mode == .claudeChannel:
            var meta = JSONObject()
            for key in notice.meta.keys.sorted() {
                meta[JSONKey(key)] = .string(notice.meta[key] ?? "")
            }
            notify("notifications/claude/channel", ["content": .string(notice.content), "meta": .object(meta)])
        case .resourceUpdated, .elicitationCompleted, .channel:
            break
        }
    }

    /// Notification params with `_meta` when it has members.
    private static func params(_ members: JSONObject, meta: JSONObject) -> JSONObject {
        var params = members
        if !meta.members.isEmpty {
            params["_meta"] = .object(meta)
        }
        return params
    }
}
