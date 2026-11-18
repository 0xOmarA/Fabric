import FabricAPI
import FabricCore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

@testable import FabricAccount

/// The device an attempt asks for (lead's order sign-in-finish-is-single-use): chosen before the attempt's first request
/// and kept per server until a sign-in there finished with it, so an attempt whose end was unknown, or that the person
/// cancelled while its exchange was out, is followed by one that names the same device, and the session the server may
/// have made for it is replaced. Kept in a file of the app's folder, so a quit in between changes nothing. Weaker oracle:
/// the answers are scripted; the integration suite runs the same orders against tuwunel and Synapse.
@Suite(.scratchDirectory)
struct SignInDeviceMemoryTests {
    /// A single sign-on whose exchange left and lost its answer, then one that finishes: both name one device, the
    /// memory holds it in between and forgets it once the second finished, and the next attempt names a fresh one.
    @Test func aSingleSignOnAfterAnUncertainEndNamesTheSameDevice() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, .failure(.outcomeUnknown(.connectionLostAfterSend)))
        sender.script(.login, .computed { Self.login(echoing: sender) }, times: 2)
        let devices = HeldSignInDevices()
        let time = ManualTimeSource()
        let watch = Self.failOnSleep(time)
        defer { watch.cancel() }
        let flows = await Self.flows(sender: sender, browser: await Self.ssoBrowser(), devices: devices, time: time)

        // Act
        let uncertain = await Self.ssoEnd(flows)
        let kept = devices.device(on: Self.homeserver)
        let finished = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
        let afterwards = devices.device(on: Self.homeserver)
        _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)

        // Assert
        let named = try Self.namedDevices(sender)
        #expect(uncertain == .finishUncertain)
        #expect(kept != nil)
        #expect(named.count == 3)
        #expect(named[0] == kept && named[1] == kept)
        #expect(finished.deviceId == kept)
        #expect(afterwards == nil)
        #expect(named[2] != nil && named[2] != kept)
    }

    /// The person cancels while the login token's exchange is out (the server may have signed in): the attempt ends as
    /// cancelled, the device stays kept, and the next attempt names it.
    @Test func cancelWhileTheExchangeIsOutKeepsTheDevice() async throws {
        // Arrange
        let sender = ScriptedSender()
        let release = Gate()
        sender.script(.login, .held(release, .computed { Self.login(echoing: sender) }))
        sender.script(.login, .computed { Self.login(echoing: sender) })
        let devices = HeldSignInDevices()
        let time = ManualTimeSource()
        let watch = Self.failOnSleep(time)
        defer { watch.cancel() }
        let flows = await Self.flows(sender: sender, browser: await Self.ssoBrowser(), devices: devices, time: time)
        let attempt = Task { () async -> SignInFailure? in
            do throws(SignInFailure) {
                _ = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)
                return nil
            } catch {
                return error
            }
        }
        await release.waitForArrivals(1)

        // Act
        attempt.cancel()
        let cancelled = await attempt.value
        let kept = devices.device(on: Self.homeserver)
        let next = try await flows.signInWithSSO(on: Self.homeserver, provider: .homeserverChoice)

        // Assert
        let named = try Self.namedDevices(sender)
        #expect(cancelled == .network(.cancelled))
        #expect(kept != nil)
        #expect(named == [kept, kept])
        #expect(next.deviceId == kept)
    }

    /// OAuth: the code exchange left and lost its answer; the next attempt's authorisation asks for the same device in its
    /// scope, finishes, and the device is forgotten.
    @Test func anOAuthSignInAfterAnUncertainEndAsksForTheSameDevice() async throws {
        // Arrange
        let sender = ScriptedSender()
        let device = LastDevice()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")), times: 2)
        sender.script(.oauthToken, .failure(.outcomeUnknown(.timedOutAfterSend)))
        sender.script(.oauthToken, .value(OAuthTokenResponse(accessToken: AccessToken("access-1"), tokenType: "Bearer")))
        sender.script(.getTokenOwner, .computed { .value(GetTokenOwnerResponse(userId: try! UserId("@alice:example.org"), deviceId: device.current)) })
        let browser = await ScriptedBrowser { request, index in
            let state = ScriptedBrowser.query("state", of: request.url) ?? ""
            device.record(ScriptedBrowser.query("scope", of: request.url)?.components(separatedBy: "device:").last)
            return .success(.callback(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?state=\(state)&code=code-\(index)")!))
        }
        let devices = HeldSignInDevices()
        let time = ManualTimeSource()
        let watch = Self.failOnSleep(time)
        defer { watch.cancel() }
        let flows = await Self.flows(sender: sender, browser: browser, devices: devices, time: time)
        let metadata = try Self.metadata()

        // Act
        let uncertain = await Self.oauthEnd(flows, metadata: metadata)
        let kept = devices.device(on: Self.homeserver)
        let finished = try await flows.signInWithOAuth(metadata: metadata, on: Self.homeserver)

        // Assert
        let asked = await browser.presented.compactMap { ScriptedBrowser.query("scope", of: $0.url)?.components(separatedBy: "device:").last }
        #expect(uncertain == .finishUncertain)
        #expect(asked.count == 2)
        #expect(asked.allSatisfy { $0 == kept?.rawValue })
        #expect(finished.deviceId == kept)
        #expect(devices.device(on: Self.homeserver) == nil)
    }

    /// The device grant: a poll lost its answer and the next one finds the code refused, so the grant ends uncertain; the
    /// next grant asks for the same device in its device authorisation request.
    @Test func aDeviceGrantAfterAnUncertainEndAsksForTheSameDevice() async throws {
        // Arrange
        let sender = ScriptedSender()
        let time = ManualTimeSource()
        sender.script(.oauthRegister, .value(OAuthClientRegistration(clientId: "client-1")), times: 2)
        sender.script(
            .oauthDeviceAuthorization,
            .value(
                DeviceAuthorizationResponse(
                    deviceCode: DeviceCode("device-code-1"), userCode: "BCDFG-HJKLM", verificationURI: "https://auth.example.org/device",
                    expiresIn: 600, interval: 2)),
            times: 2)
        sender.script(.oauthToken, .failure(.outcomeUnknown(.connectionLostAfterSend)))
        sender.script(.oauthToken, .failure(.rejected(.oauth(.invalidGrant), status: 400)))
        sender.script(.oauthToken, .failure(.rejected(.oauth(.accessDenied), status: 400)))
        let devices = HeldSignInDevices()
        let flows = await Self.flows(sender: sender, browser: await Self.ssoBrowser(), devices: devices, time: time)
        let metadata = try Self.metadata()

        // Act
        let first = await Self.grantEnd(flows, metadata: metadata, time: time, polls: 2)
        let kept = devices.device(on: Self.homeserver)
        let second = await Self.grantEnd(flows, metadata: metadata, time: time)

        // Assert
        let asked = sender.requests(.oauthDeviceAuthorization).map { request in
            request.formFields.first { $0.name == "scope" }?.value.components(separatedBy: "device:").last
        }
        #expect(first == .finishUncertain)
        #expect(second == .denied(.accessDenied))
        #expect(asked == [kept?.rawValue, kept?.rawValue])
        #expect(kept != nil)
    }

    /// A password sign-in names the device an uncertain attempt left kept, so its session is replaced; with none kept it
    /// names none and the server allocates one, as before.
    @Test func aPasswordSignInNamesAKeptDeviceAndOtherwiseNone() async throws {
        // Arrange
        let sender = ScriptedSender()
        sender.script(.login, .computed { Self.login(echoing: sender) }, times: 2)
        let devices = HeldSignInDevices()
        let kept = try DeviceId("KEPTDEVICE")
        devices.remember(kept, on: Self.homeserver)
        let time = ManualTimeSource()
        let watch = Self.failOnSleep(time)
        defer { watch.cancel() }
        let flows = await Self.flows(sender: sender, browser: await Self.ssoBrowser(), devices: devices, time: time)

        // Act
        let first = try await flows.signIn(user: .user("alice"), password: Passphrase("correct horse"), on: Self.homeserver)
        _ = try await flows.signIn(user: .user("alice"), password: Passphrase("correct horse"), on: Self.homeserver)

        // Assert
        #expect(first.deviceId == kept)
        #expect(try Self.namedDevices(sender) == [kept, nil])
        #expect(devices.device(on: Self.homeserver) == nil)
    }

    /// The file keeps each server's device across instances (a quit and a launch), forgets one when told, keeps the
    /// other server's, and a file that is no JSON object counts as empty.
    @Test func theFileKeepsTheDevicesAcrossLaunches() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "sign-in-devices")
        let file = folder.appending(path: "sign-in-devices.json")
        let other = try HomeserverURL(validating: "https://other.example.org")
        let first = FileSignInDevices(file: file)
        first.remember(try DeviceId("FIRSTDEVICE"), on: Self.homeserver)
        first.remember(try DeviceId("OTHERDEVICE"), on: other)

        // Act
        let relaunched = FileSignInDevices(file: file)
        let readBack = (relaunched.device(on: Self.homeserver), relaunched.device(on: other))
        relaunched.forget(on: Self.homeserver)
        let afterForget = FileSignInDevices(file: file)
        let left = (afterForget.device(on: Self.homeserver), afterForget.device(on: other))
        try Data("not json".utf8).write(to: file)
        let unreadable = FileSignInDevices(file: file).device(on: other)

        // Assert
        #expect(readBack.0 == (try DeviceId("FIRSTDEVICE")))
        #expect(readBack.1 == (try DeviceId("OTHERDEVICE")))
        #expect(left.0 == nil)
        #expect(left.1 == (try DeviceId("OTHERDEVICE")))
        #expect(unreadable == nil)
    }

    // MARK: Helpers

    /// Watches `time` while a sign-in that must not pause runs: each pause records an issue and moves the clock past it, so
    /// a sign-in that waits to send something again does so at once and the test fails on what it sent, within seconds,
    /// never waiting for the runner's watchdog. Cancel the task when the sign-in ended.
    private static func failOnSleep(_ time: ManualTimeSource) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                guard await time.continuous.sleepers(atLeast: 1) == .reached, let next = time.continuous.nextDeadline else {
                    return
                }
                Issue.record("the sign-in paused \(next.after) where it must end without a pause")
                await time.advance(by: next.after)
            }
        }
    }

    /// The homeserver of the tests.
    private static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// The executor over `sender` and `browser`, keeping devices in `devices`, on `time`.
    private static func flows(
        sender: ScriptedSender, browser: ScriptedBrowser, devices: any SignInDeviceMemory, time: ManualTimeSource = ManualTimeSource()
    ) async -> SignInFlows {
        SignInFlows(
            sender: sender, authenticator: browser, channel: .tests, estimate: ServerClockEstimate(time: time.timeSource), time: time.timeSource,
            jitter: .none, devices: devices)
    }

    /// A login answer for the device the latest `POST /login` named, or one the server allocated when it named none.
    private static func login(echoing sender: ScriptedSender) -> ScriptedAnswer {
        let named = (try? namedDevices(sender).last) ?? nil
        return .value(
            LoginResponse(userId: try! UserId("@alice:example.org"), accessToken: AccessToken("access-1"), deviceId: named ?? (try! DeviceId("ALLOCATED"))))
    }

    /// The `device_id` each `POST /login` named, in order (`nil` for none).
    private static func namedDevices(_ sender: ScriptedSender) throws -> [DeviceId?] {
        try sender.requests(.login).map { request in
            let root = try JSONDocument.parse(try #require(request.body)).root
            return try (try? root.decode(String.self, at: "device_id")).map { try DeviceId($0) }
        }
    }

    /// A browser that hands back the SSO callback of the attempt it was opened for, with a login token.
    private static func ssoBrowser() async -> ScriptedBrowser {
        await ScriptedBrowser { request, index in
            var callback = URLComponents(string: ScriptedBrowser.query("redirectUrl", of: request.url) ?? "")
            let items = callback?.queryItems ?? []
            callback?.queryItems = items + [URLQueryItem(name: "loginToken", value: "token-\(index)")]
            return .success(.callback(callback?.url ?? URL(string: "\(Channel.tests.bundleIdentifier):/sso/callback")!))
        }
    }

    /// Authorisation server metadata with registration and the device grant.
    private static func metadata() throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"),
            revocationEndpoint: try EndpointURL("https://auth.example.org/revoke"),
            registrationEndpoint: try EndpointURL("https://auth.example.org/register"),
            deviceAuthorizationEndpoint: try EndpointURL("https://auth.example.org/device"),
            grantTypesSupported: ["authorization_code", "refresh_token", "urn:ietf:params:oauth:grant-type:device_code"])
    }

    /// How a single sign-on on `flows` ended: its failure, or `nil` when it signed in.
    private static func ssoEnd(_ flows: SignInFlows) async -> SignInFailure? {
        do throws(SignInFailure) {
            _ = try await flows.signInWithSSO(on: homeserver, provider: .homeserverChoice)
            return nil
        } catch {
            return error
        }
    }

    /// How an OAuth sign-in on `flows` ended: its failure, or `nil` when it signed in.
    private static func oauthEnd(_ flows: SignInFlows, metadata: AuthServerMetadata) async -> OAuthFailure? {
        do throws(OAuthFailure) {
            _ = try await flows.signInWithOAuth(metadata: metadata, on: homeserver)
            return nil
        } catch {
            return error
        }
    }

    /// How a device grant on `flows` ended, each of its `polls` polls released by moving `time` past the 2 s interval; a
    /// grant that ends sooner ends the driving at once, and a pause after them fails the test (`failOnSleep`).
    private static func grantEnd(_ flows: SignInFlows, metadata: AuthServerMetadata, time: ManualTimeSource, polls: Int = 1) async -> OAuthFailure? {
        let grant = Task { () async -> OAuthFailure? in
            do throws(OAuthFailure) {
                _ = try await flows.signInWithDeviceGrant(metadata: metadata, on: homeserver, presenter: RecordingPresenter())
                return nil
            } catch {
                return error
            }
        }
        let driver = Task {
            for _ in 0..<polls {
                guard await time.continuous.sleepers(atLeast: 1) == .reached else {
                    return
                }
                await time.advance(by: .seconds(2))
            }
            while !Task.isCancelled {
                guard await time.continuous.sleepers(atLeast: 1) == .reached, let next = time.continuous.nextDeadline else {
                    return
                }
                Issue.record("the grant polled again after the \(polls) polls expected")
                await time.advance(by: next.after)
            }
        }
        let end = await grant.value
        driver.cancel()
        await driver.value
        return end
    }
}
