package import Foundation
internal import Synchronization

/// Ephemeral, credential-free transport for the update feed and its release assets. The caller defines the allowed URLs.
package struct UpdateHTTP: Sendable {
    private let configure: @Sendable () -> URLSessionConfiguration

    package init(configure: @escaping @Sendable () -> URLSessionConfiguration = { UpdateHTTP.ephemeral() }) {
        self.configure = configure
    }

    package static func ephemeral() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 60
        return config
    }

    package func data(_ request: URLRequest, limit: Int) async throws -> (HTTPURLResponse, Data) {
        let response = Mutex<HTTPURLResponse?>(nil)
        let data = Mutex(Data())
        try await stream(request, unmeteredOnly: false, timeout: 60, redirect: { _ in false }, head: { head in
            guard head.expectedContentLength <= limit else { throw UpdateHTTPError.bodyTooLarge }
            response.withLock { $0 = head }
        }, bytes: { chunk in
            try data.withLock { data in
                guard chunk.count <= limit - data.count else { throw UpdateHTTPError.bodyTooLarge }
                data.append(chunk)
            }
        })
        guard let head = response.withLock({ $0 }) else { throw UpdateHTTPError.responseMissing }
        return (head, data.withLock { $0 })
    }

    package func stream(
        _ request: URLRequest, unmeteredOnly: Bool, timeout: TimeInterval,
        redirect: @escaping @Sendable (URL) -> Bool,
        head: @escaping @Sendable (HTTPURLResponse) throws -> Void,
        bytes: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let transfer = UpdateHTTPTransfer(redirect: redirect, head: head, bytes: bytes)
        let config = configure()
        config.allowsConstrainedNetworkAccess = !unmeteredOnly
        config.allowsExpensiveNetworkAccess = !unmeteredOnly
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config, delegate: transfer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard transfer.begin(continuation) else { return }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

package enum UpdateHTTPError: Error {
    case bodyTooLarge
    case responseMissing
    case redirectRejected
}

private final class UpdateHTTPTransfer: NSObject, URLSessionDataDelegate {
    private struct State {
        var continuation: CheckedContinuation<Void, any Error>?
        var result: Result<Void, any Error>?
        var failure: (any Error)?
    }

    private let state = Mutex(State())
    private let redirect: @Sendable (URL) -> Bool
    private let head: @Sendable (HTTPURLResponse) throws -> Void
    private let bytes: @Sendable (Data) throws -> Void

    init(redirect: @escaping @Sendable (URL) -> Bool, head: @escaping @Sendable (HTTPURLResponse) throws -> Void,
         bytes: @escaping @Sendable (Data) throws -> Void) {
        self.redirect = redirect
        self.head = head
        self.bytes = bytes
    }

    func begin(_ continuation: CheckedContinuation<Void, any Error>) -> Bool {
        state.withLock { state in
            if let result = state.result {
                continuation.resume(with: result)
                return false
            }
            state.continuation = continuation
            return true
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url, redirect(url), request.httpMethod == "GET" else {
            state.withLock { $0.failure = UpdateHTTPError.redirectRejected }
            completionHandler(nil)
            return
        }
        var redirected = request
        redirected.setValue(nil, forHTTPHeaderField: "Authorization")
        redirected.setValue(nil, forHTTPHeaderField: "Cookie")
        completionHandler(redirected)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            if let failure = state.withLock({ $0.failure }) { throw failure }
            guard let http = response as? HTTPURLResponse else { throw UpdateHTTPError.responseMissing }
            try head(http)
            completionHandler(.allow)
        } catch {
            state.withLock { $0.failure = error }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        do {
            if state.withLock({ $0.failure != nil }) { return }
            try bytes(data)
        } catch {
            state.withLock { $0.failure = error }
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        state.withLock { state in
            let result = (state.failure ?? error).map { Result<Void, any Error>.failure($0) } ?? .success(())
            state.result = result
            state.continuation?.resume(with: result)
            state.continuation = nil
        }
    }
}
