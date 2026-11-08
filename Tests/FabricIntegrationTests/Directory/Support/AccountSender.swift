import FabricAPI
import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A request sender that signs every request as one test account (or sends it unsigned), straight to the
/// homeserver without a coordinator: the readers of the directory are judged by a real tuwunel as any user, not
/// only as the account whose store a test owns. Failures keep the shape the coordinator gives them: a refusal is
/// `rejected` with its Matrix code and status, an answer without a Matrix body is `serverUnavailable`.
struct AccountSender: RequestSender {
    /// The executor the requests go through.
    let executor: EndpointExecutor
    /// The account that signs the requests, `nil` for none.
    let account: TestAccount?

    /// A sender for `account` against `instance`.
    init(instance: TuwunelInstance, account: TestAccount?) throws {
        executor = try EndpointExecutor(instance: instance)
        self.account = account
    }

    /// A sender for `account` straight at a scenario's server.
    init(server: ScenarioServer, account: TestAccount?) throws {
        executor = try EndpointExecutor(server: server)
        self.account = account
    }

    /// A sender for `account` against the homeserver at `base` (a fault proxy in front of an instance).
    init(base: URL, account: TestAccount?) throws {
        executor = try EndpointExecutor(base: base)
        self.account = account
    }

    /// Sends one request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await perform(endpoint, trace: options.trace)
    }

    /// Sends one read.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await perform(endpoint, trace: options.base.trace)
    }

    /// The request and its answer as the coordinator would report them.
    private func perform<E: Endpoint>(_ endpoint: E, trace: TraceID) async throws(NetworkFailure) -> Received<E.Response> {
        let exchange: Exchange<E>
        do {
            exchange = try await executor.send(endpoint, as: account)
        } catch {
            throw .connectivity(.refused)
        }
        let status = exchange.response.status
        guard (200..<300).contains(status) else {
            guard let body = try? exchange.errorBody() else {
                throw .serverUnavailable(status: status)
            }
            throw .rejected(body.kind, status: status)
        }
        let value: E.Response
        do throws(ResponseDecodingError) {
            value = try E.decode(exchange.response)
        } catch {
            throw .protocolViolation(error)
        }
        return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: trace, attempt: 1))
    }
}
