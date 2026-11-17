package import FabricAPI
internal import FabricCore

/// Discovery (EI 1.9, ES 1.4.3): runs FabricAPI's pure `DiscoveryMachine` against the coordinator.
extension SignInFlows {
    /// Resolves what the user typed to a homeserver profile, or to the specific problem (A9).
    ///
    /// `.well-known` is asked of the server name's hostname; its absence (404, or no HTTP answer) is not an error,
    /// while another non-200 answer ends in the machine's prompt; `/versions` follows; `/auth_metadata` and
    /// `/login` are probed in parallel. Every request uses `TimeoutProfile.discovery` (30 s) through the coordinator
    /// and fails at once offline; cancelling the calling task ends discovery with `.failed(.cancelled)`. Only the
    /// hosts the machine names (the user's server, the base URL it declares and the identity server it declares) are
    /// contacted, each anonymously; the identity server's status check goes in an identity server's scope, so it never
    /// reaches the homeserver (ES 1.2.8).
    package func discover(_ input: DiscoveryInput) async -> DiscoveryOutcome {
        var machine = DiscoveryMachine(input: input)
        let first = machine.start()
        let outcome = await follow(first, machine: &machine)
        if case .ready(let profile) = outcome {
            advertised[profile.baseURL] = profile.versions
        }
        return outcome
    }

    /// Makes the requests `step` names, in parallel, feeding each answer to `machine` as it arrives.
    private func follow(_ step: DiscoveryStep, machine: inout DiscoveryMachine) async -> DiscoveryOutcome {
        switch step {
        case .finished(let outcome):
            return outcome
        case .waiting:
            let cancelled = machine.cancel()
            return await follow(cancelled, machine: &machine)
        case .send(let requests):
            let next = await withTrackedTaskGroup(in: activity, of: DiscoveryAnswer.self) { group -> DiscoveryStep in
                for request in requests {
                    group.addTask("signIn.discovery") { await self.answer(request) }
                }
                var latest = DiscoveryStep.waiting
                while let answer = await group.next() {
                    switch latest {
                    case .finished: continue
                    case .send, .waiting: latest = machine.receive(answer.request, answer.result)
                    }
                }
                return latest
            }
            return await follow(next, machine: &machine)
        }
    }

    /// Sends one discovery request and decodes its answer for the machine.
    private func answer(_ request: DiscoveryRequest) async -> DiscoveryAnswer {
        let result: Result<DiscoveryResponse, NetworkFailure>
        do throws(NetworkFailure) {
            switch request {
            case .wellKnown(let base):
                result = .success(.wellKnown(try await read(GetWellknown(), at: base)))
            case .versions(let base):
                result = .success(.versions(try await read(GetVersions(), at: base)))
            case .authMetadata(let base):
                result = .success(.authMetadata(try await read(GetAuthMetadata(), at: base)))
            case .loginFlows(let base):
                result = .success(.loginFlows(try await read(GetLoginFlows(), at: base)))
            case .identityStatus(let server):
                let scope = IdentityServerScope(requester: .discovery, server: server, credential: .anonymous)
                _ = try await sender.read(IdentityPingV2(), scope: .identityServer(scope), options: readOptions())
                result = .success(.identityStatus)
            }
        } catch {
            result = .failure(error)
        }
        return DiscoveryAnswer(request: request, result: result)
    }

    /// Reads `endpoint` anonymously from `base`, feeding the answer's `Date` to the clock estimate.
    private func read<E: ReadEndpoint>(_ endpoint: E, at base: HomeserverURL) async throws(NetworkFailure) -> E.Response {
        let received = try await sender.read(endpoint, scope: .anonymous(base), options: readOptions())
        estimate.observe(received.serverDate)
        return received.value
    }
}

/// One discovery request with its answer.
private struct DiscoveryAnswer: Sendable {
    /// The request.
    let request: DiscoveryRequest
    /// The decoded answer or the classified failure.
    let result: Result<DiscoveryResponse, NetworkFailure>
}
