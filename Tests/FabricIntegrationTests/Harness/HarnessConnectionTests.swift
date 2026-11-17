import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricTestHarness

/// The harness's own HTTP client (`HarnessHTTP`) never sends a request on a connection the server may have closed.
/// tuwunel serves through hyper, which closes a kept-alive connection when no request arrives on it for 30 seconds
/// (its header-read timeout). A pooled connection the client takes at the moment the server closes it is lost under
/// the request, and the system's client does not send a `POST` again on another connection, so the request fails with
/// "The network connection was lost" (-1005). On 2026-11-15 two whole runs of the integration target each had about
/// twenty tests fail so, about 31 seconds into the run, all registering a user on one shared server. One client
/// registering again after 31 idle seconds does not meet it (the client sees the close first), so the stand-in below
/// closes a reused connection under every request instead. The harness opens a connection of its own for every
/// request.
@Suite(.scratchDirectory)
struct HarnessConnectionTests {
    /// A stand-in that drops, unanswered, every second request on one connection (`--drop-reused-connections`) loses
    /// the second `POST` a pooled client sends with -1005, which shows the stand-in is the fault; the harness's client
    /// registers three users through it one after the other, and the stand-in never had to drop a request of it.
    @Test func registrationsNeverMeetAConnectionTheServerClosed() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "dropping")
        let standIn = try StandInServer.write(
            named: "stand-in-tuwunel", in: folder, script: StandInServer.registeringDroppingReusedConnections())
        let running = try await StandInServer.launcher(executable: standIn).start(
            configuration: ServerConfiguration(), directory: folder.appending(path: "server"), registrationToken: "t")
        let pooled = URLSession(configuration: .ephemeral)
        let registration = RawUIARegistration(http: HarnessHTTP(baseURL: running.baseURL), registrationToken: "t")

        // Act
        let control = await Self.twoPosts(to: running.baseURL, on: pooled)
        pooled.invalidateAndCancel()
        var registered: [String] = []
        for name in ["alice", "bob", "carol"] {
            do {
                registered.append(try await registration.register(localpart: name, password: "pw").userID.rawValue)
            } catch {
                registered.append("\(error)")
            }
        }
        await TuwunelLauncher.terminate(running.process)
        let dropped = running.process.logTail(lines: 100).split(separator: "\n").filter { $0.hasPrefix("DROPPED ") }

        // Assert
        #expect(control == [.answered(401), .lost])
        #expect(registered == ["@alice:fabric.test", "@bob:fabric.test", "@carol:fabric.test"])
        #expect(dropped == ["DROPPED POST /_matrix/client/v3/register"])
    }

    /// A `GET` does go on a kept-alive connection, which is safe because the system's client sends it again on a new one
    /// when the server closed the kept one under it: through the same stand-in, three reads one after the other on one
    /// client are all answered, and the stand-in did drop at least one of them on a reused connection.
    @Test func aReadThatMeetsAConnectionTheServerClosedIsSentAgain() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "dropping-reads")
        let standIn = try StandInServer.write(
            named: "stand-in-tuwunel", in: folder, script: StandInServer.registeringDroppingReusedConnections())
        let running = try await StandInServer.launcher(executable: standIn).start(
            configuration: ServerConfiguration(), directory: folder.appending(path: "server"), registrationToken: "t")
        let http = HarnessHTTP(baseURL: running.baseURL, sessions: HarnessSessions(lifetime: .seconds(15), connectionsPerServer: 16) { .zero })

        // Act
        var statuses: [String] = []
        for _ in 0..<3 {
            do {
                let answer = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/versions"))
                statuses.append(String(answer.status))
            } catch {
                statuses.append("\(error)")
            }
        }
        await TuwunelLauncher.terminate(running.process)
        let dropped = running.process.logTail(lines: 100).split(separator: "\n").filter { $0.hasPrefix("DROPPED ") }

        // Assert
        #expect(statuses == ["200", "200", "200"])
        #expect(dropped.contains("DROPPED GET /_matrix/client/versions"), "\(dropped)")
    }

    /// What a `POST` to the registration endpoint met.
    enum PostOutcome: Equatable {
        /// An answer with this status.
        case answered(Int)
        /// "The network connection was lost" (-1005).
        case lost
        /// Any other failure, described.
        case failed(String)
    }

    /// Two empty `POST`s to the registration endpoint of `baseURL`, one after the other, on `session`.
    private static func twoPosts(to baseURL: URL, on session: URLSession) async -> [PostOutcome] {
        var outcomes: [PostOutcome] = []
        for _ in 0..<2 {
            var request = URLRequest(url: baseURL.appending(path: "/_matrix/client/v3/register"))
            request.httpMethod = "POST"
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                let (_, response) = try await session.data(for: request)
                outcomes.append(.answered((response as? HTTPURLResponse)?.statusCode ?? -1))
            } catch let error as URLError where error.code == .networkConnectionLost {
                outcomes.append(.lost)
            } catch {
                outcomes.append(.failed("\(error)"))
            }
        }
        return outcomes
    }
}
