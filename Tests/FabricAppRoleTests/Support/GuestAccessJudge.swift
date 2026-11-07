import FabricAPI
import FabricTestServer
import Foundation

/// One request as a guest's judge reads it: its method, its path as on the wire and its query.
struct JudgedRequest: Sendable, Equatable {
    /// The method.
    let method: HTTPMethod
    /// The path, percent-encoded as it went on the wire.
    let path: String
    /// The query items.
    let query: [QueryItem]

    /// `METHOD path`.
    var line: String {
        "\(method.rawValue) \(path)"
    }
}

/// Holds requests a guest's window sent against `guest_access.md` (ES 1.4.7, EI 1.36): a request is admitted when the
/// spec's own guest list (`GuestAccessOracle`, read from the spec checkout, never from Fabric's table) lists it for the
/// advertised version, or when every operation it fills needs no token (auth `none`, or an optional-token read), which
/// a guest's coordinator sends without the guest's token as for anyone not signed in.
enum GuestAccessJudge {
    /// The spec's guest list, read once per process.
    static let oracle: Result<GuestAccessOracle, GuestAccessJudgeError> = {
        do {
            return .success(try GuestAccessOracle(specRoot: try specRoot()))
        } catch {
            return .failure(.specUnreadable)
        }
    }()

    /// Each of `requests` neither listed for a server advertising `advertising` nor tokenless, as `METHOD path`.
    static func unlisted(_ requests: [JudgedRequest], advertising: SpecVersion) throws -> [String] {
        let oracle = try oracle.get()
        return requests.filter { !oracle.allows($0.method, $0.path, query: $0.query, advertising: advertising) && !isTokenless($0) }.map(\.line)
    }

    /// Whether every spec operation `request` fills needs no token: auth `none`, or an optional-token read.
    static func isTokenless(_ request: JudgedRequest) -> Bool {
        let matching = EndpointCatalog.specEndpoints.filter { endpoint in
            endpoint.method == request.method && fills(template: endpoint.base.prefix + endpoint.pathTemplate, path: request.path)
        }
        return !matching.isEmpty && matching.allSatisfy { $0.auth == .none || ($0.auth == .optionalToken && $0.effect == .read) }
    }

    /// Whether `path` fills `template`, each `{parameter}` one non-empty segment.
    private static func fills(template: String, path: String) -> Bool {
        let wanted = template.split(separator: "/", omittingEmptySubsequences: false)
        let given = path.split(separator: "/", omittingEmptySubsequences: false)
        guard wanted.count == given.count else {
            return false
        }
        return zip(wanted, given).allSatisfy { part, segment in
            part.hasPrefix("{") && part.hasSuffix("}") ? !segment.isEmpty : part == segment
        }
    }

    /// `.tools/matrix-spec` of this checkout, or of the main checkout when the tests run from a git worktree
    /// (`<main>/.claude/worktrees/<name>`), since `.tools` is git-ignored.
    private static func specRoot() throws(GuestAccessJudgeError) -> URL {
        let repository = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let own = repository.appending(path: ".tools/matrix-spec", directoryHint: .isDirectory)
        let main = repository.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".tools/matrix-spec", directoryHint: .isDirectory)
        guard let found = [own, main].first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) else {
            throw .specUnreadable
        }
        return found
    }
}

/// Why a guest's judge could not judge.
enum GuestAccessJudgeError: Error, Equatable {
    /// The spec checkout's guest list could not be read.
    case specUnreadable
}
