import FabricCore
import FabricJSON
import FabricMCPRelay
import Foundation
import os

extension ConnectionServer {
    /// Classifies one complete line and acknowledges it before anything acts on it.
    func handle(seq: LineSequence, bytes: [UInt8], replay: LineOrigin) {
        switch IncomingLine.classify(bytes, limits: limits) {
        case .refused(let refusal):
            refuse(seq, refusal)
        case .notification(let notification):
            outbound.yield(.frame(.received(seq: seq)))
            receive(notification)
        case .response(let response):
            outbound.yield(.frame(.received(seq: seq)))
            receive(response)
        case .request(let request):
            route(request, seq: seq, bytes: bytes, origin: replay)
        }
    }

    /// Answers a refused line per era: with its id when one was read, otherwise with no `id` member; a 2025-06-18
    /// session drops an id-less refusal, since that revision requires the id.
    private func refuse(_ seq: LineSequence, _ refusal: LineRefusal) {
        outbound.yield(.frame(.received(seq: seq)))
        if refusal.id == nil, legacy?.revision == .legacyJune {
            Log.agentAccess.debug("an unanswerable line was dropped on a 2025-06-18 session")
            return
        }
        let message: String =
            switch refusal.reason {
            case .unparsable, .tooDeep: "The message is not valid JSON, or nests too deeply."
            case .batch: "Batches are not supported."
            case .notAnObject, .invalid, .tooLong: "The message is not a valid JSON-RPC request."
            }
        respondNow(refusal.id, MCPFault(code: refusal.reason.code, message: message))
    }

    /// Handles a notification; none is ever answered.
    private func receive(_ notification: IncomingNotification) {
        switch notification.method {
        case .initialized, .progress, .rootsListChanged:
            break
        case .cancelled:
            guard let params = notification.params, let idView = params["requestId"], let id = RPCID(json: idView) else {
                return
            }
            cancel(id)
        case .unknownNotification:
            Log.agentAccess.debug("an unknown notification was dropped")
        }
    }

    /// The client cancelled a request or a listen stream.
    private func cancel(_ id: RPCID) {
        if let request = inFlight.removeValue(forKey: id) {
            request.stop.fire()
            outbound.yield(.frame(.settled(seq: request.line)))
            for (key, elicitation) in elicitations where elicitation.request == id {
                elicitations[key] = nil
                elicitation.answer.resume(returning: .cancelled)
            }
            return
        }
        if listens[id] != nil {
            endStream(id)
        }
    }

    /// Ends a listen stream gracefully: its successful result and the stdio `notifications/cancelled`, both carrying
    /// its `subscriptionId`, then the retained line is released.
    func endStream(_ id: RPCID) {
        guard let stream = listens.removeValue(forKey: id) else {
            return
        }
        stream.stop.fire()
        let meta: JSONObject = [Wire.subscriptionIdKey: id.jsonValue]
        answer(Wire.result(id: id, Wire.envelope(JSONObject(), era: .modern, info: info, cache: .none, ownMeta: meta)), id: id, settling: nil)
        notify("notifications/cancelled", ["requestId": id.jsonValue, "_meta": .object(meta)])
        release(stream.line)
    }

    /// A response to one of Fabric's own requests; an unknown id is ignored and logged by case.
    private func receive(_ response: IncomingResponse) {
        guard let elicitation = elicitations.removeValue(forKey: response.id) else {
            Log.agentAccess.debug("a response with an unknown id was ignored")
            return
        }
        switch response.outcome {
        case .result(let view): elicitation.answer.resume(returning: .result(view))
        case .error: elicitation.answer.resume(returning: .cancelled)
        }
    }

    /// Decides the request's era from the request alone (3.6) and routes it.
    private func route(_ request: IncomingRequest, seq: LineSequence, bytes: [UInt8], origin: LineOrigin) {
        let channel = context?.mode == .claudeChannel
        if request.method == .initialize {
            initialize(request, seq: seq, bytes: bytes, origin: origin)
            return
        }
        if channel, request.method == .discover {
            acknowledgeAndRefuse(request, seq, MCPFault(code: .methodNotFound, message: "This connection serves the handshake revisions only."))
            return
        }
        if let meta = request.meta, let version = meta[Wire.protocolVersionKey] {
            guard !channel else {
                acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidRequest, message: "This connection needs initialize."))
                return
            }
            let requested = (try? version.string()) ?? ""
            guard requested == ProtocolRevision.modern.rawValue else {
                let data: JSONValue = ["supported": [.string(ProtocolRevision.modern.rawValue)], "requested": .string(requested)]
                acknowledgeAndRefuse(request, seq, MCPFault(code: .unsupportedProtocolVersion, message: "Unsupported protocol version.", data: data))
                return
            }
            guard meta[Wire.clientCapabilitiesKey]?.kind == .object else {
                acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidParams, message: "The request's _meta lacks clientCapabilities."))
                return
            }
            let peer = RequestPeer(
                era: .modern, capabilities: ClientCapabilities(json: meta[Wire.clientCapabilitiesKey]),
                declaredClient: DeclaredClientInfo(json: meta[Wire.clientInfoKey]))
            serve(request, peer: peer, seq: seq, bytes: bytes, origin: origin)
            return
        }
        if request.method == .discover {
            acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidParams, message: "server/discover needs _meta."))
            return
        }
        guard let legacy else {
            acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidRequest, message: "Send initialize first."))
            return
        }
        serve(request, peer: legacy.peer, seq: seq, bytes: bytes, origin: origin)
    }

    /// Acknowledges a request it answers at once with an error.
    func acknowledgeAndRefuse(_ request: IncomingRequest, _ seq: LineSequence, _ fault: MCPFault) {
        outbound.yield(.frame(.received(seq: seq)))
        respondNow(request.id, fault)
    }

    /// `initialize`: creates (or replaces) the legacy session, retained so a reconnect restores it; a replay restores
    /// it silently, rebuilt from the request alone.
    private func initialize(_ request: IncomingRequest, seq: LineSequence, bytes: [UInt8], origin: LineOrigin) {
        let params = request.params
        let requested = (try? params?["protocolVersion"]?.string()) ?? ""
        let revision: ProtocolRevision = requested == ProtocolRevision.legacyJune.rawValue ? .legacyJune : .legacy
        let peer = RequestPeer(
            era: .legacy(revision), capabilities: ClientCapabilities(json: params?["capabilities"]),
            declaredClient: DeclaredClientInfo(json: params?["clientInfo"]))
        if case .live = origin {
            guard retain(seq, bytes: bytes, note: nil) else {
                respondNow(request.id, Self.retainedBoundFault)
                return
            }
        }
        if let previous = legacy {
            previous.stop.fire()
            release(previous.line)
            for line in previous.subscriptions.values {
                release(line)
            }
        }
        let stop = CancelSignal()
        legacy = LegacySession(revision: revision, peer: peer, line: seq, stop: stop)
        switch origin {
        case .live:
            work.yield(.legacyFeed(revision, stop, .nothing))
            work.yield(.request(request, peer, seq, CancelSignal()))
        case .replayed:
            work.yield(.legacyFeed(revision, stop, .restored(uris: [], lists: [.tools, .resources])))
        }
    }

    /// Routes a request of a known era.
    private func serve(_ request: IncomingRequest, peer: RequestPeer, seq: LineSequence, bytes: [UInt8], origin: LineOrigin) {
        switch (request.method, peer.era) {
        case (.subscriptionsListen, .modern):
            listen(request, seq: seq, bytes: bytes, origin: origin)
        case (.resourcesSubscribe, .legacy):
            subscribe(request, seq: seq, bytes: bytes, origin: origin)
        case (.resourcesUnsubscribe, .legacy):
            unsubscribe(request, seq: seq)
        case (.ping, .legacy):
            outbound.yield(.frame(.received(seq: seq)))
            answer(Wire.result(id: request.id, JSONObject()), id: request.id, settling: nil)
        case (.discover, .modern), (.toolsList, _), (.toolsCall, _), (.resourcesList, _), (.resourceTemplatesList, _),
            (.resourcesRead, _), (.promptsList, _), (.promptsGet, _):
            dispatch(request, peer: peer, seq: seq)
        case (.discover, .legacy), (.ping, .modern), (.subscriptionsListen, .legacy), (.resourcesSubscribe, .modern),
            (.resourcesUnsubscribe, .modern), (.initialize, _), (.unsupported, _), (.unknown, _):
            acknowledgeAndRefuse(request, seq, MCPFault(code: .methodNotFound, message: "Method not found."))
        }
    }

    /// Hands a request to the handler: acknowledged with its drop answer first, refused as busy past the bound.
    private func dispatch(_ request: IncomingRequest, peer: RequestPeer, seq: LineSequence) {
        guard inFlight.count < limits.inFlightRequests else {
            acknowledgeAndRefuse(request, seq, MCPFault(code: .busy, message: "Too many requests at once.", data: ["retry_after_seconds": 1]))
            return
        }
        let drop =
            request.method == .toolsCall
            ? Wire.restartedCall(id: request.id, era: peer.era, info: info) : Wire.restartedRequest(id: request.id)
        outbound.yield(.frame(.onDrop(seq: seq, bytes: Data(drop))))
        let stop = CancelSignal()
        inFlight[request.id] = InFlight(line: seq, stop: stop)
        work.yield(.request(request, peer, seq, stop))
    }

    /// `subscriptions/listen`: retained with the number of URIs it honoured as its note, acknowledged first with the
    /// honoured subset (its own first 32 URIs), which depends on nothing but the request, so it never has to grow.
    private func listen(_ request: IncomingRequest, seq: LineSequence, bytes: [UInt8], origin: LineOrigin) {
        let filter = request.params?["notifications"]
        let interest = Self.honoured(filter, limit: limits.urisPerStream)
        let note = Self.note(count: Self.uris(of: interest).count)
        switch origin {
        case .live:
            guard listens.count < limits.listenStreams else {
                acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidParams, message: "Too many listen streams on this connection."))
                return
            }
            guard retain(seq, bytes: bytes, note: note) else {
                respondNow(request.id, Self.retainedBoundFault)
                return
            }
            outbound.yield(.frame(.onGiveUp(seq: seq, bytes: Data(Wire.restartedStream(id: request.id)))))
            let stop = CancelSignal()
            listens[request.id] = ListenStream(line: seq, interest: interest, stop: stop)
            notify("notifications/subscriptions/acknowledged", [
                "notifications": Self.filterJSON(interest), "_meta": [Wire.subscriptionIdKey: request.id.jsonValue],
            ])
            work.yield(.listen(request.id, interest, stop, .nothing))
        case .replayed(let kept):
            retained[seq] = bytes.count
            let stop = CancelSignal()
            listens[request.id] = ListenStream(line: seq, interest: interest, stop: stop)
            guard kept == note else {
                endStream(request.id)
                return
            }
            work.yield(.listen(request.id, interest, stop, .restored(uris: Self.uris(of: interest), lists: interest.lists)))
        }
    }

    /// Legacy `resources/subscribe`: retained while subscribed, answered at once.
    private func subscribe(_ request: IncomingRequest, seq: LineSequence, bytes: [UInt8], origin: LineOrigin) {
        guard let uri = try? request.params?["uri"]?.string(), var session = legacy else {
            acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidParams, message: "resources/subscribe needs a uri."))
            return
        }
        switch origin {
        case .live:
            guard session.subscriptions[uri] != nil || session.subscriptions.count < limits.legacySubscriptions else {
                acknowledgeAndRefuse(request, seq, MCPFault(code: .invalidParams, message: "Too many subscriptions in this session."))
                return
            }
            guard retain(seq, bytes: bytes, note: nil) else {
                respondNow(request.id, Self.retainedBoundFault)
                return
            }
            if let previous = session.subscriptions[uri] {
                release(previous)
            }
            session.subscriptions[uri] = seq
            legacy = session
            answer(Wire.result(id: request.id, JSONObject()), id: request.id, settling: nil)
        case .replayed:
            retained[seq] = bytes.count
            session.subscriptions[uri] = seq
            legacy = session
            notify("notifications/resources/updated", ["uri": .string(handler.canonicalURI(uri))])
        }
    }

    /// Legacy `resources/unsubscribe`: releases the subscription's retained line.
    private func unsubscribe(_ request: IncomingRequest, seq: LineSequence) {
        outbound.yield(.frame(.received(seq: seq)))
        if let uri = try? request.params?["uri"]?.string(), var session = legacy, let line = session.subscriptions.removeValue(forKey: uri) {
            release(line)
            legacy = session
        }
        answer(Wire.result(id: request.id, JSONObject()), id: request.id, settling: nil)
    }

    /// Asks the bridge to keep a line, within the retained bounds; `false` when the line would pass them.
    private func retain(_ seq: LineSequence, bytes: [UInt8], note: RelayNote?) -> Bool {
        let total = retained.values.reduce(0, +)
        guard retained.count < limits.retainedLines, total + bytes.count <= limits.retainedBytes else {
            outbound.yield(.frame(.received(seq: seq)))
            return false
        }
        retained[seq] = bytes.count
        outbound.yield(.frame(.retain(seq: seq, bytes: Data(bytes), note: note)))
        return true
    }

    /// Stops keeping a retained line.
    private func release(_ seq: LineSequence) {
        guard retained.removeValue(forKey: seq) != nil else {
            return
        }
        outbound.yield(.frame(.release(seq: seq)))
    }

    /// The refusal of a line that would pass the retained bounds.
    private static let retainedBoundFault = MCPFault(
        code: .busy, message: "Too many open subscriptions on this connection.", data: ["retry_after_seconds": 1])

    /// The honoured subset of a listen request's filter: the list changes Fabric announces that it asked for, and its
    /// own first `limit` URIs.
    private static func honoured(_ filter: JSONView?, limit: Int) -> ChangeInterest {
        var lists: Set<ListKind> = []
        if (try? filter?["toolsListChanged"]?.bool()) == true {
            lists.insert(.tools)
        }
        if (try? filter?["resourcesListChanged"]?.bool()) == true {
            lists.insert(.resources)
        }
        let uris = ((try? filter?["resourceSubscriptions"]?.elements()) ?? []).compactMap { try? $0.string() }
        return ChangeInterest(lists: lists, resources: .only(Array(uris.prefix(limit))))
    }

    /// The URIs of an interest.
    static func uris(of interest: ChangeInterest) -> [String] {
        switch interest.resources {
        case .only(let uris): uris
        case .every: []
        }
    }

    /// The acknowledged filter as JSON.
    private static func filterJSON(_ interest: ChangeInterest) -> JSONValue {
        var object: JSONObject = [:]
        if interest.lists.contains(.tools) {
            object["toolsListChanged"] = true
        }
        if interest.lists.contains(.resources) {
            object["resourcesListChanged"] = true
        }
        let uris = uris(of: interest)
        if !uris.isEmpty {
            object["resourceSubscriptions"] = .array(uris.map { .string($0) })
        }
        return .object(object)
    }

    /// The note kept with a retained listen request: the number of URIs acknowledged, two bytes big-endian.
    private static func note(count: Int) -> RelayNote? {
        try? RelayNote(bytes: Data([UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)]))
    }
}
