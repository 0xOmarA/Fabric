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
        let icon = revision != .legacyJune ? description.icon : nil
        let members: JSONObject = [
            "protocolVersion": .string(revision.rawValue),
            "capabilities": Wire.capabilities(channel: context.mode == .claudeChannel),
            "serverInfo": description.info.jsonValue(icon: icon), "instructions": .string(description.instructions),
        ]
        return Wire.result(id: id, members)
    }

    private nonisolated func readResult(
        _ request: IncomingRequest, peer: RequestPeer, context: PeerContext, handler: any MCPHandler, info: ServerInfo
    ) async -> [UInt8] {
        guard let uri = try? request.params?["uri"]?.string() else {
            return Wire.error(id: request.id, MCPFault(code: .invalidParams, message: "resources/read needs a uri."))
        }
        let read = ResourceReadRequest(uri: uri, peer: peer)
        switch await handler.readResource(read, for: context) {
        case .contents(let contents, let lifetime):
            return Wire.result(
                id: request.id,
                Wire.envelope(["contents": .array(contents)], era: peer.era, info: info, cache: .cacheable(milliseconds: lifetime.milliseconds)))
        case .notFound:
            let code: RPCErrorCode = if case .modern = peer.era { .invalidParams } else { .resourceNotFound }
            return Wire.error(id: request.id, MCPFault(code: code, message: "Resource not found.", data: ["uri": .string(uri)]))
        case .failed(let fault):
            return Wire.error(id: request.id, fault)
        }
    }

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
        let call = ToolCall(name: name, arguments: arguments, peer: peer, line: seq, progress: progressReporter(request))
        switch await handler.callTool(call, for: context) {
        case .complete(let body):
            return Wire.result(id: request.id, Self.callToolResult(body, era: peer.era, info: info))
        case .fault(let fault):
            return Wire.error(id: request.id, fault)
        }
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
        case .listChanged, .resourceUpdated, .channel:
            break
        }
    }

    /// One change on a legacy session: list changes unsolicited, updates for subscribed URIs only,
    /// Only send channel notifications on a channel connection.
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
        case .channel(let notice) where context?.mode == .claudeChannel:
            var meta = JSONObject()
            for key in notice.meta.keys.sorted() {
                meta[JSONKey(key)] = .string(notice.meta[key] ?? "")
            }
            notify("notifications/claude/channel", ["content": .string(notice.content), "meta": .object(meta)])
        case .resourceUpdated, .channel:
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
