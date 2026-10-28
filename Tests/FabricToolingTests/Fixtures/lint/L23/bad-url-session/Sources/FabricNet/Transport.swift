import Foundation

/// Sends requests.
final class Transport: NSObject, URLSessionTaskDelegate {
    /// Starts a request whose answer comes on a delegate queue.
    func start(_ session: URLSession, _ request: URLRequest) {
        session.dataTask(with: request).resume()
        session.downloadTask(with: request).resume()
        session.uploadTask(with: request, from: Data()).resume()
    }

    /// Reads a body.
    func read(_ session: URLSession, _ request: URLRequest) async throws -> Data {
        try await session.data(for: request).0
    }

    /// Hears the end of a task.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {}
}
