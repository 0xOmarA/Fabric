import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

@testable import FabricTestHarness

/// Tests of the harness's own plumbing: line buffering, template sharing and configuration.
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

    /// Callers that ask for the same template while it is being built share one build: the first caller builds and
    /// is held at a gate inside its build, and the other four park at the store's `harness.template` wait instead of
    /// building, so once the five callers are quiescent the gate holds one builder and the clock's report lists four
    /// template waits. Opening the gate gives all five the one folder. Nothing waits on a timer: the callers run as
    /// tracked tasks of a manual clock that nothing advances.
    @Test func concurrentTemplateRequestsShareOneBuild() async throws {
        // Arrange
        let store = TemplateStore()
        let builds = Mutex(0)
        let gate = ClockFreeLatch()
        let time = ManualTimeSource()
        let folder = try TestScratch.newFolder(named: "template-under-test")

        // Act
        let (held, waiting, buildsWhileHeld, results) = await withTrackedTaskGroup(in: time.activity, of: URL?.self) { group in
            for caller in 0..<5 {
                group.addTask("harness.template.caller.\(caller)") {
                    try? await store.template(key: "shared") { () async throws(HarnessFailure) -> URL in
                        builds.withLock { $0 += 1 }
                        await gate.pass()
                        return folder
                    }
                }
            }
            _ = await time.activity.quiescent(waitingOnlyOn: ["harness.template"])
            let held = gate.heldCount
            let waiting = time.report.external.filter { $0 == "harness.template" }.count
            let buildsWhileHeld = builds.withLock { $0 }
            gate.open()
            var results: [URL?] = []
            while let result = await group.next() {
                results.append(result)
            }
            return (held, waiting, buildsWhileHeld, results)
        }

        // Assert
        #expect(held == 1)
        #expect(waiting == 4)
        #expect(buildsWhileHeld == 1)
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
        #expect(refusal == .invalidVariant(reason: "tuwunel's OAuth server needs its URL before start; use Listening.reserved"))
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
