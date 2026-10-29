import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

@testable import FabricTestHarness

/// Tests of the harness's own plumbing: line buffering, polling, template sharing and configuration.
@Suite(.scratchDirectory) struct HarnessSupportTests {
    /// Bytes may arrive split anywhere; only complete lines become visible, in order.
    @Test func lineBufferExposesOnlyCompleteLinesInOrder() {
        // Arrange
        let buffer = LineBuffer()

        // Act
        buffer.append(Data("one\ntw".utf8))
        let afterFirstChunk = buffer.lines
        buffer.append(Data("o\nthree\npart".utf8))
        let afterSecondChunk = buffer.lines
        buffer.append(Data("ial\n".utf8))

        // Assert
        #expect(afterFirstChunk == ["one"])
        #expect(afterSecondChunk == ["one", "two", "three"])
        #expect(buffer.lines == ["one", "two", "three", "partial"])
        #expect(buffer.lines(from: 2) == ["three", "partial"])
    }

    /// `eventuallyFinds` returns the first value the poll produces and keeps polling until then, pausing one interval
    /// between polls. The polls run on a stepped clock, so the third poll comes after exactly two intervals however
    /// late a loaded machine wakes the task (on the continuous clock this test once timed out after 12 s under load).
    @Test func eventuallyFindsReturnsTheValueOnceItAppears() async throws {
        // Arrange
        let attempts = Mutex(0)
        let clock = SteppedClock()

        // Act
        let value: Int = try await eventuallyFinds(
            "the third attempt", timeout: .milliseconds(50), interval: .milliseconds(1), clock: clock
        ) {
            let attempt = attempts.withLock { count in
                count += 1
                return count
            }
            return attempt == 3 ? attempt * 10 : nil
        }

        // Assert
        #expect(value == 30)
        #expect(attempts.withLock { $0 } == 3)
        #expect(clock.slept == .milliseconds(2))
    }

    /// A condition that never holds fails with the name of what was awaited, after one poll at the start, one after
    /// each interval and the last at the deadline: eleven polls for a 50 ms timeout polled every 5 ms.
    @Test func eventuallyFailsWithTheNameOfTheConditionOnTimeout() async {
        // Arrange
        let polls = Mutex(0)
        let clock = SteppedClock()
        let condition: () async throws -> Bool = {
            polls.withLock { $0 += 1 }
            return false
        }

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            try await eventually(
                "the impossible", timeout: .milliseconds(50), interval: .milliseconds(5), clock: clock, condition)
        }

        // Assert
        #expect(failure == .timedOut(what: "the impossible"))
        #expect(polls.withLock { $0 } == 11)
        #expect(clock.slept == .milliseconds(50))
    }

    /// A body that ignores cancellation (an engine `outcome()` whose intent never settles) cannot hold a bounded wait
    /// past its deadline: the wait fails naming what it waited for while the body is still blocked. The deadline
    /// passes on a stepped clock at once; the body is let go only after the test or, should the wait await the body
    /// as a task group does, after the 30 s hang guard, which then fails the test instead of hanging the run.
    @Test func withinDeadlineFailsAtTheDeadlineWhileItsBodyIgnoresCancellation() async {
        // Arrange
        let body = StuckBody()
        let hangGuard = body.letGo(after: .seconds(30))

        // Act
        let failure = await #expect(throws: HarnessFailure.self) {
            try await withinDeadline("the stuck outcome", timeout: .milliseconds(50), clock: SteppedClock()) {
                await body.wait()
            }
        }
        let bodyEndedFirst = body.ended.isRaised
        hangGuard.cancel()
        body.letGo()

        // Assert
        #expect(failure == .timedOut(what: "the stuck outcome"))
        #expect(!bodyEndedFirst)
    }

    /// Cancelling the waiting task ends a bounded wait at once, marked as cancelled, even though its body ignores
    /// cancellation and its deadline is an hour away; the hang guard turns a wait that awaits the body into a failure.
    @Test func withinDeadlineEndsOnCancellationWhileItsBodyIgnoresIt() async {
        // Arrange
        let body = StuckBody()
        let hangGuard = body.letGo(after: .seconds(30))
        let waiting = Task {
            try await withinDeadline("the cancelled outcome", timeout: .seconds(3600)) { await body.wait() }
        }

        // Act
        waiting.cancel()
        let failure = await #expect(throws: HarnessFailure.self) { try await waiting.value }
        let bodyEndedFirst = body.ended.isRaised
        hangGuard.cancel()
        body.letGo()

        // Assert
        #expect(failure == .timedOut(what: "the cancelled outcome (cancelled)"))
        #expect(!bodyEndedFirst)
    }

    /// A body that ends before the deadline gives the wait its value.
    @Test func withinDeadlineReturnsTheValueOfABodyThatEnds() async throws {
        // Arrange
        let body: @Sendable () async -> Int = { 42 }

        // Act
        let value = try await withinDeadline("the answer", timeout: .seconds(3600), body)

        // Assert
        #expect(value == 42)
    }

    /// Callers that ask for the same template while it is being built share one build.
    @Test func concurrentTemplateRequestsShareOneBuild() async throws {
        // Arrange
        let store = TemplateStore()
        let builds = Mutex(0)
        let folder = try TestScratch.newFolder(named: "template-under-test")

        // Act
        let results = await withTaskGroup(of: URL?.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try? await store.template(key: "shared") { () async throws(HarnessFailure) -> URL in
                        builds.withLock { $0 += 1 }
                        try? await Task.sleep(for: .milliseconds(100))
                        return folder
                    }
                }
            }
            return await group.reduce(into: [URL?]()) { $0.append($1) }
        }

        // Assert
        #expect(results.count == 5)
        #expect(results.allSatisfy { $0 == folder })
        #expect(builds.withLock { $0 } == 1)
    }

    /// A failed build is forgotten, so the next caller builds again instead of inheriting the failure.
    @Test func failedTemplateBuildIsRetriedByTheNextCaller() async throws {
        // Arrange
        let store = TemplateStore()
        let folder = try TestScratch.newFolder(named: "template-retried")

        // Act
        let first = await #expect(throws: HarnessFailure.self) { try await store.template(key: "flaky") { () async throws(HarnessFailure) -> URL in throw .timedOut(what: "the first build") } }
        let second = try await store.template(key: "flaky") { () async throws(HarnessFailure) -> URL in folder }

        // Assert
        #expect(first == .timedOut(what: "the first build"))
        #expect(second == folder)
    }

    /// Base configuration carries the keys that keep instances fast, and a variant adds only its own keys.
    @Test func configurationRendersBaseKeysAndVariantKeys() throws {
        // Arrange
        let variant = InstanceVariant(
            tokens: .shortLived(access: .seconds(5), refresh: .seconds(60), grace: .seconds(0), expiredRefresh: .hardLogout),
            media: .uploadLimit(bytes: 10 * 1024 * 1024), bundling: .editsAndReferences, guests: .allowed)
        let directory = try TestScratch.newFolder(named: "instance")
        let configuration = TuwunelConfiguration(configuration: variant.configuration, directory: directory, port: nil, registrationToken: "secret")

        // Act
        let text = try configuration.rendered()
        let lines = text.split(separator: "\n").map(String.init)

        // Assert
        #expect(lines.first == "[global]")
        #expect(lines.contains("server_name = \"fabric.test\""))
        #expect(lines.contains("port = 0"))
        #expect(lines.contains("client_sync_timeout_min = 0"))
        #expect(lines.contains("allow_legacy_media = false"))
        #expect(lines.contains("access_token_ttl = 5"))
        #expect(lines.contains("refresh_token_ttl = 60"))
        #expect(lines.contains("refresh_token_reuse_grace = 1"))
        #expect(lines.contains("refresh_token_hard_logout = true"))
        #expect(lines.contains("max_request_size = 10485760"))
        #expect(lines.contains("bundle_edit_relations = true"))
        #expect(lines.contains("allow_guest_registration = true"))
        #expect(lines.contains { $0.hasPrefix("oidc_native_auth") } == false)
    }

    /// Native OAuth must know its URL, so it is refused without a reserved port and written with one.
    @Test func nativeOAuthNeedsAReservedPortAndWritesItsWellKnownTable() throws {
        // Arrange
        let variant = InstanceVariant(listening: .reserved, oauth: .native)
        let directory = try TestScratch.newFolder(named: "instance")
        let withoutPort = TuwunelConfiguration(configuration: variant.configuration, directory: directory, port: nil, registrationToken: "t")
        let withPort = TuwunelConfiguration(configuration: variant.configuration, directory: directory, port: 40123, registrationToken: "t")

        // Act
        let refusal = #expect(throws: HarnessFailure.self) { try withoutPort.rendered() }
        let lines = try withPort.rendered().split(separator: "\n").map(String.init)

        // Assert
        #expect(refusal == .invalidVariant(reason: "native OAuth needs its URL before start; use Listening.reserved"))
        #expect(lines.contains("oidc_native_auth = true"))
        #expect(lines.contains("port = 40123"))
        #expect(lines.suffix(2) == ["[global.well_known]", "client = \"http://127.0.0.1:40123\""])
    }

    /// A legacy SSO variant is refused until its client is registered with the upstream, and then names the
    /// registered client, the upstream issuer and the relay's callback in an identity-provider table whose brand
    /// reads the identity from the ID token.
    @Test func legacySSONeedsItsRegisteredClientAndWritesTheProviderTable() throws {
        // Arrange
        let issuer = try #require(URL(string: "http://127.0.0.1:40200"))
        let callback = try #require(URL(string: "http://127.0.0.1:40300/_fabric/sso/callback"))
        let variant = InstanceVariant(sso: .upstream(issuer: issuer))
        let directory = try TestScratch.newFolder(named: "instance")
        let unregistered = TuwunelConfiguration(configuration: variant.configuration, directory: directory, port: nil, registrationToken: "t")
        let registered = TuwunelConfiguration(
            configuration: variant.configuration, directory: directory, port: nil, registrationToken: "t",
            identityProvider: IdentityProviderSettings(issuer: issuer, clientID: "client-1", callback: callback))

        // Act
        let refusal = #expect(throws: HarnessFailure.self) { try unregistered.rendered() }
        let lines = try registered.rendered().split(separator: "\n").map(String.init)

        // Assert
        #expect(refusal == .invalidVariant(reason: "legacy SSO needs its client registered with the upstream before start"))
        #expect(lines.suffix(7) == [
            "[[global.identity_provider]]", "brand = \"appleoidc\"", "name = \"tuwunel\"", "client_id = \"client-1\"",
            "client_secret = \"fabric-test-upstream-secret\"", "issuer_url = \"http://127.0.0.1:40200\"",
            "callback_url = \"http://127.0.0.1:40300/_fabric/sso/callback\"",
        ])
    }

    /// A registered bridge adds `appservice_dir` and its registration YAML in that folder, every string quoted and
    /// with empty namespaces; a plain variant writes neither.
    @Test func appserviceVariantWritesItsRegistrationIntoTheAppserviceFolder() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "instance")
        let registration = AppserviceRegistration(id: "fixture", url: try #require(URL(string: "http://127.0.0.1:40999")), protocols: ["irc", "slack"])
        let bridged = TuwunelConfiguration(configuration: ServerConfiguration(appservice: .registered(registration)), directory: directory, port: nil, registrationToken: "t")
        let plain = TuwunelConfiguration(configuration: ServerConfiguration(), directory: directory, port: nil, registrationToken: "t")

        // Act
        let lines = try bridged.rendered().split(separator: "\n").map(String.init)
        let plainLines = try plain.rendered().split(separator: "\n").map(String.init)

        // Assert
        #expect(lines.contains("appservice_dir = \"\(directory.appending(path: "appservices", directoryHint: .isDirectory).path(percentEncoded: false))\""))
        #expect(plainLines.contains { $0.hasPrefix("appservice_dir") } == false)
        #expect(plain.files.isEmpty)
        #expect(bridged.files.map(\.location) == [directory.appending(path: "appservices/fixture.yaml", directoryHint: .notDirectory)])
        #expect(
            bridged.files.map(\.text) == [
                """
                id: "fixture"
                url: "http://127.0.0.1:40999"
                as_token: "fabric-test-as-token"
                hs_token: "fabric-test-hs-token"
                sender_localpart: "fixturebridge"
                rate_limited: false
                protocols: ["irc", "slack"]
                namespaces:
                  users: []
                  aliases: []
                  rooms: []

                """
            ])
    }

    /// The listening line is found among the other log lines and only its port is taken.
    @Test func listeningPortIsReadFromTheLastListeningLineOnly() {
        // Arrange
        let log = """
            WARN config dump: address = ["127.0.0.1:0"]
            INFO tuwunel_router::serve: Listening on ["tcp:127.0.0.1:54235"]
            """

        // Act
        let port = TuwunelLauncher.listeningPort(in: log)
        let none = TuwunelLauncher.listeningPort(in: "WARN nothing yet 127.0.0.1:0")

        // Assert
        #expect(port == 54235)
        #expect(none == nil)
    }

    /// A forever-long duration saturates instead of trapping, and ordinary ones convert exactly.
    @Test func wholeMillisecondsSaturatesForDurationsBeyondTheRangeAndConvertsOthersExactly() {
        // Arrange
        let forever = Duration.seconds(Int64.max)
        let backwardsForever = Duration.seconds(Int64.min)
        let fits = Duration(secondsComponent: Int64.max / 1000, attosecondsComponent: 806_000_000_000_000_000)
        let overflowsOnTheFraction = Duration(
            secondsComponent: Int64.max / 1000, attosecondsComponent: 808_000_000_000_000_000)

        // Act
        let saturatedUp = forever.wholeMilliseconds
        let saturatedDown = backwardsForever.wholeMilliseconds
        let exactAtTheEdge = fits.wholeMilliseconds
        let saturatedOnTheFraction = overflowsOnTheFraction.wholeMilliseconds

        // Assert
        #expect(saturatedUp == Int.max)
        #expect(saturatedDown == Int.min)
        #expect(exactAtTheEdge == Int.max - 1)
        #expect(saturatedOnTheFraction == Int.max)
        #expect(Duration.milliseconds(1500).wholeMilliseconds == 1500)
        #expect(Duration.milliseconds(-2500).wholeMilliseconds == -2500)
    }

    /// Without a runner (`swift test` or Xcode directly) the run folder, and so every instance and peer folder the
    /// pool hands out, lies in this process's test scratch folder inside the checkout, which goes when the process
    /// exits; the runner's `FABRIC_RUN_DIR` still wins when it is set.
    @Test func runFolderWithoutARunnerLivesInTheProcessScratchFolder() async throws {
        // Arrange
        let runner = try TestScratch.newFolder(named: "runner-run")
        let unattended = HarnessPool(environment: HarnessEnvironment(variables: [:]))
        let underRunner = HarnessEnvironment(variables: ["FABRIC_RUN_DIR": runner.path(percentEncoded: false)])

        // Act
        let instance = try await unattended.allocateDirectory(suite: "scratch-run-folder")
        let processFolder = try TestScratch.processFolder()
        let runnerFolder = try underRunner.runDirectory()

        // Assert
        #expect(instance.path(percentEncoded: false).hasPrefix(processFolder.path(percentEncoded: false)))
        #expect(instance.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "harness")
        #expect(FileManager.default.fileExists(atPath: instance.path(percentEncoded: false)))
        #expect(runnerFolder.standardizedFileURL == runner.standardizedFileURL)
    }
}
