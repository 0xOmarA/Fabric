import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSearch
import Synchronization
import Testing

/// The account runtime's server side of people search (DC 14.6, SEARCH-06): what it asks the coordinator for and how
/// it reads the answers. Behaviour against a real server is `ProfileIntegrationTests.profileBehavesAgainstTuwunel`.
struct ServerPeopleDirectoryTests {
    /// The account of the scenarios.
    private static let account = try! AccountKey("00112233445566778899aabbccddeeff")
    /// The account's user.
    private static let me = try! UserId("@me:home.test")

    /// A remote user's profile is read through the negative cache under that user's key, names the user's server for
    /// the breakers, fails at once while offline, and its display name is the result; a user of the homeserver depends
    /// on the homeserver only.
    @Test func profileLookupUsesTheNegativeCacheAndTheUsersServer() async throws {
        // Arrange
        let remote = try UserId("@gina:remote.test")
        let local = try UserId("@hal:home.test")
        let sender = RecordingSender(answer: .body(#"{"displayname":"Gina"}"#))
        let directory = ServerPeopleDirectory(account: Self.account, user: Self.me, sender: sender)

        // Act
        let found = await directory.profile(of: remote)
        _ = await directory.profile(of: local)

        // Assert
        let reads = sender.reads
        #expect(found == .found(UserText("Gina")))
        #expect(reads.map(\.target) == ["/_matrix/client/v3/profile/%40gina%3Aremote.test", "/_matrix/client/v3/profile/%40hal%3Ahome.test"])
        #expect(reads.map(\.options.negativeCaching) == [.key(.profile(remote)), .key(.profile(local))])
        #expect(reads.map(\.options.base.dependency) == [.remoteServer(remote.server), .homeserverOnly])
        #expect(reads.map(\.options.base.whenOffline) == [.failImmediately, .failImmediately])
        #expect(reads.map(\.scope) == [.account(Self.account), .account(Self.account)])
    }

    /// The profile's photo comes from the same answer as its name, so a person page names and pictures the person from
    /// one profile; a failed lookup and a profile without `avatar_url` have none.
    @Test func profilePhotoComesWithTheName() async throws {
        // Arrange
        let user = try UserId("@gina:remote.test")
        let photo = "mxc://remote.test/gina"
        let named = RecordingSender(answer: .body(#"{"displayname":"Gina","avatar_url":"\#(photo)"}"#))
        let bare = RecordingSender(answer: .body(#"{"displayname":"Gina"}"#))
        let failing = RecordingSender(answer: .failure(.rejected(.notFound, status: 404)))

        // Act
        let found = await ServerPeopleDirectory(account: Self.account, user: Self.me, sender: named).profileWithPhoto(of: user)
        let withoutPhoto = await ServerPeopleDirectory(account: Self.account, user: Self.me, sender: bare).profileWithPhoto(of: user)
        let notFound = await ServerPeopleDirectory(account: Self.account, user: Self.me, sender: failing).profileWithPhoto(of: user)

        // Assert
        #expect(found == ServerProfile(lookup: .found(UserText("Gina")), photo: try MxcUri(photo)))
        #expect(withoutPhoto == ServerProfile(lookup: .found(UserText("Gina")), photo: nil))
        #expect(notFound == ServerProfile(lookup: .notFound, photo: nil))
        #expect(named.reads.count == 1)
    }

    /// Only `M_NOT_FOUND` means the user does not exist; another refusal, a server failure and a cancellation are
    /// failed or cancelled lookups, and a profile without a display name is found without one.
    @Test func onlyNotFoundMeansNoSuchUser() async throws {
        // Arrange
        let user = try UserId("@ida:remote.test")
        let answers: [RecordingSender.Answer] = [
            .failure(.rejected(.notFound, status: 404)), .failure(.rejected(.forbidden, status: 403)), .failure(.serverUnavailable(status: 502)),
            .failure(.cancelled), .body("{}"),
        ]

        // Act
        var lookups: [ProfileLookup] = []
        for answer in answers {
            lookups.append(await ServerPeopleDirectory(account: Self.account, user: Self.me, sender: RecordingSender(answer: answer)).profile(of: user))
        }

        // Assert
        #expect(lookups == [.notFound, .failed(.permanent), .failed(.serverTransient), .cancelled, .found(nil)])
    }

    /// A directory search posts the typed term and the limit, keeps the server's order and display names, and a
    /// failed or cancelled search is typed for the people search to report once.
    @Test func directorySearchPostsTheTermAndReadsThePeople() async throws {
        // Arrange
        let sender = RecordingSender(
            answer: .body(#"{"limited":false,"results":[{"user_id":"@jo:remote.test","display_name":"Jo"},{"user_id":"@kim:home.test"}]}"#))
        let directory = ServerPeopleDirectory(account: Self.account, user: Self.me, sender: sender)
        let failing = ServerPeopleDirectory(account: Self.account, user: Self.me, sender: RecordingSender(answer: .failure(.serverUnavailable(status: 503))))
        let cancelled = ServerPeopleDirectory(account: Self.account, user: Self.me, sender: RecordingSender(answer: .failure(.cancelled)))

        // Act
        let people = try await directory.searchDirectory(UserText("jo k"), limit: 20)
        let failure = await Self.failure { () async throws(PeopleDirectoryFailure) in _ = try await failing.searchDirectory(UserText("jo"), limit: 20) }
        let cancellation = await Self.failure { () async throws(PeopleDirectoryFailure) in _ = try await cancelled.searchDirectory(UserText("jo"), limit: 20) }

        // Assert
        let read = try #require(sender.reads.first)
        #expect(people == [DirectoryPerson(user: try UserId("@jo:remote.test"), displayName: UserText("Jo")), DirectoryPerson(user: try UserId("@kim:home.test"), displayName: nil)])
        #expect(read.target == "/_matrix/client/v3/user_directory/search")
        #expect(read.body == #"{"search_term":"jo k","limit":20}"#)
        #expect(read.options.negativeCaching == .off)
        #expect(read.options.base.whenOffline == .failImmediately)
        #expect(failure == .failed(.serverTransient))
        #expect(cancellation == .cancelled)
    }

    /// The failure `operation` ends with, `nil` when it succeeds.
    private static func failure(_ operation: () async throws(PeopleDirectoryFailure) -> Void) async -> PeopleDirectoryFailure? {
        do {
            try await operation()
            return nil
        } catch {
            return error
        }
    }
}

/// A coordinator stand-in that records every read with its options and answers all of them alike.
private final class RecordingSender: RequestSender {
    /// How every request is answered.
    enum Answer: Sendable {
        /// A 200 with this JSON body.
        case body(String)
        /// This failure.
        case failure(NetworkFailure)
    }

    /// One recorded read.
    struct Read: Sendable {
        /// The path with its query.
        let target: String
        /// The JSON body, empty without one.
        let body: String
        /// The scope.
        let scope: RequestScope
        /// The options.
        let options: ReadOptions
    }

    /// The answer.
    private let answer: Answer
    /// The reads so far.
    private let recorded = Mutex<[Read]>([])

    /// A sender answering `answer`.
    init(answer: Answer) {
        self.answer = answer
    }

    /// The reads so far, in order.
    var reads: [Read] {
        recorded.withLock { $0 }
    }

    /// Sends are not expected: answered like reads, without options.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try perform(endpoint, scope: scope, options: ReadOptions(base: options))
    }

    /// Records the read and answers it.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try perform(endpoint, scope: scope, options: options)
    }

    /// Records the request and answers it.
    private func perform<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) throws(NetworkFailure) -> Received<E.Response> {
        let body: String =
            switch endpoint.body {
            case .json(let json): String(decoding: json.bytes, as: UTF8.self)
            case .none, .file, .form: ""
            }
        recorded.withLock { $0.append(Read(target: endpoint.target, body: body, scope: scope, options: options)) }
        switch answer {
        case .failure(let failure):
            throw failure
        case .body(let text):
            do throws(ResponseDecodingError) {
                let value = try E.decode(HTTPResponse(status: 200, body: .memory(Array(text.utf8))))
                return Received(value: value, receivedAt: .now, serverDate: .unknown(.notReportedByServer), trace: RequestTrace(id: options.base.trace, attempt: 1))
            } catch {
                throw .protocolViolation(error)
            }
        }
    }
}
