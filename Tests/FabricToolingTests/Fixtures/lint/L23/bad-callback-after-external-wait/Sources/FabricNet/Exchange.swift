import Foundation

/// Sends one request; the second task starts after the external wait ended, so it is untracked.
func exchange(_ session: URLSession, _ request: URLRequest) async -> Data? {
    let data: Data? = await ExternalWait.wait(on: "net.exchange") { resumer in
        session.dataTask(with: request) { data, _, _ in _ = resumer.resume(returning: data) }.resume()
    }
    session.dataTask(with: request).resume()
    return data
}
