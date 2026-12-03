# Fabric architecture 40: edge and surface

Status: subsystem design (edge-and-surface, "ES"). Builds on
`00-backbone.md`, which is binding; where this document needs a backbone change
it says so in section 6 instead of diverging. Inputs: `docs/REQUIREMENTS.md`,
`docs/research/FAILURE-MODES.md` and the ten domain reports in scope, the
Matrix v1.19 spec in `.tools/matrix-spec`, tuwunel 1.9.3 source in
`.tools/src/tuwunel`, the v1 archive (facts only), and the experiments of
section 0.

Scope: networking (one request coordinator, typed failures, offline launch),
the edge of authentication and sessions, media, calls (signalling and bundled
WebRTC), all UI (AppKit and SwiftUI surfaces, rendering, composer,
accessibility, menus, window and dock), performance budgets and their
benchmark harness, the ES side of observability, app bundle assembly, and the
test infrastructure (tuwunel harness, peers, fault proxy, runner).

Targets ES owns (backbone 1.1): `FabricAPI`, `FabricNet`, `FabricRichText`,
`FabricTextLayout`, `FabricMedia`, `FabricVoIP`, `FabricCallMedia`,
`FabricPresentation`, `FabricUI`, `FabricAppRole`, `FabricStrings`, `WebRTC`,
`scripts/fetch-webrtc.sh`. The `Fabric` executable (level 11, the role dispatch
template) is PN's; ES's `FabricAppRole` (level 10) is the app composition root
it calls. Targets this document designs that the backbone assigns elsewhere are listed in
6.1 with the ownership change requested.

Contents

0. Facts verified for this document
1. Design
   1.1 Component map and process placement
   1.2 FabricAPI: endpoints, failures, authentication wire models, the media locator
   1.3 FabricNet: the request coordinator
   1.4 Authentication and session at the edge
   1.5 Media
   1.6 Calls
   1.7 Rich text and text layout
   1.8 UI
   1.9 Launch and offline behaviour (ES side)
   1.10 Performance budgets and the benchmark harness
   1.11 Observability (ES side)
   1.12 App bundle assembly
   1.13 Test infrastructure
2. Failure-mode defenses
3. Spec coverage
4. Test strategy
5. Interfaces needed from other subsystems
6. Backbone issues and requested changes

---

## 0. Facts verified for this document

Experiments live in `.tools/experiments/edge/` (throwaway). Facts F1 to F18 of
the backbone are not repeated.

| # | Fact | How verified | Consequence |
|---|------|--------------|-------------|
| E1 | A Swift Testing target that depends on a library linking the WebRTC path binary target builds and runs under `swift test` with the CLT. The test bundle carries `@loader_path/../../..` and `@loader_path/../Frameworks` rpaths, so `.build/.../WebRTC.framework` loads without extra linker flags (F9 applies to executables only). | `edge/rtc` `MediaTests` | Call-media tests run in-process in `FabricInteropTests`; only the `Fabric` executable needs the F9 rpaths. |
| E2 | Under the backbone's strict settings (F12), all WebRTC objects owned by one isolation domain compile with no `@unchecked Sendable`. A delegate bridge `final class X: NSObject, RTCPeerConnectionDelegate, Sendable` whose only stored property is an `AsyncStream.Continuation` compiles. Passing a WebRTC object (factory, source) across isolation is rejected ("sending 'source' risks causing data races"). | `edge/rtc` `Loopback.swift` | `FabricCallMedia` keeps every WebRTC object in one isolation domain (1.6.6). |
| E3 | WebRTC's ObjC completion APIs import as `async` (`offer(for:)`, `answer(for:)`, `setLocalDescription`, `setRemoteDescription`, `add(_ candidate:)`, `statistics()`), their blocks as `@Sendable`. | same | No continuation plumbing; results are extracted as `Sendable` values inside the domain. |
| E4 | `CVPixelBufferCreate` requires `unsafe` under strict memory safety (out-pointer). | same | One unsafe island for synthetic frames (6.4). |
| E5 | In-process loopback with a synthetic video source and an audio transceiver set to `recvOnly`: ICE connects on host candidates, 298 frames encoded and decoded in 10 s. No local audio track exists, so WebRTC's audio device module never opens the microphone (no TCC prompt). | `loopbackDeliversSyntheticVideoFramesWithoutMicrophone` | Automated call tests never open the microphone; the microphone path is an opt-in suite (4.3). |
| E6 | `RTCRtpReceiver.track` returns a fresh ObjC wrapper on each access; a renderer added to it stops receiving frames when that wrapper is released (frames decoded: 298, renderer calls: 0). Retaining the wrapper fixes it. | same, three iterations | The engine retains every remote track wrapper it renders for the lifetime of the session (1.6.6). |
| E7 | Google WebRTC M154 (Fabric side) against aiortc 1.15 (Python side) on this machine: video flows both ways, aiortc's 440 Hz tone arrives with `audioLevel` 0.17, aiortc answers non-trickle with candidates embedded in the SDP; the first 10 frames arrive in under 1 s. aiortc needs `direction = "sendrecv"` set on transceivers created from a remote offer to send. | `aiortcPeerExchangesVideoBothWaysAndSendsAudio`, `peer/aiortc_peer.py` | aiortc is a working independent call peer; Fabric accepts SDP-embedded and trickled candidates. |
| E8 | AppKit accessibility is queryable in-process in a test: a custom `NSView` element's role, label and custom action are found by walking `accessibilityChildren()` from the content view, and the action handler runs. A SwiftUI `NSHostingView`'s accessibility children are empty in-process, also with the window ordered front off-screen and the run loop turned. | `edge/ui` `accessibilityTreeExposesRowLabelAndCustomAction` | Custom and high-volume surfaces are AppKit and audited in-process; SwiftUI is limited to forms of standard controls (1.8.1, 4.2). |
| E9 | `NSTextView` driven as an `NSTextInputClient` in a test process (no running app): `setMarkedText`, `hasMarkedText`, `insertText(_:replacementRange: markedRange())` behave as with a real input method. A direct `doCommand(by: insertNewline)` while text is marked is handled by `super` (it inserts a newline); the composer neither sends nor transforms. | `returnDuringMarkedTextCommitsAndDoesNotSend` | The IME rule of 1.8.6 is testable without XCTest UI testing. |
| E10 | `URLSession` metrics separate "never sent" from "sent, then lost": connection refused gives `-1004` with `requestStartDate == nil`; a black-holed server gives `-1001` with `requestStartDate` and `requestEndDate` set and the body bytes counted. `URLRequest.timeoutInterval` acts as the first-byte and idle deadline. Plain HTTP to 127.0.0.1 works from an unbundled executable. | `edge/net/probe.swift` with `blackhole.py` | Classification of lost responses uses metrics, not guesses (1.3.4). |
| E11 | tuwunel `/voip/turnServer` answers 404 when `turn_uris` is empty; with `turn_secret` it returns HMAC-SHA1 credentials, username `<expiry>:<user>`, `ttl` in seconds (default 86400). `/media/config` returns `m.upload.size = max_request_size` (default 24 MiB). Media downloads do not support HTTP `Range`. Only media `create`, OIDC, 3PID and rendezvous are rate limited, and only media `create` returns a retry delay. | `src/api/client/voip.rs`, `media.rs`, `service/media/mod.rs` | Real 429s come from the media limiter; other 429 shapes come from the fault proxy. Download resume is "restart" against tuwunel. |
| E12 | tuwunel refresh tokens: `access_token_ttl` (default 604800 s) applies to refresh-capable clients; `refresh_token_reuse_grace` (default 15 s) gives a fresh access token for a spent refresh token presented again inside the window; outside it, reuse revokes the device when `refresh_token_reuse_revoke = true` (default); `refresh_token_hard_logout = false` answers an expired refresh token with `soft_logout: true`. | `src/core/config/mod.rs` | The spec says the old refresh token stays valid until the new pair is used; tuwunel narrows this to 15 s. Fabric's ordering (persist before use) and tests account for both (1.4.4). |
| E13 | tuwunel dynamic client registration: `client_uri` must be `https` with a host; a native private-use redirect must be the reverse DNS of the `client_uri` host with no authority; loopback `http` without a port is allowed for native clients. `/authorize` defaults `response_mode` to `query` and accepts `query` or `fragment`. | `src/api/oidc/registration.rs`, `authorize.rs` | Fabric registers `client_uri = https://mac.fabric.app`, redirect `app.fabric.mac:/oauth/callback`, and sends `response_mode=query` (1.4.3). |
| E14 | Spec counts: `data/api/client-server` holds 72 OpenAPI files with 166 operations (counted with the system Ruby); `content/client-server-api/modules` holds 44 module files plus `index.md`. `m.call.invite.lifetime` is in milliseconds; `Retry-After` is preferred over `retry_after_ms` since v1.10; the HTML allowlist and recommended thumbnail sizes (32x32 crop, 96x96 crop, 320x240, 640x480, 800x600 scale) are in `instant_messaging.md` and `content_repo.md`; the device authorisation grant (RFC 8628) is part of the v1.19 OAuth API. | `ruby -ryaml`, `grep` | Section 3 maps every file; constants below come from these sources. |
| E15 | `codesign`, `plutil` exist under `/usr/bin`, and Xcode's `actool` answers `xcrun --find actool` (Xcode 27; CR-W14-32). The venv has aiortc 1.15, PyAV 17.1, aiohttp 3.14, matrix-nio 0.26, vodozemac 0.10, jsonschema 4.26; it has no numpy. | `which`, `xcrun --find`, `pip` metadata | The bundle script needs Xcode's `actool` for the icon (no Command Line Tools-only build); the fault proxy uses aiohttp; peers use only installed packages. |
| E16 | Every package linking WebRTC prints the linker warning "search path '/Library/Developer/CommandLineTools/Developer/Library/Frameworks' not found"; `.treatAllWarnings(as: .error)` does not turn it into an error. | `edge/rtc` builds | `scripts/test.sh` must not fail on that line when scanning output. |
| E17 | The owner installed Xcode for signing: `xcodebuild`, `xctrace` (Instruments) and XCTest (UI testing included) are available; the owner's Apple Development identity signs bundles whose designated requirement has no per-build hash; one bundle serves both roles (EI K10 to K12). | REQUIREMENTS, "Signing and secrets" and "Verified platform behaviour" | Signing and layout of 1.12; the optional Instruments and UI-automation layer of 1.10.1. SwiftPM stays the build system. |
| E18 | tuwunel answers a password login whose identifier is an `m.id.thirdparty` email bound to no account with 400 `M_UNKNOWN`, not the spec's 403 for an unknown 3PID; the sheet then shows the server's refusal instead of wrong credentials. | `PasswordFormIntegrationTests` (CR-W11-22) | The 403 mapping is tested through the proxy's emulation (weaker oracle, 4.2); Fabric does not reinterpret a 400. |

---

## 1. Design

### 1.1 Component map and process placement

Fabric is one bundle with one executable, `Contents/MacOS/Fabric`, started in
one of two roles (PN 1.2, EI K12): the UI role (no role argument; Finder,
LaunchServices, a notification activation) and the headless agent role (the
`SMAppService` launchd job passes the role argument; no `NSApplication`, PN
1.2.4). Both roles share one bundle identifier, one code signature and
one notification permission. The agent role must still run only what it needs
to sync, decrypt, evaluate and post (C80), and one binary no longer gives that
by linking alone, so it is enforced in three layers:

1. Compile time. The agent role's entry point lives in the agent-role
   library (backbone 1.1, PN 1.2.5), whose transitive closure excludes
   `FabricPresentation`, `FabricUI`, `FabricTextLayout`, `FabricMedia`,
   `FabricCallMedia` and `WebRTC` (backbone G3, checked by `Package.swift`).
   The app role's entry, `AppRole.run()`, and its composition root live in the
   ES library `FabricAppRole`. The executable's `main.swift` is the backbone's
   dispatch template (G8, lint L15): it parses the role from the launch
   arguments and calls one of the two entries, nothing else. So no agent-role
   code can name a UI, layout, media or WebRTC symbol.
2. Initialisation. Nothing in an ES target has a static initialiser with side
   effects or registers itself at load; every component is constructed by a
   composition root. The agent role never runs the app's composition root, so
   no window, view model, media repository, decoder, text layout engine or
   WebRTC factory is ever constructed in it, and it creates no `NSApplication`
   at all (PN 1.2.4), so no nib, menu or SwiftUI scene is ever loaded.
3. Measurement. The dynamic loader maps `WebRTC.framework` in both roles
   because the executable links it; that costs the framework's dirty data
   pages and nothing else (no WebRTC object, thread or audio device exists
   until FabricCallMedia creates a factory, which only the UI role can do).
   PN's platform test PN-P7 (PN 1.2.5, wave-0 check W0-11) launches the signed
   bundle's executable in the agent role and checks, as BB-A28 does, that no
   WebRTC, AV, SwiftUI or window object and no media or render thread exists in
   that process idle and after a catch-up
   (`AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp`),
   and that it owns no window and is no application LaunchServices knows
   (`AgentBundleGuiTests/headlessRoleOwnsNoWindowAndIsNoApplication`); its
   footprint (target under 25 MB idle) and the dirty memory attributed to
   WebRTC and the UI frameworks (target under 3 MB) are figures of the release
   report (`AgentBundleGuiReportTests/headlessRoleFootprintReport`), never a
   gate (docs/TESTING.md rule 3; BB CR-W13-94, CR-W13-134, CR-W13-136). ES runs
   both in its bundle acceptance (ES-S6 of 4.3). If the reported figures ever
   exceed those targets, WebRTC moves behind a loadable plug-in (1.12.1); until
   then the simpler linked form stays.

Every ES component below is marked with the roles that construct it.

| Target (level) | Components | Isolation | UI role | Agent role | Host (tests) |
|----------------|-----------|-----------|-----|-------|--------------|
| FabricAPI (3) | `Endpoint` and the 166 generated operations, `OperationID`, endpoint metadata (`EffectClass`, `RateClass`, `TimeoutProfile`), `MatrixErrorKind`, `NetworkFailure` (5.1), UIA model and planner, discovery machine, OAuth wire models and the one-shot `AuthorizationAttempt`, `ServerFacts`, `MediaLocator` (the only media URL builder), protocols `RequestSender`, `TransferSender`, `CredentialSource` | values; pure functions | yes | yes | yes |
| FabricNet (4) | `RequestCoordinator`, `URLSessionTransport`, `FailureClassifier`, `SingleFlight`, `NegativeCache`, `RemoteServerBreakers`, `RateClassGate`, `ConnectivityModel`, `TransferEngine`, `TransferProgressBoard`, `ServerFactsJob` | actors | yes | yes (no transfer session) | yes |
| FabricRichText (3) | `HTMLTokenizer`, `TreeBuilder`, `Sanitizer`, `RichDocument`, `PlainBodyParser`, `LinkScanner`, `ReplyFallback`, `PlainProjection`, `HTMLSerializer`, `MarkdownShortcuts`, `BidiIsolation`, `EmojiClassifier` | pure `@concurrent` functions | yes | yes (plain projection for notification bodies) | yes |
| FabricTextLayout (4) | `StyleSheet`, `AttributedBuilder`, `TextLayoutEngine` (measure, prepare), `PreparedText`, `CoreTextBridge` (unsafe island) | `@concurrent` functions; results moved with `sending` | yes | no | no |
| FabricMedia (4) | `MediaRepository`, `MediaFetch` state machine, `DiskMediaCache`, `DecodedImageCache`, `ImageDecoder`, `AnimatedImage`, `AttachmentReader`, `MediaPreparer`, `SafeFileName`, `PreviewPolicy` | actors; decode `@concurrent` | yes | no | no |
| FabricVoIP (4) | `CallStateProjection` and `CallStateReader` (ring facts), `CallSessionRegistry`, `CallSession` machines, `GlareResolver`, `CandidateBatcher`, `TurnCredentialCache`, `CallMediaEngine` protocol | projection inside transactions; registry and sessions are actors | yes | projection and reader only | yes |
| FabricCallMedia (5) | `WebRTCCallEngine`, `DelegateBridge`, `CaptureController`, `ScreenShareCapturer`, `SyntheticFrameSource` (unsafe island) | `@MainActor` (1.6.6) | yes | no | no |
| FabricStrings (4, requested in 6.1) and FabricStringsBase (3) | `L10n` (generated typed strings) in FabricStrings; `L10nResolver`, `L10nFormatter` in FabricStringsBase, with the notification and agent strings generated into FabricNotify and FabricAgentRole (backbone G9) | pure | yes | yes (notification titles and bodies) | yes |
| FabricPresentation (8) | view models, item builders, `Destination`, date formatters, the `edge.mediaEviction` job | MainActor default; builders `@concurrent` | yes | no | no |
| FabricUI (9) | windows, views, cells, composer and `ComposerSerializer`, menus, accessibility, `FrameScheduler` (display link), `AttentionPublisher` (the backbone's `AttentionFacts`), `SystemWebAuthenticator`, call window | MainActor default | yes | no | no |
| FabricAppRole (10) | `AppRole.run()`, the app role's composition root | MainActor | yes | no | no |
| Fabric (executable, PN) | `main.swift`, the role dispatch only (backbone G8, lint L15) | none | dispatch | dispatch | no |

### 1.2 FabricAPI

#### 1.2.1 Endpoints

Every one of the 166 operations is one `Endpoint` type whose stored properties
are exactly its path, query and body parameters, so a request missing a
required parameter does not compile. Types and metadata are generated once by
`scripts/gen-endpoints.rb` (system Ruby, Psych) from the spec YAML and then
owned by hand; a stamp test compares them with `Tests/Fixtures/spec/manifest.json`
(generated by the same script and checked in), so a spec update shows up as a
failing test, not a silent drift.

```swift
/// HTTP method of an operation.
package enum HTTPMethod: String, Sendable, Hashable {
    /// `GET`.
    case get = "GET"
    /// `PUT`.
    case put = "PUT"
    /// `POST`.
    case post = "POST"
    /// `DELETE`.
    case delete = "DELETE"
}

/// Every Client-Server operation of v1.19; the raw value is the spec `operationId` (166 cases, generated).
package enum OperationID: String, Sendable, Hashable, CaseIterable {
    /// `GET /_matrix/client/v3/sync`.
    case sync
    /// `PUT /_matrix/client/v3/rooms/{roomId}/send/{eventType}/{txnId}`.
    case sendMessage
    // ... one case per operation, generated with its doc comment ...
}

/// What repeating a request does on the server. Drives classification of lost responses (backbone 5.1)
/// and which requests the coordinator may retry or share.
package enum EffectClass: Sendable, Hashable {
    /// No server-side effect: every GET, and the POSTs the spec defines as queries
    /// (`queryKeys`, `search`, `queryPublicRooms`, `searchUserDirectory`).
    case read
    /// Repeating has the same effect as doing it once: PUT with a transaction ID, value PUTs,
    /// DELETEs, membership POSTs (backbone 4.5).
    case idempotentWrite
    /// Repeating may duplicate or alter the effect: `createRoom`, `register`, `login`, `refresh`,
    /// `uploadContent`, `createContent`, `claimKeys`, `upgradeRoom`, `generateLoginToken`, `requestOpenIdToken`.
    case nonIdempotentWrite
}

/// How an operation authenticates.
package enum AuthRequirement: Sendable, Hashable {
    /// No token is sent (`getLoginFlows`, `getWellknown`, `getAuthMetadata`, registration UIA).
    case none
    /// A token is sent when the scope has one (`getPublicRooms`, `getUserProfile`; `getVersions`, whose answer
    /// may hold per-user features, versions.yaml:37-40, so an account's refresh sends it and discovery does not).
    case optionalToken
    /// The access token is required.
    case accessToken
}

/// The coordinator's concurrency pool a request belongs to (1.3.5); the classes DC's requests use
/// (20-data-core 21.4) plus keys, media and authentication. Not a pause domain: a 429 pauses only its
/// operation (1.3.5), because servers limit operations separately (attack R2-PERFORMANCE-13).
package enum RateClass: Sendable, Hashable, CaseIterable {
    /// The `/sync` long poll; one per account by construction (backbone 2.6).
    case sync
    /// Room-scoped side effects: event sends, receipts, typing, membership, state, account data, profile.
    case send
    /// Back- and forward-pagination, context, relations, threads.
    case pagination
    /// Reads by ID or key: events, state, members, hierarchy, profiles, summaries, directory, server facts.
    case fetch
    /// Device keys, claims, uploads, signatures, to-device, key backup (EI).
    case keys
    /// Bootstrap chunks, back-fill, server search, pruning.
    case maintenance
    /// Media and preview downloads.
    case mediaDownload
    /// Media uploads.
    case mediaUpload
    /// Discovery, login, registration, refresh, OAuth token and logout requests.
    case authentication
}

/// How long a request may wait for bytes (E10: `URLRequest.timeoutInterval` is a first-byte and idle deadline).
/// A first-byte deadline must cover what the server does before its first byte: waiting (long polls) or
/// computing (tuwunel builds a whole `/sync` response before sending anything, backbone F21, attack R1-P1).
package enum TimeoutProfile: Sendable, Hashable {
    /// First byte and idle deadline 30 s; no total limit.
    case standard
    /// Long poll that asks the server to wait: first-byte deadline is the server timeout plus 15 s at
    /// attempt 0 (C52), and the server timeout plus 120 s × 2^(attempt − 1), capped at 15 minutes, for the
    /// repeat after `attempt` consecutive first-byte timeouts from the same `since` (DC 6.3 step 3); idle 60 s
    /// after the first byte; no total limit while bytes flow. Only the deadline grows: for epochs, yields and
    /// health a repeat is a long poll like any other (1.3.7).
    case longPoll(serverTimeout: Duration, attempt: Int)
    /// A request that makes the server compute a large response (`/sync` with `timeout=0`, the skeleton,
    /// bootstrap chunks, `GET /state` of a large room, a history page `/messages`): first-byte deadline 120 s × 2^attempt, capped at
    /// 15 minutes, where `attempt` counts consecutive first-byte timeouts of the same request kind and resets
    /// on any success; idle 60 s after the first byte; no total limit while bytes flow.
    case computed(attempt: Int)
    /// Uploads and downloads: idle deadline 60 s; no total limit while bytes flow (C82, C91).
    case transfer
    /// Discovery and login probes: 30 s first byte, cancellable by the user (A9).
    case discovery
    /// A token answer (`POST /refresh`, an OAuth token endpoint): first byte 120 s, idle 30 s. Its grant is spent
    /// once the server answered, and a resend after the server's reuse grace (tuwunel: 15 s) removes the device,
    /// so a slow answer is waited for (EI 1.10 step 4).
    case tokenRotation
}

The sync lane does not fix the profile of a `/sync` request: the sync engine
(DC 6.3 step 3) chooses it per request. A long poll whose first byte did not
arrive is repeated from the same `since` as `.longPoll(serverTimeout:attempt:)`
with the next attempt, so a server computing something large (a join of a huge
room) gets a longer first-byte deadline (attack R2-PERFORMANCE-01), while the
repeat stays a long poll for network epochs, yields and delivery health,
because a missed first byte is as likely a dead path as a busy server (attack
R3-PERFORMANCE-01; round two reissued it as `.computed`, which gave dead
connections the protection meant for server work).

Each exchange watches its first-byte and idle deadlines with one sleep on the
coordinator's clock, cancelled when the exchange completes. On the system clock
that sleep is `SystemSleep` (FabricCore, BB 3.7), a dispatch timer the cancellation cancels:
`ContinuousClock.sleep` keeps its scheduled job, a task and a timer until the
original deadline after a cancellation, about 1.5 KB per completed request for
up to its deadline, which W13.1's accelerated idle soak (about ten requests a
second) saw as some 2,000 live leftovers and megabytes of footprint that rose
and fell with the request rate (BB CR-W13-3). Test clocks keep their own sleep.

/// Path prefix families; the media locator is the only producer of the media cases.
package enum APIBase: Sendable, Hashable {
    /// `/_matrix/client` without version (`/versions`).
    case clientUnversioned
    /// `/_matrix/client/v1`.
    case clientV1
    /// `/_matrix/client/v3`.
    case clientV3
    /// `/_matrix/media/v1` (only `createContent`).
    case mediaV1
    /// `/_matrix/media/v3` (uploads, and legacy reads for pre-1.11 servers).
    case mediaV3
    /// `/.well-known/matrix`.
    case wellKnown
}

/// A path of literal and percent-encoded parameter segments (RFC 3986 segment encoding, so `#`, `/`, `?`
/// and non-ASCII characters in identifiers never alter the path).
package struct EndpointPath: Sendable, Hashable {
    /// Prefix family.
    package let base: APIBase
    /// Segments after the prefix.
    package let segments: [PathSegment]
}

/// One path segment.
package enum PathSegment: Sendable, Hashable {
    /// A fixed segment from the spec.
    case literal(String)
    /// A parameter, percent-encoded at request build time.
    case parameter(String)
}

/// Request bodies. JSON is encoded once by FabricJSON so retries send identical bytes (backbone 8.3). Every
/// `POST` and `PUT` sends one: a spec operation without a `requestBody` (`forgetRoom`, `createContent`) sends
/// the empty object `{}` as `.json`, since client-server-api/_index.md:31-43 requires a (potentially empty)
/// JSON object of every `POST` and `PUT` but the media uploads (`.file`) and `logout` and `logout_all`, the
/// only writes left `.none` (the generator's `BODYLESS_WRITES`; `EndpointCatalog.bodyKind(of:)` records the
/// kind of every operation).
package enum RequestBody: Sendable, Hashable {
    /// No body: reads, `DELETE`s and the logout pair.
    case none
    /// Compact JSON bytes.
    case json(EncodedJSON)
    /// `application/x-www-form-urlencoded`, for OAuth token, revocation and device endpoints.
    case form(FormBody)
    /// A staged file streamed with a known `Content-Length` (uploads only; `TransferSender`).
    case file(StagedFile)
}

/// A Client-Server or OAuth operation with typed request and response.
package protocol Endpoint: Sendable {
    /// Decoded success response.
    associatedtype Response: Sendable
    /// Spec operation.
    static var operation: OperationID { get }
    /// HTTP method.
    static var method: HTTPMethod { get }
    /// Authentication.
    static var auth: AuthRequirement { get }
    /// Server-side effect of repeating the request.
    static var effect: EffectClass { get }
    /// Coordinator pool.
    static var rateClass: RateClass { get }
    /// Path built from the stored parameters.
    var path: EndpointPath { get }
    /// Query items; numbers formatted by FabricJSON, never by locale-aware formatters (C105).
    var query: [QueryItem] { get }
    /// Body.
    var body: RequestBody { get }
    /// Byte deadlines.
    var timeout: TimeoutProfile { get }
    /// Decodes a 2xx response; called off the main actor (`@concurrent` for bodies over 64 KiB).
    static func decode(_ response: HTTPResponse) throws(ResponseDecodingError) -> Response
}
```

OAuth endpoints that are not Client-Server operations (registration, token,
revocation, device authorisation) conform to `Endpoint` with
`OperationID` cases `oauthRegister`, `oauthToken`, `oauthRevoke`,
`oauthDeviceAuthorization` (generated as additional cases, flagged
`specOperation == false` in the manifest test) and an absolute `EndpointURL`
taken from the persisted authorisation-server metadata instead of an
`EndpointPath`. Their error bodies decode into `OAuthErrorCode`
(`invalid_grant`, `invalid_client`, `authorization_pending`, `slow_down`,
`expired_token`, `access_denied`, `unknown(String)`). The `submit_url` of a
third-party token request (`request_token_response.yaml`) is the fifth such
endpoint: `SubmitValidationToken` (`OperationID.submitValidationToken`,
CR-W5-13; `idempotentWrite`, since the same code for the same session validates
it again; `authentication`; no token) posts the Identity Service API's
`{sid, client_secret, token}` to the absolute address the homeserver named and
decodes `{success}`; its errors are Matrix bodies (`M_TOKEN_INCORRECT` and the
session errors). Only `ValidationTokens.submit(token:for:hosts:trace:)` builds
one, after `ValidationHosts` admitted the address (EI 1.34).

Module layout: `Sources/FabricAPI/Endpoints/<SpecFile>/<OperationType>.swift`,
`Sources/FabricAPI/Models/` (response models, spec-optional fields optional,
absent collections empty only where the spec gives no other meaning, counters
whose absence matters as `Knowledge`), `Sources/FabricAPI/Errors/`,
`Sources/FabricAPI/Auth/`, `Sources/FabricAPI/Media/MediaLocator.swift`.

#### 1.2.2 Error taxonomy

`NetworkFailure`, `AuthenticationFailure` and `CredentialRecovery` are the
backbone's (5.1); FabricAPI declares them. `MatrixErrorKind` has one case per
code: the 52 `M_*` codes of v1.19 (generated from
`Tests/Fixtures/spec/error-codes.json`, a unit test compares the sets), plus
`unknownPos` (`M_UNKNOWN_POS`), plus `unrecognizedCode(ErrorCode)` for
namespaced codes the spec does not define. Cases carry only the fields their
code defines:

```swift
/// Matrix error codes with their payloads (generated; shown: the cases with payloads).
package enum MatrixErrorKind: Sendable, Hashable {
    /// `M_UNKNOWN_TOKEN`; `soft_logout` absent means `.hard` (spec default false).
    case unknownToken(SoftLogout)
    /// `M_LIMIT_EXCEEDED`; the delay comes from `Retry-After` first, then `retry_after_ms`.
    case limitExceeded(retryAfter: RetryDelay)
    /// `M_RESOURCE_LIMIT_EXCEEDED` with its required `admin_contact` (absent when missing or malformed) and the
    /// error's `error` text, which the account's `resourceLimited` health fact quotes (CR-W6-16).
    case resourceLimitExceeded(ResourceLimit)
    /// `M_USER_LIMIT_EXCEEDED` (v1.18) with its `info_uri`, kept only as an absolute `http` or `https` URL
    /// (`LimitInfo.page`, else `.absent`), and `can_upgrade` (`LimitUpgrade.raisable`, else `.hard`, the spec's
    /// default); a malformed member never fails the error (CR-W6-16).
    case userLimitExceeded(UserLimit)
    /// `M_INCOMPATIBLE_ROOM_VERSION`.
    case incompatibleRoomVersion(RoomVersionId)
    /// `M_WRONG_ROOM_KEYS_VERSION` with the current backup version.
    case wrongRoomKeysVersion(current: BackupVersionID)
    /// `M_USER_LOCKED` (`soft_logout` true per spec) and `M_USER_SUSPENDED`.
    case userLocked, userSuspended
    /// `M_TOO_LARGE`, `M_NOT_YET_UPLOADED`, `M_CANNOT_OVERWRITE_MEDIA` (media lifecycle, 1.5).
    case tooLarge, notYetUploaded, cannotOverwriteMedia
    /// `M_UNRECOGNIZED`, and 404/405 without a Matrix body (backbone 5.1).
    case unrecognized
    /// `M_UNKNOWN_POS` (MSC4186; recognised so a misrouted response classifies, never used by Fabric).
    case unknownPos
    /// A code the spec does not define, kept verbatim.
    case unrecognizedCode(ErrorCode)
    // ... the remaining 42 payload-free cases, generated ...
}

/// A server-requested delay; never zero by default.
package enum RetryDelay: Sendable, Hashable {
    /// From `Retry-After` (delta seconds, or an HTTP date converted against the response's own `Date` header).
    case header(Duration)
    /// From the deprecated `retry_after_ms`.
    case body(Duration)
    /// The server gave none; policy uses 5 s (backbone 4.6).
    case notGiven
}
```

The error's human-readable `error` string is `UserText`-like server text
(`ServerMessage`, privacy `.private`, never shown raw in UI errors, which are
built from the typed case, C63).

#### 1.2.3 Interactive authentication model

```swift
/// A UIA stage type; open set (backbone 8.2).
package enum AuthStageType: Sendable, Hashable {
    /// `m.login.password`.
    case password
    /// `m.login.recaptcha`.
    case recaptcha
    /// `m.login.sso`.
    case sso
    /// `m.login.email.identity`.
    case emailIdentity
    /// `m.login.msisdn`.
    case msisdn
    /// `m.login.dummy`.
    case dummy
    /// `m.login.registration_token`.
    case registrationToken
    /// `m.login.terms`.
    case terms
    /// `m.oauth` (account-management URL; used by tuwunel for cross-signing reset).
    case oauth
    /// Anything else, kept verbatim and completed through the fallback page.
    case unknown(String)
}

/// A 401 UIA response (`NetworkFailure.interactiveAuthRequired`).
package struct UIAChallenge: Sendable, Hashable {
    /// Server session; absent only when the server omitted the key.
    package let session: UIASessionID?
    /// Acceptable flows in server order.
    package let flows: [UIAFlow]
    /// Stages already completed in this session.
    package let completed: [AuthStageType]
    /// Per-stage parameters (terms policies, `m.oauth` URL, recaptcha public key).
    package let params: UIAParams
    /// The error of the last stage attempt, if the 401 carried one.
    package let stageError: StageError
}

/// Whether the last stage attempt failed.
package enum StageError: Sendable, Hashable {
    /// No error in this response.
    case none
    /// The stage was attempted and rejected (wrong password, invalid token).
    case rejected(MatrixErrorKind)
}

/// What the UI must collect next for a challenge. Pure output of `UIAPlanner.next(for:supported:)`.
package enum UIANextStep: Sendable, Hashable {
    /// Ask for the account password (identifier pre-filled with the session's user).
    case collectPassword(UserIdentifier)
    /// Show policies and require explicit acceptance.
    case acceptTerms([TermsPolicy])
    /// Ask for a registration token.
    case collectRegistrationToken
    /// Complete in the system browser, then resubmit with the session only.
    case completeInBrowser(URL, BrowserStage)
    /// Ask for the email address to validate, then request a token for it.
    case collectEmailAddress
    /// An email validation is pending; poll by resubmitting after the user confirms.
    case awaitEmailValidation(ThreePidValidation)
    /// Ask for the phone number (and its country) to validate, then request a token for it.
    case collectPhoneNumber
    /// A text message went to the number: take its code (posted to the `submit_url`) or the user's word that
    /// they followed it (no `submit_url`), or send it again.
    case awaitPhoneValidation(PhoneValidation)
    /// Submit `m.login.dummy` without asking.
    case submitDummy
    /// Submit `m.login.terms` without asking: its `policies` object lists no policy, so there is nothing to show or
    /// accept and no page appears (CR-W2-16).
    case submitTerms
    /// No offered flow can be completed by Fabric; the operation parks with this reason visible.
    case unsupported([UIAFlow])
    /// The chosen flow needs a stage whose parameters are invalid; the exchange stops (CR-W2-13).
    case invalidParameters(UIAParametersProblem)
}

/// Which stage's parameters made a challenge unusable, and why.
package enum UIAParametersProblem: Sendable, Hashable {
    /// The `m.login.terms` parameters (`TermsParametersProblem`).
    case terms(TermsParametersProblem)
}

/// Why a browser stage opens: the `m.oauth` URL from params, or the spec fallback page
/// `/_matrix/client/v3/auth/{type}/fallback/web?session=` for `sso`, `recaptcha`, unknown stages and an
/// `m.login.msisdn` stage the operation cannot complete natively.
package enum BrowserStage: Sendable, Hashable {
    /// `m.oauth` account-management page.
    case accountManagement
    /// A fallback page for this stage type.
    case fallback(AuthStageType)
}
```

`UIAPlanner.next(for:supported:context:)` chooses the first flow (server order) all of whose remaining
stages Fabric supports, preferring a flow that extends `completed`. Its
`UIAContext` names the homeserver, the user, a pending email validation and
`phone: PhoneStage` (`.native`, `.validating(PhoneValidation)` or
`.fallbackPage`, the default): only an operation that can request a phone
token (registration) answers `m.login.msisdn` natively; every other one, and a
registration whose server refuses the medium (`M_THREEPID_MEDIUM_NOT_SUPPORTED`)
or answers with a `submit_url` that is malformed or names a host outside the
homeserver, its declared identity server and its issuer (`http` only to the
local insecure homeserver itself; `ValidationHosts`, built from the discovered
`HomeserverProfile`), opens the stage's fallback page. The answer's
`submit_url` lives only in the `ThreePidValidation` the token request opened
(`PhoneValidation.session`; `PhoneValidation.code` is read from it), and the
code goes there only through `ValidationTokens.submit(token:for:hosts:trace:)`,
which checks the host again before it sends. A number the server refuses
(`M_THREEPID_IN_USE`, `M_THREEPID_DENIED`) asks for a number again with the
refusal shown (EI 1.9, CR-W4-13).
`m.login.terms` parameters are read whole by `UIAParams.termsPolicies()`, which
throws a typed `TermsParametersProblem` instead of dropping anything: the stage's
parameters or `policies` missing or not an object, a policy that is
not an object or has no string `version` or no translation, a translation that
is not an object, has no string `name` or `url`, or whose `url` is not an
absolute `https` or `http` URL with a host (`m.login.terms_params.yaml`). When
the chosen flow still needs the terms stage and they are invalid, the step is
`invalidParameters(.terms(problem))` before any stage of the flow is answered
and no other flow is tried, since the spec says registration stops with an
error presented to the user; `UIAExchange` ends with
`UIAAbandonment.invalidParameters`. A `TermsPolicy` keeps every translation
(never empty), and `translation(preferring:)` picks the one the sheet shows from
the user's languages (`Locale.preferredLanguages`) as DESIGN 3.22.12 orders it:
per language, the exact tag, then the bare language subtag (`en-GB` reads
`en`), then another tag of that language (`en-GB` reads `en_US`, the first in
sorted order of several); then English by the same rule; then the first code
in sorted order, so the choice never depends on the server's member order
(tags compare case-insensitively with `_` as `-`). An empty `policies` object is valid (the schema requires only the
object): the step is `submitTerms`, which `UIAExchange` answers at once with
`{"type": "m.login.terms", "session": …}` like `m.login.dummy`, with no page,
and stops with `noProgress(.terms)` if the server asks for it again without
completing anything since (CR-W2-16). A parked account operation plans with
`SupportedAuthStages.parkedOperation`, `fabric` without
`m.login.email.identity` (only registration can request an email token), so
the planner takes a password, SSO or fallback flow the server also lists, and
an email-only challenge is `unsupported` (CR-W12-87). Browser
stages cannot signal completion to a native app (the fallback page posts a
message to a web opener), so after the browser sheet closes Fabric resubmits
with `auth: {session}`; the server's answer (success, or a 401 whose
`completed` grew) is the only completion signal. A UIA-guarded intent parks
with `ParkReason.interactiveAuthRequired` and its `UIAProgress` (session,
chosen flow, completed stages) in the payload, so a kill during UIA resumes at
the same session or restarts the flow cleanly when the server expired it
(A10).

#### 1.2.4 Discovery and OAuth wire models

```swift
/// What the user typed on the sign-in screen.
package enum DiscoveryInput: Sendable, Hashable {
    /// `@user:server`; discovery starts from the server name.
    case userId(UserId)
    /// A bare server name.
    case serverName(ServerName)
    /// A homeserver URL entered directly (skips `.well-known`).
    case url(HomeserverURL)
}

/// A homeserver base URL with its transport security decided once (N11).
package enum HomeserverURL: Sendable, Hashable {
    /// `https`.
    case secure(URL)
    /// `http` to a loopback, private-range or `.local` host; shown with a warning, allowed by
    /// `NSAllowsLocalNetworking` in the bundle (1.12).
    case insecureLocal(URL)
}

/// The spec's discovery outcomes (`FAIL_PROMPT`, `FAIL_ERROR`) plus success.
package enum DiscoveryOutcome: Sendable {
    /// Ready to offer sign-in methods.
    case ready(HomeserverProfile)
    /// Discovery data was unusable; the user may confirm or correct the URL.
    case prompt(DiscoveryProblem)
    /// The server is not a usable homeserver.
    case failed(DiscoveryProblem)
}

/// Specific discovery problems; each maps to its own message (A9).
package enum DiscoveryProblem: Sendable, Hashable {
    /// `.well-known` was not JSON or lacked `m.homeserver`.
    case wellKnownInvalid
    /// `.well-known` answered with a status other than 200 and 404 (spec `FAIL_PROMPT`).
    case wellKnownUnavailable(NetworkFailure)
    /// `base_url` was not an absolute http(s) URL.
    case baseURLInvalid
    /// `/versions` failed with this classified failure.
    case versionsUnreachable(NetworkFailure)
    /// `/versions` answered but advertises no `v1.x` version (Fabric speaks v1.1 to v1.19; media endpoints
    /// follow `MediaEndpointGeneration`).
    case unsupportedVersions(SupportedVersions)
    /// Plain http to a public host.
    case insecurePublicHost
    /// `.well-known` declares an identity server whose `base_url` is not an absolute `https` URL (1.4.3 step 6).
    case identityServerInvalid
    /// The declared identity server's status check failed or did not answer an object (1.4.3 step 6).
    case identityServerUnreachable(NetworkFailure)
    /// The user cancelled.
    case cancelled
}

/// Everything sign-in needs, persisted at login so later starts need no network (C58).
package struct HomeserverProfile: Sendable, Hashable, JSONCodable {
    /// Base URL.
    package let baseURL: HomeserverURL
    /// The identity server `.well-known` declared and discovery validated (step 6 of 1.4.3); EI 1.37 offers it as
    /// the recommendation of the identity question, never uses it unasked.
    package let identityServer: IdentityServerChoice
    /// `/versions` result.
    package let versions: SupportedVersions
    /// Sign-in methods.
    package let auth: AuthenticationOptions
}

/// Whether discovery found an identity server.
package enum IdentityServerChoice: Sendable, Hashable, JSONCodable {
    /// None declared.
    case none
    /// Declared by `.well-known` with an `https` base URL whose status check (`GET /_matrix/identity/v2`) answered.
    case declared(IdentityServerURL)
}

/// How the server lets clients sign in.
package enum AuthenticationOptions: Sendable, Hashable, JSONCodable {
    /// OAuth 2.0 (`/auth_metadata` answered); legacy flows when `/login` also answered.
    case oauth(AuthServerMetadata, legacy: LegacyFlowsAvailability)
    /// Legacy `/login` flows only (`/auth_metadata` answered 404 or `M_UNRECOGNIZED`).
    case legacy(LoginFlows)
}

/// Whether legacy flows exist alongside OAuth.
package enum LegacyFlowsAvailability: Sendable, Hashable, JSONCodable {
    /// `/login` offered no flows or 404.
    case none
    /// These flows.
    case flows(LoginFlows)
}

/// One OAuth authorisation code attempt. Not copyable: the code exchange consumes it, so a second
/// callback (double click, duplicate redirect) can never exchange a code twice (A6).
package struct AuthorizationAttempt: ~Copyable, Sendable {
    /// Random `state`, 32 URL-safe characters.
    package let state: OAuthState
    /// PKCE verifier, 64 URL-safe characters; challenge is S256.
    package let verifier: PKCEVerifier
    /// Client-generated device ID carried in the `urn:matrix:client:device:` scope.
    package let deviceId: DeviceId
    /// The authorisation URL to open.
    package let url: URL
}

/// The parsed redirect.
package enum AuthorizationCallback: Sendable, Hashable {
    /// A code for this attempt.
    case code(AuthorizationCode)
    /// The server or user denied.
    case denied(OAuthErrorCode)
    /// `state` differed from the attempt's; the callback is ignored.
    case stateMismatch
    /// Not a callback Fabric understands.
    case malformed
}
```

Fabric's client metadata (constant per `BuildIdentity`): `application_type:
native`, `client_name: Fabric`, `client_uri: https://mac.fabric.app`,
`redirect_uris: [<bundle id>:/oauth/callback]`, where the callback scheme is
`BuildIdentity.bundleIdentifier` (`app.fabric.mac`, or `app.fabric.mac.dev`
for PN's development channel); both are prefixed by `app.fabric.mac`, the
reverse DNS of the `client_uri` host, as the spec and tuwunel require (E13), `response_types: [code]`,
`grant_types: [authorization_code, refresh_token,
urn:ietf:params:oauth:grant-type:device_code]`, `token_endpoint_auth_method:
none` (E13). Scope: `urn:matrix:client:api:* urn:matrix:client:device:<id>` for a server whose `/versions` advertises
v1.15 or later (the OAuth 2.0 API was added in v1.15), and MSC2967's
`urn:matrix:org.matrix.msc2967.client:api:* urn:matrix:org.matrix.msc2967.client:device:<id>` for one advertising only
older versions, as authentication servers from before the specification know only those (`MatrixScopeNames`, from the
versions the executor's discovery saw; the stable names when it saw none).
No `openid` scope and no `id_token` validation, so the local clock is never
consulted during sign-in (A6). `AccountManagementAction` has the six v1.19
values (`org.matrix.profile`, `devices_list`, `device_view`, `device_delete`,
`account_deactivate`, `cross_signing_reset`) plus `unknown(String)`.

#### 1.2.5 Server facts

```swift
/// What Fabric knows about a homeserver's features. Persisted per account (requested `edge` module, 6.3);
/// a failed refresh never overwrites a known value with a negative one (STARTUP-10).
package struct ServerFacts: Sendable, Hashable, JSONCodable {
    /// `/versions`.
    package let versions: Knowledge<SupportedVersions>
    /// `/capabilities`, all nine capability kinds plus unknown ones kept raw.
    package let capabilities: Knowledge<ServerCapabilities>
    /// `/media/config` (`m.upload.size`).
    package let mediaConfig: Knowledge<MediaConfig>
    /// `/auth_metadata`.
    package let authMetadata: Knowledge<AuthServerMetadata>
    /// Commit that last changed any field.
    package let refreshedAt: CommitSeq
}

/// Which media endpoints to use; derived from `versions` (C92).
package enum MediaEndpointGeneration: Sendable, Hashable {
    /// The server advertises v1.11 or later (v1.12 for a guest account, whose list gained these reads then, 1.2.7):
    /// authenticated `/_matrix/client/v1/media/*` only.
    case authenticated
    /// The server advertises only versions before v1.11 (before v1.12 for a guest account): legacy reads.
    case legacy
    /// `versions` is unknown (never fetched, offline first start): authenticated, and one legacy retry on
    /// `unrecognized`, which also records the generation.
    case unknown
}
```

`ServerFactsJob` (FabricNet: the four reads and the merge) reads in the account's scope, so `/versions`
(`AuthRequirement.optionalToken`) carries a member's token whenever it reads: versions.yaml:37-40 lets a server
enable features only for some users and asks clients to authenticate to see them. A guest's token is never attached,
because `getVersions` is not on `guest_access.md`'s list and an optional-token read goes without it (1.2.7, 1.3.7);
the guest's refresh still reads `/versions`. A token that is unavailable
(Keychain locked) sends the read without one rather than waiting. Discovery before sign-in reads `/versions`
in the anonymous scope, without a token (1.2.4, EI 1.9). The job runs in the runtime's
`ServerFactsLoop`, a supervised owner loop of either role (CR-W4-9), which
refreshes the four documents on ownership acquisition and on wake when the
last refresh is older than 1 hour of awake time; the app additionally refreshes
every 6 hours of awake time, the agent never on a timer (backbone 9.1 agent idle
rule; `ServerFactsSchedule`). In either role, a refresh that left a fact unknown
because its read failed for a reason that may pass (no network, a 5xx, a 429, a
timeout, an undecodable body, a rejected token; `FactsSettlement`) is followed by
another after 2 s, 4 s, 8 s and so on of awake time, capped at 600 s
(`ServerFactsSchedule.retryDelay`, the best-effort backoff without jitter), until
a refresh settles every fact; the requests are idempotent reads, and a refresh
that changed anything is recorded by one fenced transaction (origin
`edge.serverFacts`) that writes the `edge` module's one-row table
`server_facts` (`singleton`, `document`: the `ServerFacts` JSON) and marks
`InputKind.serverFacts` at account scope. The refresh is not a deferred job:
the drain runs one chunk at a time, and a refresh waiting for a network path
would hold every other job behind it. Readers in any process read the
persisted row (`ServerFactsRecord`); nothing ever blocks on a refresh (C58,
C81). The window's `MediaRepository` starts with the generation of the facts
the account surface read when it opened (`AccountMedia`) and follows every
later `serverFacts` change (`ServerFactsFollower`, `MediaRepository.useEndpointGeneration`):
a known generation replaces the current one; an unknown one keeps the
`.legacy` an unrecognised authenticated read taught.

#### 1.2.6 The media locator

```swift
/// The only code that turns an `mxc` URI into a request (C92). Lint rule ES1 (6.4) fails the build on the
/// string `_matrix/media` anywhere else.
package struct MediaLocator: Sendable {
    /// Built from the persisted facts.
    package init(generation: MediaEndpointGeneration)
    /// The original bytes, with an optional download file name.
    package func download(_ uri: MxcUri, name: DownloadName) -> MediaDownload
    /// A server thumbnail in one of the spec's recommended sizes.
    package func thumbnail(_ uri: MxcUri, _ bucket: ThumbnailBucket, _ animation: ThumbnailAnimation) -> MediaDownload
    /// A URL preview (unencrypted rooms only; policy in `PreviewPolicy`, 1.5.8).
    package func preview(_ url: PreviewURL) -> MediaDownload
    /// `POST /_matrix/media/v1/create`.
    package func create() -> CreateContent
    /// `PUT /_matrix/media/v3/upload/{serverName}/{mediaId}` for a created URI.
    package func upload(_ uri: MxcUri, _ file: StagedFile, _ name: DownloadName) -> UploadToCreated
    /// `POST /_matrix/media/v3/upload`, used only when `create` is unrecognized by the server.
    package func uploadDirect(_ file: StagedFile, _ name: DownloadName) -> UploadDirect
}

/// The spec's recommended thumbnail sizes; integers by construction, so a computed float can never reach
/// the API (C93), and server-side caches hit.
package enum ThumbnailBucket: Sendable, Hashable, CaseIterable {
    /// 32x32 crop (small avatars).
    case crop32
    /// 96x96 crop (avatars).
    case crop96
    /// 320x240 scale.
    case scale320x240
    /// 640x480 scale.
    case scale640x480
    /// 800x600 scale.
    case scale800x600
}

/// Whether to ask the server for an animated thumbnail (`animated=true`).
package enum ThumbnailAnimation: Sendable, Hashable {
    /// Static.
    case still
    /// Animated when the source is.
    case animatedIfAvailable
}
```

Authenticated media may be redirected with 307 or 308 at the server's choice
(`downloadRedirect`, `thumbnailRedirect` in `authed-content-repo.yaml`; those
endpoints have no `allow_redirect` parameter), typically to a content
delivery network; the transport removes `Authorization` from every hop that
leaves the homeserver's origin (1.3.3). Legacy media is never redirected:
Fabric never sends `allow_redirect`, so the server must answer with the
content itself. Media URLs with tokens never leave the process: Quick Look, drag-out
and "Open With" receive local files written by FabricMedia (C92, C63).

Avatars pick their bucket by the size they are drawn at (CR-W14-9, DESIGN.md
C1): up to 40 pt the `crop32` (when the drawn pixels fit in 32) or `crop96`
crop; from 48 pt the `scale320x240` thumbnail, which the avatar centre-crops
to its circle, because a 96 pixel crop is visibly soft at 60 or 72 pt on a 2x
display. FabricUI's `AvatarImageRequest` builds the request (role `avatar`,
downloaded without asking, MEDIA-05).

#### 1.2.7 Guest admission

A guest token may go only with the operations `guest_access.md` lists (EI
S12, owner decision 13). FabricAPI holds that list once, as data next to the
generated operations, and the coordinator applies it (1.3.7):

```swift
/// How a request may go out when the account's token is a guest's (`guest_access.md` "Client behaviour").
package enum GuestAdmission: Sendable, Equatable {
    /// On the module's list: sent with the guest's token.
    case listed
    /// Not on the list, and the operation needs no token (`AuthRequirement.none`, or `.optionalToken` for a read):
    /// sent without one, as for someone who is not signed in.
    case anonymous
    /// Not on the list and needs a token: never sent for a guest.
    case refused
}

extension GuestAdmission {
    /// The admission of one request: by its operation, and for the two profile-field operations by the field the
    /// path names, since only `displayname` is listed. Applies the module's v1.19 list, every entry included.
    package static func of<E: Endpoint>(_ endpoint: E) -> GuestAdmission
    /// Whether `operation` is on the list a server advertising `versions` gives guests: an entry the module
    /// added in a later version than the newest one the server advertises is not.
    package static func isListed(_ operation: GuestListedOperation, on versions: SupportedVersions) -> Bool
}
```

The listed operations (26): `getRoomState`, `getEventContext`,
`getOneRoomEvent`, `getRoomStateWithKey`, `getRoomEvents`, `getMembersByRoom`,
`roomInitialSync`, `sync`, `peekEvents` (the module's "`GET /events` as used
for room previews"; the deprecated `getEvents` on the same path is not),
`getContentAuthed`, `getContentOverrideNameAuthed`,
`getContentThumbnailAuthed`; `joinRoomById` (never `joinRoom`, the
`/join/{roomIdOrAlias}` form), `leaveRoom`, `sendMessage`,
`setRoomStateWithKey`, `sendToDevice`; `setProfileField` and
`deleteProfileField` with key `displayname` only, `getDevices`, `getDevice`,
`updateDevice`, `getTokenOwner`; `uploadKeys`, `queryKeys`, `claimKeys`.
Operations with no token stay as they are (`register` for the upgrade,
`refresh`, `getRoomIdByAlias`, the legacy media reads);
optional-token reads go without the token (`getVersions`, `getPublicRooms`, `getRoomSummary`,
`getUserProfile`, `getProfileField`); a server may refuse the last four without one
(`M_MISSING_TOKEN`, 401 or 403, which `room_summary.yaml` allows), and that
failure is the read's own, never a session problem (the request carried no
token), worded by 1.4.7. Everything else is `refused`, including
the optional-token writes `changePassword` and `deactivateAccount`.
`guestAdmissionListIsTheModulesList` reads the module's links in the spec copy,
resolves each anchor to its operation through the OpenAPI files, and fails if
the table and the module differ, in an entry or in the version an entry's
`added-in` marker gives.

The list follows the version the server advertises. Each entry records the
version that added it to the module (`GuestListedOperation.since`):
`getMembersByRoom` v1.1; `setRoomStateWithKey` and `getTokenOwner` v1.2;
`getContentAuthed`, `getContentOverrideNameAuthed` and
`getContentThumbnailAuthed` v1.12; `deleteProfileField` with `displayname`
v1.16; every other entry has no marker and is listed on every version
(sending any event type through `sendMessage` dates from v1.2 too, which the
v1.2 floor of EI 1.36 already gives).
What a guest is offered and what its work uses reads `isListed(_:on:)` with the
account's stored `ServerFacts.versions`: `AccountCapabilities` offers removing
the display name only on a server that advertises v1.16 or later (as it offers
redaction only from v1.18, EI S13), and a guest's `MediaLocator` uses the
authenticated reads only from v1.12, the legacy reads (which carry no token)
below it, so on a v1.11 server a guest does not use the authenticated
generation a member uses there (1.2.5). Every media read of the account goes
through that locator, the history bundle's download of EI's `importBundle`
included (EI 1.36); none names an endpoint itself. The coordinator's rule of 1.3.7 is a
backstop and applies the v1.19 list: FabricNet's coordinator reads only
credentials, not server facts, and an entry a server's older version lacks is
an operation that server answers for itself (it has no such endpoint, or
refuses it), never an operation outside the module. The fault proxy's
`guest_strict` rule follows the versions the server's `/versions` answer
advertises after the proxy's own rewrites (1.13.3), so a guest's request for an
entry its server's version lacks still turns a guest suite red.

#### 1.2.8 The identity server

Fabric talks to an identity server (`identity-service-api.md`) for four
things only: registering the account there, its terms, hashed lookups of
email addresses and phone numbers, and validating an address before the
homeserver binds it. The session that holds the identity token, the
selection from `m.identity_server` and the terms flow are EI 1.37; this
section is the wire (CR-W2-15).

- **Types.** `scripts/gen-endpoints.rb` reads every operation of
  `data/api/identity/*.yaml` into `Sources/FabricAPI/Endpoints/Identity*/`
  (types prefixed `Identity`, `OperationID` raw values `identity.<operationId>`).
  They conform to `IdentityServiceEndpoint` and live under the families
  `APIBase.identityV2` (`/_matrix/identity/v2`) and `.identityUnversioned`
  (`/_matrix/identity`), which `APIBase.isIdentityService` tells apart from
  every homeserver family. Every operation that may carry a token requires
  `AuthRequirement.identityToken`. The POST/PUT empty-object rule of CR-W2-11
  applies to identity bodies too, with `POST /account/logout` the only
  bodiless exception (identity-service-api.md:41-45). The identity error codes
  (`M_TERMS_NOT_SIGNED`, `M_INVALID_PEPPER`, `M_SESSION_NOT_VALIDATED`,
  `M_NO_VALID_SESSION`, `M_SESSION_EXPIRED`, `M_INVALID_EMAIL`,
  `M_EMAIL_SEND_ERROR`, `M_INVALID_ADDRESS`, `M_SEND_ERROR`, ...) are typed
  `MatrixErrorKind` cases.
- **`IdentityServerURL`.** An absolute `https` URL, trailing slash removed;
  `http` is refused even for a local host (identity-service-api.md:37-39:
  "HTTPS is required"), unlike `HomeserverURL.insecureLocal`. Its
  `serverName` (host and port) is the `id_server` member of homeserver
  requests that name it.
- **Scope.** `RequestScope.identityServer(IdentityServerScope)` names the
  requester (`IdentityRequester`: discovery, an account, or the logout
  journal), the identity server and an `IdentityCredential`
  (`.anonymous` for the status check, `/versions`, `/terms` and
  `/account/register`; `.token(IdentityAccessToken)` otherwise). The
  coordinator sends only `IdentityServiceEndpoint`s in that scope and refuses
  an identity endpoint in any other scope, before a byte is sent
  (`localFault(.misroutedRequest)`); an endpoint requiring the identity token
  in a scope without one is `localFault(.missingIdentityToken)`. The token goes
  only in `Authorization: Bearer` (`RequestAuthorization.identityBearer`),
  never the deprecated `access_token` query and never with the homeserver's
  token; the homeserver's credential source is never consulted. Three callers
  build this scope: discovery for the declared server's status check (1.4.3
  step 6), the identity session for the account's selected server or the one
  the user is checking (EI 1.37), and the logout journal for a server whose
  token the account held (EI 1.11), so those are the identity servers 1.4.3's
  contacted-hosts rule allows.
- **Failures.** A 401 from an identity server is
  `.authentication(.identityTokenRejected)`, a permanent failure of that
  request that never enters 1.3.7's credential recovery; the session registers
  again (EI 1.37). A 403 `M_TERMS_NOT_SIGNED` is
  `.rejected(.termsNotSigned, status: 403)`, which the session turns into its
  terms flow. Identity requests use the `authentication` rate class for the
  status check, `/versions`, registration and terms (with `discovery`
  timeouts for the status check and `/versions`), and `fetch` for the rest.
- **`IdentityAccessToken`.** A FabricCore secret wrapper (backbone 7.3) with
  the one accessor `revealForAuthorizationHeader()`, used by the header and
  by the JSON form of the `id_access_token` members (`Bind3PIDRequest`,
  `Invite3pid`); `scripts/check-unloggable.sh` lists it.
- **Lookup hashing.** `IdentityLookupHashing` builds the queries of
  `POST /lookup` (identity-service-api.md "sha256", "none"): `<address>
  <medium> <pepper>` through SHA-256, URL-safe unpadded base64, or the plain
  `<address> <medium>` for `none`. `ThreePidAddress` normalises an email
  address to lower case and a phone number to its digits (MSISDN) and refuses
  anything else. `IdentityLookupAlgorithm.choice(offered:)` prefers `sha256`
  and allows `none` only when it is the only algorithm offered.

### 1.3 FabricNet: the request coordinator

One `RequestCoordinator` actor per process sends every homeserver request
(Law 13). `URLSession` exists only in FabricNet (and the test harness, G5), so
no feature can grow its own HTTP path, retry loop or token handling.

#### 1.3.1 Pipeline

```
caller (sync engine, intent step, media fetch, view model read)
  │ send(endpoint, scope, SendOptions)        read(endpoint, scope, ReadOptions)
  ▼
admission ──────────────────────────────────────────────────────────────────────────────
  1 connectivity gate      path unsatisfied: wait (cancellable) or fail at once per OfflineBehavior
  2 rate-limit gate        this operation paused by a 429: wait until the pause ends
  3 remote breaker         RemoteDependency.remoteServer(s) and breaker open: wait or probe
  4 negative cache         reads with a key: answer the cached failure until its backoff ends
  5 single flight          identical in-flight read: join it
  6 concurrency slot       per-class limit, priority order inside the class
  7 start gate             the calling step's RequestStartGate (backbone 4.4): records that the request is about
                           to leave, or stops it (.cancelled) when the step's row changed
  ▼
transport  build URLRequest (base URL, percent-encoded path, query, headers, body bytes)
           Authorization from CredentialSource (generation g); URLSession task; metrics
  ▼
classify   FailureClassifier: status first, then errcode; metrics decide "sent or not" (E10)
  ▼
policy     2xx: decode (@concurrent above 64 KiB) ─▶ Received<Response>
           429: pause the operation; retry same bytes if the caller allowed (reads) or return
           401 token: CredentialSource.tokenRejected(g) ─▶ resend once with the new generation,
                      wait for the owner's refresh, retry later, or fail softLoggedOut / deviceRevoked
           read + retryRead(profile): RetryPolicy.decide (backbone 4.6) ─▶ wait and retry
           everything else: return the classified NetworkFailure to the caller
  ▼
record     breaker and negative-cache updates; connectivity model; one log line; signpost end
```

Every wait in the pipeline is one a manual clock can see (backbone 3.7,
CR-W13-40): the admission gates wait on the coordinator's `WakeSignal`, raced
against a pause's or breaker's end by `OpenedClock.wait(until:or:since:)`; a
slot wait is a `TrackedContinuation` granted by the release; the exchange is
started on the transport by the calling task itself, after it joined the
in-flight table and before the caller parks (CR-W13-168), and a caller on the
wire waits for the transport's completion as an `ExternalWait` on
`net.exchange`, with the deadline watch beside it as the tracked child
`net.exchange.deadlines`, and the completion counts its callers busy, then
returns the slot (the slot waiter it grants counts busy from that moment), then
takes the exchange out of the in-flight table, and resumes its callers after (a
completed exchange takes no joiner), so the in-flight count never falls while a
caller with its answer or a task granted its slot is parked, even when no
caller is attached any more (CR-W13-87); credential waits
read `CredentialSource`'s `TrackedStream`; the epoch debounce timers are
tracked children of `follow`. A test on `ManualTimeSource` runs its calls as
tracked tasks, so `settle()` returns once each caller has reached one of these
waits.

#### 1.3.2 API

```swift
/// Whose credentials and base URL a request uses.
package enum RequestScope: Sendable, Hashable {
    /// A signed-in account.
    case account(AccountKey)
    /// Before an account exists: discovery, login, registration, OAuth registration and token exchange.
    case anonymous(HomeserverURL)
}

/// Ordering inside a rate class.
package enum RequestPriority: Int, Sendable, Hashable, Comparable {
    /// Back-fill, server facts, pruning.
    case maintenance = 0
    /// Speculative: prefetch beyond the viewport.
    case prefetch = 1
    /// Visible content: thumbnails and avatars on screen, open timeline pages.
    case visible = 2
    /// A user action is waiting.
    case userInitiated = 3
    /// Orders by raw value.
    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which remote server a request's success depends on, for the per-server breakers.
package enum RemoteDependency: Sendable, Hashable {
    /// Only the user's homeserver.
    case homeserverOnly
    /// A federated server (remote media, a remote user's profile or keys).
    case remoteServer(ServerName)
}

/// What to do while the network path is unsatisfied.
package enum OfflineBehavior: Sendable, Hashable {
    /// Wait for a satisfied path; attempts are not counted meanwhile (backbone 4.6).
    case waitForPath
    /// Fail with `.connectivity(.noPath)` at once (UI probes that must not hang, such as discovery).
    case failImmediately
}

/// Options for any request; the caller owns retries.
package struct SendOptions: Sendable, Hashable {
    /// Priority inside the endpoint's rate class.
    package let priority: RequestPriority
    /// Remote dependency for the breakers.
    package let dependency: RemoteDependency
    /// Offline behaviour.
    package let whenOffline: OfflineBehavior
    /// Correlation with the caller's work (intent, sync request, view).
    package let trace: TraceID
}

/// Whether the coordinator retries a read itself.
package enum CoordinatorRetry: Sendable, Hashable {
    /// Return the first failure; the caller decides.
    case callerOwned
    /// Retry under the central policy with this profile until success, a non-retryable class, or cancellation.
    case retryRead(RetryProfile)
}

/// Whether failures of a read are remembered.
package enum NegativeCaching: Sendable, Hashable {
    /// Not cached.
    case off
    /// Cached under this key with backoff 1 min doubling to 6 h (backbone 4.6).
    case key(NegativeCacheKey)
}

/// Remote resources whose failed lookups are cached.
package enum NegativeCacheKey: Sendable, Hashable {
    /// A user's profile.
    case profile(UserId)
    /// A media resource (original or a thumbnail bucket).
    case media(MediaResourceKey)
    /// A room summary or preview by ID or alias.
    case roomSummary(RoomOrAlias)
    /// A URL preview.
    case urlPreview(PreviewKey)
    /// A remote server's public room directory.
    case publicRooms(ServerName)
    /// A user's device keys (EI uses it for users whose servers keep failing).
    case deviceKeys(UserId)
    /// `.well-known/matrix/client` of a server name during discovery.
    case wellKnown(ServerName)
}

/// Options for reads.
package struct ReadOptions: Sendable, Hashable {
    /// Common options.
    package let base: SendOptions
    /// Retry ownership.
    package let retry: CoordinatorRetry
    /// Negative caching.
    package let negativeCaching: NegativeCaching
}

/// A response with the transport facts consumers need.
package struct Received<Value: Sendable>: Sendable {
    /// Decoded value.
    package let value: Value
    /// When the response finished arriving (observation windows, backbone 2.3), on the process's continuous
    /// clock (`CoordinatorConfiguration.receipts`, backbone 3.7, CR-W6-4).
    package let receivedAt: ContinuousClock.Instant
    /// The response's `Date` header (homeserver clock): converts `Retry-After` dates and is the source of
    /// `ServerInstant` for persisted deadlines (backbone 3.7).
    package let serverDate: Knowledge<ServerInstant>
    /// This request's correlation ID.
    package let trace: RequestTrace
}

/// Marker for operations whose effect is `.read`; generated conformances only.
package protocol ReadEndpoint: Endpoint {}

/// The coordinator's interface (declared in FabricAPI, implemented by FabricNet).
package protocol RequestSender: Sendable {
    /// Sends one request once. Side effects reach this only from intent steps, `/sync`, login before a
    /// store exists, and logout journal steps (backbone 4.1).
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions)
        async throws(NetworkFailure) -> Received<E.Response>
    /// Sends a read with single flight, negative caching and optional coordinator retries. Only
    /// `ReadEndpoint`s compile here, so a side effect can never be deduplicated or silently retried.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions)
        async throws(NetworkFailure) -> Received<E.Response>
}
```

#### 1.3.3 Transport

Two `URLSession`s per process, created once, shared by all accounts:

| Session | Rate classes | Configuration | Why |
|---------|--------------|---------------|-----|
| `api` | sync, send, pagination, fetch, keys, maintenance, authentication | `.ephemeral` base; `urlCache = nil`, `httpCookieStorage = nil`, `httpShouldSetCookies = false`, `urlCredentialStorage = nil`, `requestCachePolicy = .reloadIgnoringLocalCacheData`, `waitsForConnectivity = false`, `httpMaximumConnectionsPerHost = 6`, `tlsMinimumSupportedProtocolVersion = .TLSv12`, `timeoutIntervalForResource = 7 days`, system proxy settings untouched (PAC, HTTP, SOCKS honoured, N11), `User-Agent: Fabric/<version> (macOS <version>)`, `Accept-Language: *` (URLSession otherwise adds the user's preferred languages to every request, so the wire bytes would follow the Mac's language, C105; the one endpoint whose spec mentions the header, the user directory search, gets no language either, BB-A18). Per-request `timeoutInterval` a backstop 60 s behind the later of the `TimeoutProfile` deadlines (E10), which the coordinator times itself (`TransportBackstop.after`); under a manual clock (`CoordinatorConfiguration.backstops == .disabled`, CR-W13-40) none, so only the coordinator's deadline ends a request a test holds, and the request gets the 7-day resource limit. | No implicit caches or cookies, so memory is bounded (MEM-06, C80) and no state outlives a request. The coordinator gates connectivity itself, so URLSession never waits invisibly. |
| `transfer` | mediaDownload, mediaUpload | same base; uploads stream from files (`uploadTask(with:fromFile:)` gives a known `Content-Length`, C91); downloads go to files; `httpMaximumConnectionsPerHost = 4`. Created lazily (the agent creates it only to resume an upload intent it inherited). | A 2 GB transfer never shares a connection with `/sync`, so it cannot delay the long poll. |

A session delegate implements `willPerformHTTPRedirection`: a hop within the
request's origin carries the original request's `Authorization` (URLSession
itself offers every redirect hop without it, so the delegate copies the value
`AuthorizationHeader.apply` set on the original request back onto the hop); a
hop to another origin goes without `Authorization`, and so does every later hop
of that request, even one back to the original origin. Origins compare lowercased scheme and host and the port
with the scheme's default filled in (http 80, https 443), so `https://h/` and
`https://h:443/` are one origin (`URLOrigin`). Authenticated media are the
redirected requests (307/308 at the server's choice, 1.2.6). The delegate
records the removal on the task's collector, and the response carries it as
`TransportResponse.credentials == .withheldOnRedirect`, so a 401 or 403 from a
server that never saw the token is a plain rejection (1.3.4), never the end of
the session (CR-W3-13). The
access token is inserted by exactly one function,
`AuthorizationHeader.apply(_:to:)` in
`Sources/FabricNet/Transport/AuthorizationHeader.swift`, the only FabricNet
file on the reveal allowlist (backbone 7.3). No URL ever carries a token
(lint ES2: the string `access_token=` is forbidden in `Sources/`).

#### 1.3.4 Classification

`FailureClassifier.classify(_ outcome: TransportOutcome, effect: EffectClass, generation: CredentialGeneration) -> NetworkFailure`
is a pure function; every rule is a unit test with a recorded `TransportOutcome`. Its rows for an HTTP answer that is
not a success live in FabricAPI's `AnswerClassifier`, which it calls, so the in-memory test server
(`ServerAnswerClassification`) classifies its error answers by the same rule instead of a copy.

| Observation | Rule | `NetworkFailure` |
|-------------|------|------------------|
| The task was cancelled by Fabric | | `.cancelled` |
| `URLError` and metrics show no request start (`requestStartDate == nil`, E10) | the server cannot have seen it, whatever the effect | `.connectivity(reason)`: `.noPath` (`notConnectedToInternet`, `dataNotAllowed`, `internationalRoamingOff`), `.dns` (`cannotFindHost`, `dnsLookupFailed`), `.refused` (`cannotConnectToHost`), `.tls(TLSFailure)` (`secureConnectionFailed`, certificate codes), `.connectTimeout` (`timedOut`) |
| `URLError` after the request started (`timedOut`, `networkConnectionLost`, `badServerResponse`, `cannotParseResponse`) | effect `.read` | `.connectivity(.lostAfterSend)` |
| same | effect `idempotentWrite` or `nonIdempotentWrite` | `.outcomeUnknown(.timedOutAfterSend` or `.connectionLostAfterSend` or `.truncatedResponse)` |
| HTTP 429 with any body, or `M_LIMIT_EXCEEDED` with any status | `Retry-After` header (delta seconds, or HTTP date minus the response's `Date`), else `retry_after_ms`, else `.notGiven` | `.rateLimited(retryAfter:)` |
| HTTP 500 to 599 except 501, any body (HTML proxy pages included) | status before body | `.serverUnavailable(status:)` |
| HTTP 501, or 404/405 without a Matrix JSON body | endpoint not implemented | `.rejected(.unrecognized, status:)` |
| HTTP 401 or 403 after a redirect withheld `Authorization` (`credentials == .withheldOnRedirect`, 1.3.3) | the answering server never saw the token; checked before every row below | `.rejected(kind or .noMatrixBody, status:)`, never `tokenRejected`, `accountRestricted` or UIA (CR-W3-13) |
| HTTP 401 with `flows` | | `.interactiveAuthRequired(UIAChallenge)` |
| HTTP 401 `M_UNKNOWN_TOKEN` | `soft_logout` absent is `.hard` | `.authentication(.tokenRejected(generation: g, softLogout:))` |
| HTTP 401 without a Matrix body | backbone 5.1 | `.authentication(.tokenRejected(generation: g, softLogout: .hard))` |
| `M_USER_LOCKED`, `M_USER_SUSPENDED` (any 4xx) | the error's `error` text is the reason (CR-W12-72) | `.authentication(.accountRestricted(.locked` or `.suspended, reason:))` |
| OAuth token endpoint `invalid_grant` on a refresh grant | | `.authentication(.refreshRejected)` |
| `M_UNKNOWN` (any 4xx) | the status decides (client-server-api `_index.md` 82-91); 401 never rejects the token | `.rejected(.unauthorized` / `.forbidden` / `.notFound` / `.unrecognized` / `.tooLarge` / `.unknown, status:)` for 401 / 403 / 404 / 405 / 413 / any other 4xx, the received status kept (CR-W3-12) |
| Other 4xx with an errcode | the code decides whatever the status (`400 M_NOT_FOUND` is `.notFound`) | `.rejected(kind, status:)` |
| Other 4xx without a Matrix body | | `.rejected(.noMatrixBody, status:)` |
| 2xx whose body does not decode; unexpected 3xx | | `.protocolViolation(ResponseDecodingError)` |

Bodies are parsed only when the `Content-Type` is JSON or the body starts with
`{`; an HTML page never reaches the JSON parser. The `ConnectivityModel`
(1.3.7) is driven only by the `.connectivity` cases and the path monitor, never
by storage, decoding or rejection failures, so a local fault never shows as
"offline" (N2).

#### 1.3.5 Admission algorithms

Concurrency per account and process:

| Rate class | Concurrent | Order inside the class |
|------------|-----------|------------------------|
| sync | 1 (DC's engine issues one at a time; the slot makes a second one wait, never run) | n/a |
| send | 6 (room lanes already serialise each room) | priority, then FIFO |
| pagination | 4 (DC keeps one per room and direction) | priority, then FIFO |
| fetch | 6 | priority, then FIFO |
| keys | 4 | priority, then FIFO |
| maintenance | 2 | FIFO |
| mediaDownload | 6 `visible` + `userInitiated`, plus 2 `prefetch` only while no visible request waits | priority, then most recent interest first (the newest scroll position wins) |
| mediaUpload | 2 | room-lane order (DC's intent lanes) |
| authentication | 1 per scope | FIFO |

Single flight (reads only, by type): key = scope, operation, encoded path,
canonical query, SHA-256 of the body, and the token generation the read is
sent with. A caller holding a newer token never joins a read sent with an
older one: that read's 401 rejects the older token, and a caller that took it
as its own would refresh a token nobody rejected (C57). Joined callers share one URLSession
task; each caller's cancellation detaches only that caller, and the task is
cancelled when the last caller detaches. A read that a negative-cache entry
covers is answered at once with the cached `NetworkFailure`.

Negative cache: entries for `.rejected` (404, 403, `M_NOT_FOUND`,
`M_FORBIDDEN`, `M_TOO_LARGE`), `.serverUnavailable` and `.protocolViolation`;
never for `.connectivity`, `.rateLimited`, `.authentication`, `.cancelled`.
Backoff 1 min doubling to 6 h per key; 4,096-entry LRU; in memory only (a
restart is a fresh start). A network epoch change (1.3.7) drops entries whose
failure was `.serverUnavailable`, so images re-arm on wake (MEDIA-03).

Remote server breakers (backbone 4.6):

```swift
/// One remote server's breaker state; times on ContinuousClock.
package enum BreakerState: Sendable, Equatable {
    /// Requests flow; consecutive failures so far.
    case closed(consecutiveFailures: Int)
    /// Requests wait until the instant; `level` sets the next open period (30 s × 2^level, max 1 h).
    case open(until: ContinuousClock.Instant, level: Int)
    /// One probe request is admitted; its outcome closes or reopens at level + 1.
    case halfOpen(level: Int)
}

/// The admission answer for one request.
package enum BreakerAdmission: Sendable, Equatable {
    /// Proceed.
    case admitted
    /// Proceed as the single probe.
    case probe
    /// Wait until the instant (cancellable), then ask again.
    case blocked(until: ContinuousClock.Instant)
}
```

Transitions: three consecutive `.connectivity`, `.serverUnavailable` or
`.outcomeUnknown` failures of requests depending on the server open the
breaker; a success closes it; a network epoch change moves `open` to
`halfOpen`. EI reports per-server outcomes from the `failures` map of
`/keys/query` and `/keys/claim` through `RemoteServerBreakers.record(_:)`, and
asks `admission(for:)` before including a server's users in a batch, so a dead
server never turns key queries into a loop (C51, C75).

Rate-limit gate: a 429 sets `pausedUntil[scope, operation] = max(current, now +
delay)` with `delay = clamp(retryAfter ?? 5 s, 1 s, 1 h)`, keyed by the
request's `RequestScope` and its `OperationID`; every request of that operation
for that account in the process waits, and every other operation continues
(BB-A16). Servers limit joins, invites, messages, receipts, media
creation and logins with separate limiters, so pausing by operation follows
the server: "Join all rooms of this space" answered with 429 on `joinRoom`
pauses only further joins, while messages and receipts in other rooms keep
flowing (attack R2-PERFORMANCE-13). An operation the server limits together
with another costs at most one extra 429 before it pauses too. One
`net.rateLimited` signpost event and one `notice` line per pause, not per
request.

#### 1.3.6 Retries

The coordinator retries only reads that ask for it (`retryRead(profile)`),
under `RetryPolicy.decide` (backbone 4.6); side effects are retried by the
intent engine with the same committed bytes, and `/sync` by DC's engine. The
coordinator never chooses a delay of its own; its jitter comes from
`CoordinatorConfiguration.jitter` (`JitterSource.random` in production, a fixed
factor in tests, CR-W13-40). Attempt counters reset on a network epoch change,
on wake and on ownership acquisition, at most once per 60 s (backbone 4.6).

#### 1.3.7 Credentials, connectivity and network epochs

Credentials: before each attempt the coordinator calls
`CredentialSource.current(for:)`. `.token(t, g)` is attached;
`.unavailable(reason)` (Keychain locked, sealing key not yet readable) makes
the request wait for the next credential change, never fail into a sign-in
prompt (C56, C99); `.notSignedIn(stage)` (EI's `CredentialRead`) fails the
request with `.authentication(.notSignedIn)` (requested case, 6.3).
`.token` also carries the token's access (`TokenAccess`, declared in FabricAPI
beside `CredentialRead`; `credentials.access`, EI 1.36). For
a guest token the coordinator applies `GuestAdmission` (1.2.7) before the
attempt: `listed` attaches the token; `anonymous` sends the request with no
`Authorization`; `refused` sends nothing and fails the request at once with
`.rejected(.guestAccessForbidden, status: 403)`, the answer a server that
enforces the module gives, so every caller already handles it, logs a
`fault` naming the operation (a guest profile that reaches it is a defect,
PN 1.3.7) and counts it under the operation in the census's run tally
`net.guestRefusals` (BB 6.4, CR-W13-145), which a test records to prove a
composition refused none (CR-W13-140). Transfers (1.3.8) take their
credentials through the same step.
The rule follows the token, not the lease: the upgrade commits a
member token in one transaction (EI 1.36), and the next request after it
goes out as a member's. A token
rejection calls `tokenRejected(TokenRejection(account, generation: g,
softLogout))` and acts on the returned `CredentialRecovery`: `.retry(with: g2)`
resends the same bytes once with generation `g2 > g`; `.waitForOwner` waits
(cancellable) for a generation above `g` and resends; `.retryLater(failure)`
(requested case) returns the refresh's own transient failure, so the caller's
policy retries later and the next 401 tries again; `.softLoggedOut` and
`.deviceRevoked` (EI's split of the backbone's `.sessionEnded`, EI R1) return
the failure, whose class `sessionEnded` parks work (backbone 5.1). The coordinator never
refreshes, never deletes, and never treats a transport, 5xx or HTML failure of
the token endpoint as a session end (C58).

Connectivity (backbone enum `online`, `pathUnsatisfied`, `serverUnreachable`,
`unknown`), per homeserver:

| From | Input | To |
|------|-------|----|
| any | path unsatisfied | `pathUnsatisfied` |
| `unknown`, `pathUnsatisfied`, `serverUnreachable` | any HTTP answer from the homeserver (2xx, 4xx, 5xx and 429 all prove reachability; a 5xx or a rate limit shows as server trouble, not offline) | `online` |
| `online`, `unknown` | two consecutive `.connectivity` failures with the path satisfied (a connect timeout, a refusal, a reset or a lost answer, a DNS or TLS failure, a first byte past its deadline; never `networkChanged`, Fabric's own cancellation) | `serverUnreachable` |
| `pathUnsatisfied` | path satisfied | `unknown` (not `online` until an answer arrives, STARTUP-10) |

The model publishes only on change. The UI shows "offline" only after 3 s in a
non-`online` state, so a single failed request never flashes a banner (N2).
Each account's lease follows its homeserver's state
(`RuntimeNetwork.connectivity`, `RequestCoordinator.connectivityChanges()`):
`serverUnreachable` makes the account's stream standing `serverUnreachable`,
so every list and timeline reads `offline` and the footer says "Can't reach
example.org · Fabric will keep trying" (1.8.3, DESIGN 3.20.2), until the next
HTTP answer; `pathUnsatisfied`, and the `unknown` after it until the next
answer, make it `noPath` ("Offline · Fabric will reconnect"). The lease reads
these in the order the coordinator published them, so a reconnect's first
answer ends the offline whichever of its two followers (the process's path and
this connectivity) runs ahead. Server trouble is the sync engine's
`SyncHealth.serverTrouble` (three `/sync` answers in a row that were 5xx, rate
limits or a 4xx with no narrower meaning, DC 6.3), shown beside the stream's
freshness, never as offline, the answers right after an outage included
(CR-W13-169).

Network epochs (attacks R1-P11, R2-PERFORMANCE-03, R3-PERFORMANCE-01). `NetworkEpoch` increments
for one of three causes:

```swift
/// Why the network epoch advanced: logged with the epoch, and decides only the debounce (every cause cancels
/// the same reads).
package enum EpochCause: Sendable, Equatable {
    /// The Mac woke. Increments at once; path updates within the next 2 s fold into it.
    case wake
    /// The path went from unsatisfied to satisfied (debounced 2 s).
    case pathRestored
    /// The primary interface changed while the path stayed satisfied (Wi-Fi to Ethernet, a VPN becoming the
    /// default route; debounced 2 s, and a return to the same interface within the burst is no change).
    case primaryInterfaceChanged
}
```

On increment the coordinator cancels every in-flight read issued in an
earlier epoch that has received no response byte, whatever its profile, or
whose bytes stopped more than 5 s ago, and leaves every read that is receiving
bytes to its own idle deadline. One rule
for every request and every cause (attack R3-PERFORMANCE-01): before its first
byte nothing distinguishes a server that is computing (backbone F21) from a
connection that is dead, so no byte-less request is trusted across an epoch,
and the yield follows the same rule (below). Round two exempted `.computed`
requests from `primaryInterfaceChanged` so that a catch-up tuwunel needs 90 s
to build would not be restarted when a VPN comes up 15 s after wake; that
exemption is withdrawn, because it kept a catch-up on a Wi-Fi network whose
upstream had died while Ethernet was plugged in. The cost is bounded and
visible: a cancelled computed request is reissued at once on a new
connection, and the server compute already spent (tuwunel drops an abandoned
request's work with its connection) is lost, at most the time since the
request was sent; path updates within 2 s of a wake fold into the wake epoch,
so the common wake case pays nothing extra. A read that is receiving bytes
keeps running and fails on its own idle deadline if the path is really gone,
so a 40 s download of a catch-up or a 500 MB file is never restarted by a VPN
rekey. Cancelled reads that the
coordinator retries restart at once; the sync engine receives
`.connectivity(.networkChanged)` and reissues immediately. In-flight side
effects are left alone (their outcome is decided by classification). The
coordinator also calls `flush` on both sessions so new requests open new
connections, moves open breakers to half-open, drops `.serverUnavailable`
negative entries, and resets attempt counters at most once per 60 s (backbone
4.6). This is how a stale TCP connection after sleep is never waited on (C52,
DESKTOP-03); the events come from PN's `SystemEvents` stream through the
runtime.

An ownership handover follows the same rule (backbone 3.3, DC 6.3 step 5):
the yielding owner cancels at once every `/sync` request that has received no
response byte, whatever its profile, and finishes a response that is
receiving bytes (download, every segment, the final position), because that
response's compute is already paid (attack R2-PERFORMANCE-03); meanwhile the
UI role works as a reader whose commands the finishing owner imports. The
finishing window is therefore download and apply time, never server compute,
so the UI's owner-only demands (a `visibleGap` page past the cache, a
`/context` fetch, a member-list fetch) wait in the app, shown with the one
typed waiting state of PN 1.3.3 ("Waiting for Fabric's background helper",
rendered while the account's `OwnershipState` is
`observing(.waitingForYield)`), at most that long, and run once as soon as the app owns; they need
no second path through the inbox (attack R3-PERFORMANCE-10). A demand no scroll repeats (a focused event's
`/context`, a jump to date, a thread's first open) answers `ownershipLost` through `LeasePagination`, the timeline
model shows it as waiting (`EventFocus.waitingForOwner`, `DateJump.waitingForOwner`) and asks once more when
`PaginationRequesting.untilOwned()` returns, at the coordinator's change to `owning` (CR-W10-14). The coordinator's
state decides, not its runtime: a lease that is tearing down keeps its runtime until the teardown ends but answers
demands as if another process owned, so ownership that comes, goes and comes back while a link waits sends one
`/context`, after the last change to `owning`.

Stable-path hold: requests of `RateClass.authentication` that refresh tokens
(`refresh`, the OAuth token endpoint with a refresh grant) are admitted only
after the path has been satisfied continuously for 5 s, so a refresh is never
sent into a network that is still associating (EI 1.10, attacks R1-B11, R1-P12).

#### 1.3.8 Transfers

```swift
/// Uploads and downloads with progress (declared in FabricAPI, implemented by FabricNet).
package protocol TransferSender: Sendable {
    /// Streams a staged file to a created media ID; the caller is an intent step (backbone 4.5).
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt
    /// Downloads into a file owned by the caller; resumes with HTTP Range when the server allows it.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID)
        async throws(NetworkFailure) -> DownloadReceipt
}
```

- Upload preflight: the send's `checkLimits` step (DC 12.5) reads
  `ServerFacts.mediaConfig` from the account's stored facts in its transaction;
  when it is `.known(limit)` and the file is larger, the item is blocked
  `fileTooLarge(limit)` and no byte is sent (C91 test), and the composer's
  `MediaPreparer` reads the same stored facts when it prepares a file, so a file
  over the limit is refused before it is staged. When unknown, the server's 413
  gives the terminal failure (CR-W12-86).
- `PUT /upload/{server}/{mediaId}` from the file with `Content-Length`;
  inactivity deadline 60 s, no total limit; outcome unknown resends to the same
  media ID, and `M_CANNOT_OVERWRITE_MEDIA` on Fabric's own ID means done
  (backbone 4.5). Servers that do not recognise `create` get `POST /upload`
  (outcome unknown then may orphan one media object; the event references
  exactly one URI).
- Downloads: `URLSessionDownloadTask` into a temporary file in the caller's
  directory, then atomic rename. When a response carries `Accept-Ranges: bytes`
  and a validator, an interrupted download resumes from URLSession resume data;
  otherwise it restarts (tuwunel has no Range support, E11).
- Progress: `TransferProgressBoard` (a `Mutex`-guarded map plus
  `bufferingNewest(1)` streams) publishes `TransferProgress` at most 10 times a
  second per transfer, keyed by `TransferID` (the owning work plus part: an
  outgoing item's transaction ID, `TransferID.outgoing`, or a media key). The
  same board publishes received-byte counts for every `/sync` request keyed by
  its `RequestTrace`, which the sync engine forwards to the supervisor as
  liveness (backbone 6.4, attack R1-P2). The window's timeline follows each
  uploading echo's two files on the process's board (`UploadProgressSource`,
  adapted by FabricAppRole's `BoardUploadProgress`; CR-W13-162), so the echo's
  `uploading(done, total)` is live: the bytes its row records plus the counts of
  the files the row has not recorded yet (`LiveUploadCounts`). Only the
  uploading process counts; while another process owns the account, the echo
  shows the recorded figure. Progress is never persisted; after a restart the
  UI shows "resuming" until bytes flow.
- Memory is O(chunk): URLSession streams from and to files (MEM-05).

#### 1.3.9 Idle budget and logging

- Steady state with no traffic: the owner has exactly one request in flight
  (the long poll), a non-owner has none; FabricNet has no timer shorter than
  60 s and makes no reachability probe (path state is local, N7).
- One `info` line per completed request: `OperationID`, rate class, status or
  failure case, duration, bytes in and out, `RequestTrace`, attempt number;
  never the URL path (it contains identifiers) and never a header. Retry
  decisions log transitions. `net.request` and `net.transfer` signpost
  intervals carry the operation ID.

### 1.4 Authentication and session at the edge

#### 1.4.1 Division of labour

The backbone puts credential custody, the refresher, the account registry and
the login executor in FabricAccount (EI). This document fixes the protocol
behaviour those components execute and builds the parts ES owns:

| Piece | Target | Owner |
|-------|--------|-------|
| Wire models, `UIAPlanner`, discovery outcomes, `AuthorizationAttempt`, callback parsing, OAuth endpoints | FabricAPI | ES |
| Coordinator side of rejected tokens, generation-tagged requests | FabricNet | ES |
| `CredentialSource` protocol | FabricAPI | ES declares, EI implements |
| Running discovery and sign-in, persisting tokens and profiles, `TokenRefresher`, registry, logout journal | FabricAccount | EI (requirements in 5.2) |
| `WebAuthenticator` protocol | FabricAccount | EI declares, ES implements in FabricUI |
| Sign-in, soft-logout, UIA, account-management and logout UI; `SessionPresentation` | FabricPresentation, FabricUI | ES |

#### 1.4.2 Session as the UI sees it

```swift
/// An account's session state as rendered (derived from EI's credential state and registry stage).
package enum SessionPresentation: Sendable, Equatable {
    /// Signed in; the token works or is being refreshed.
    case active
    /// Secrets cannot be read now (Keychain locked, interaction not allowed). Waiting state with no sign-in
    /// prompt; data untouched (C56, C99).
    case credentialsUnavailable(Unavailability)
    /// `soft_logout: true`, or a definitive refresh failure: re-authenticate as the same user and device,
    /// every sign-in method offered, store and keys kept (A5).
    case softLoggedOut
    /// `M_USER_LOCKED` or `M_USER_SUSPENDED`; only the refused work parks (`accountRestricted`) and resumes when
    /// the restriction lifts, nothing is deleted.
    case restricted(AccountRestriction)
    /// The server destroyed the device (`soft_logout: false`, `invalid_grant` confirmed by `whoami`, refresh
    /// reuse revocation): EI's `retired(.deviceRevoked)`. The store is kept read-only and byte-identical;
    /// "Sign in again" creates a new device whose store salvages the old inbound sessions (EI 1.11); removal
    /// only through the explicit flow (DestructiveConsent).
    case deviceRevoked
    /// EI retired the store for another reason (`retired(let reason)` other than `.deviceRevoked`); kept for
    /// history like `deviceRevoked`, removed only through the explicit flow.
    case retired(RetirementReason)
    /// The logout journal is running (EI); local steps complete without the network.
    case signingOut(LogoutProgress)
    /// Login is still creating the store (EI 1.8).
    case signingIn(CreationStep)
    /// A newer build wrote a stage this build cannot read; this build leaves the account alone (backbone 3.8).
    case unsupportedStage
}
```

A guest account uses the same cases; what each offers differs (1.4.7).

Only `softLoggedOut` and `deviceRevoked` reflect definitive server statements; every transient
condition maps to `active` (with a connectivity banner) or
`credentialsUnavailable`. No state change ever deletes data; removal is a
separate user action whose confirmation constructs the `DestructiveConsent`
(backbone 5.4), never bound to dismissing a dialog (C59).

#### 1.4.3 Sign-in flows

All flows run in the app; the agent never signs in.

Discovery (spec algorithm, `RateClass.authentication`, `TimeoutProfile.discovery`):

1. Parse the input: user ID (server name), server name, or URL (skips step 2).
2. `GET https://<hostname>/.well-known/matrix/client`, where `<hostname>` is
   `ServerName.hostname`, the server name without its port (spec: "Extract the
   hostname from the server name"): a 404 (spec `IGNORE`, whatever its body) or
   a request that got no HTTP answer (DNS, TLS, refused, timeout) means "no
   information" and continues with `https://<server name>`, port included; any
   other non-200 answer (5xx, 429, 403, 401, 400, ...) gives
   `.prompt(.wellKnownUnavailable(failure))` (spec `FAIL_PROMPT`); invalid JSON,
   an empty body or missing `m.homeserver` gives `.prompt(.wellKnownInvalid)`; an
   invalid `base_url` gives `.failed(.baseURLInvalid)`.
3. `GET /versions` on the base URL: failure gives `.failed(.versionsUnreachable)`;
   no supported version gives `.failed(.unsupportedVersions)`.
4. In parallel: `GET /auth_metadata` (404 or `M_UNRECOGNIZED`: legacy only)
   and `GET /login`.
5. Plain `http` to a public host gives `.failed(.insecurePublicHost)`; to
   loopback, private ranges or `.local` it is `HomeserverURL.insecureLocal`
   with a warning (N11).
6. `m.identity_server` in `.well-known` (spec discovery step 6, CR-W2-15): a
   `base_url` that is not an absolute `https` URL (`IdentityServerURL`, 1.2.8)
   gives `.failed(.identityServerInvalid)`; the property without `base_url`
   gives `.prompt(.wellKnownInvalid)`; otherwise `GET
   <base_url>/_matrix/identity/v2` (`DiscoveryRequest.identityStatus`, the
   `pingV2` status check, never `/_matrix/identity/versions`) is sent in
   parallel with `/versions`, and a failure or a non-object answer gives
   `.failed(.identityServerUnreachable(failure))`; a `/versions` failure wins
   over a failed status check. A 200 object keeps
   `IdentityServerChoice.declared(IdentityServerURL)`. Without the property no
   identity request is made. A stored profile whose identity URL is `http` or
   no longer valid still decodes, as `.none`, and logs why.

Only the user's homeserver, its declared authorisation server and the identity
server the user chose or is checking (EI 1.37, which never contacts one before
the user answered the identity question) are ever contacted (A9, STARTUP-04);
the declared identity server's status check above is part of discovery.

Which methods the sheet offers follows from the profile (`SignInOptions`,
CR-W12-45). Fabric is an OAuth 2.0 aware client (spec v1.18 "OAuth 2.0 aware
clients", EI S14):

- `GET /login`'s `m.login.sso` sets `oauth_aware_preferred: true` and
  `/auth_metadata` answered (Matrix Authentication Service in compatibility
  mode; matrix.org): only the OAuth path is offered: Continue in Browser,
  Create Account through `prompt=create` when `prompt_values_supported` lists
  `create`, and Sign in with another device when the metadata has a
  `device_authorization_endpoint`. No password form, legacy single sign-on,
  `POST /register` or guest. The flag is honoured whatever `/versions`
  advertises (matrix.org sends it while listing up to v1.17).
- The flag set and no OAuth metadata: only that `m.login.sso` flow, as the
  spec asks; no password form, `POST /register` or guest, and no way to create
  an account.
- OAuth metadata and legacy flows without the flag: the methods of both APIs,
  since the spec lets a client use either and the session then keeps to the
  API that issued its token, and one way to create an account: the sign-up
  page when the metadata supports `prompt=create`, otherwise the legacy form
  beside the password method.
- Legacy flows only, without the flag: password, single sign-on and the legacy
  form beside the password method.

The sheet renders `SignInOptions.controls`, and the model's entry points check
the same options, so a method the sheet does not show sends nothing; the
re-authentication sheet (1.4.5) uses the same options.

| Method | Sequence |
|--------|----------|
| Password (legacy) | `POST /login` `{type: m.login.password, identifier, password, refresh_token: true, initial_device_display_name}` (every legacy login, the login-token, SSO, registration and same-device ones too, asks for a refresh token, EI 1.9, owner decision 11, CR-W4-14). The one name field takes three forms, which `SignInIdentifier` tells apart (CR-W11-22, CR-W11-29; DESIGN 3.22.5 "Account field"): text starting with `@` is `{type: m.id.user, user}` as typed (a Matrix ID); text with an `@` after its first character is an email address, `{type: m.id.thirdparty, medium: email, address}` with the address trimmed and case-folded (the 3PID appendix's canonical form), since a local part cannot contain `@`; text that reads as a number (`SignInIdentifier.readsAsNumber`: an optional leading `+`, then only digits, spaces, hyphens, dots and parentheses, with at least one digit) is `{type: m.id.phone, country, phone}` with `phone` as typed (trimmed) and `country` the region pop-up's ISO 3166-1 alpha-2 code (`SignInModel.phoneRegion`, which starts at the Mac's region: `SignInComposition(...locale:)` reads `PhoneRegion(locale)` of the locale it is given, the app's `InterfaceParts.locale` through `SignInSurface` (`Locale.autoupdatingCurrent` in production, a fixed one in tests) and a fixed `en_US_POSIX` in the test host, so nothing reads the process's locale; the server parses an international prefix, so `+44 7700 900123` on a US Mac sends `{country: US, phone: "+44 7700 900123"}`); medium `msisdn` is never sent at sign-in; anything else is `m.id.user` as typed. The pop-up shows exactly while `readsAsNumber` holds; a number with no region chosen sends nothing and shows `SignInNotice.phoneRegionNeeded`. A digits-only entry (`12345`, also a valid local part) refused as wrong credentials is `SignInNotice.wrongCredentialsForNumber(UserNameHint)`, whose sentence adds "If 12345 is your user name, enter @12345:example.org instead." with the server name the user typed (its host and port for an address). A 3PID the server does not know answers 403, shown as wrong credentials like a mistyped name (tuwunel answers 400 `M_UNKNOWN` instead, shown as the server's refusal, E18). No server fact gates the third-party forms: they belong to `m.login.password`, offered only when `GET /login` lists it. Response: `access_token`, `refresh_token` and `expires_in_ms` (optional), `device_id`. |
| OAuth authorisation code | 1. Dynamic client registration with the metadata of 1.2.4 at the start of each flow (client-server API "Client registration": a new registration for every sign-in, sign-up, re-authentication and device grant, never a cached `client_id`; re-presenting one attempt stays inside its flow); the client ID is kept in the session's `OAuthSession` (CR-W4-11). 2. Take the device ID the server's earlier attempt kept, or generate one (10 random characters `A-Z`) and keep it until a sign-in on that server finished with it (`SignInDeviceMemory`, `sign-in-devices.json` in the app's folder: an attempt whose code exchange left without a readable answer may have made a session at the server, which the next attempt's same device replaces), and an `AuthorizationAttempt` (state, PKCE S256, scope with the device ID, `response_type=code`, `response_mode=query`, `prompt=create` for sign-up). 3. `WebAuthenticator.authenticate` opens it in `ASWebAuthenticationSession` with the bundle identifier as callback scheme. 4. Parse the callback; a state mismatch is ignored (the session keeps waiting until cancelled). 5. Exchange the code (consuming the attempt) with `grant_type=authorization_code` and the verifier. 6. `GET /account/whoami` confirms user and device. |
| OAuth device grant ("Sign in with another device") | `POST device_authorization_endpoint` with the same scope; show `user_code` and `verification_uri_complete` as text and a QR image (CoreImage `CIQRCodeGenerator`); poll the token endpoint every `interval` seconds (default 5) on ContinuousClock, adding 5 s on `slow_down`, stopping on `expired_token` or `access_denied`. A poll that fails for a reason that can pass polls again (the code is pending for minutes); after a lost or unreadable answer, which may have carried the tokens, a refusal of the code (`invalid_grant`, `expired_token`) or the code's life ending first ends the grant as `finishUncertain`, and the device is kept as for the code grant. |
| Legacy SSO | Each identity provider button carries the provider's own picture when its `icon` is set (owner decision 16, answer 1; DESIGN 3.22.5; CR-W11-29): once the methods page is open `SignInModel` fetches each icon once per server while the sheet is open (`SignInBackend.identityProviderIcon`, `SignInFlows` through `MediaLocator.identityProviderIcon`: a 32 by 32 pixel scaled thumbnail from the deprecated unauthenticated `GET /_matrix/media/v3/thumbnail` in the anonymous scope, never an authenticated endpoint without a token, as `sso_login_flow.yaml` tells clients), bounded to 5 s on the sheet's clock, decodes it with `ImageDecoder`, and exposes `SignInOptions.picture(of:)`: `.fetching` and `.nameAlone` draw the name alone, `.picture` leads it; a failed, empty or undecodable fetch or a timeout is `.nameAlone`, and `brand` is never read. Sign-in: `ASWebAuthenticationSession` on `/login/sso/redirect[/{idpId}]?redirectUrl=<bundle id>:/sso/callback?attempt=<id>` (the same single scheme as OAuth, which EI 1.9 uses too; 6.1 O3), where `<id>` is a fresh single-use `SSOAttemptIdentifier` (32 URL-safe random characters) of each attempt (sign-in, sign-up, SSO re-authentication; `sso_login.md` security considerations 1 and 2). `SSOCallback.loginToken` takes a callback only on exactly the SSO callback path with exactly one `attempt` equal to the waiting attempt's and exactly one non-empty `loginToken`; any other callback (an unsolicited URL another process or page opens, a replay of an earlier attempt's) is ignored and the sheet opens again, at most three times in all, like a `state` mismatch of the code grant, then the attempt ends as `callbackInvalid`. Only the accepted callback's `loginToken` goes to `POST /login {type: m.login.token}` (CR-W4-11). |
| Sign-in code (a token from another signed-in device) | Offered only when `GET /login` lists `m.login.token` with `get_login_token: true` and no flow carries `oauth_aware_preferred: true` (an OAuth 2.0 aware client then takes only the OAuth path, EI S14) (`SignInOptions.acceptsSignInCode`, `login.yaml`; without it no code is ever sent). `SignInModel.signIn(code:)` trims the pasted code and runs `POST /login {type: m.login.token, token}` (`SignInBackend.signIn(loginToken:on:deviceName:)`, which `SignInFlows` already has) as `SignInWork.signInCode`, ending in `signedIn` like any method; a refused code (`M_FORBIDDEN`: mistyped, used or expired) is `SignInNotice.signInCodeRejected`. The code comes from Settings › Accounts' "Sign in another device" on a signed-in device (1.8.11). The headless parts are W12.1's (CR-W11-23); the page is W14.11's. |
| Registration | One way per server (`SignInOptions.accountCreation`, CR-W12-45): OAuth when the metadata supports `prompt=create`, otherwise legacy beside the password method, never legacy where `m.login.sso` sets `oauth_aware_preferred`. The legacy route is gated by the registration probe (DESIGN 3.22.5 route 3, CR-W11-29): a page whose route is the legacy form (`SignInOptions.probesRegistration`) sends `POST /register` with the body `{}`, no `kind`, no `auth` and no access token (`RegistrationProbe`, `SignInBackend.probeRegistration`) beside the reset probe once discovery has answered, so after `GET /login` and `GET /auth_metadata`, and step 1 waits for both. A 401 with `flows` is `RegistrationAvailability.offered(RegistrationOffer)` with those flows; a 403, a 401 without flows, a 2xx or any other 4xx is `.notOffered` and Create Account… is not drawn; a temporary answer follows the reset probe's rule (`ProbeDelay`, shared: retries after `retry_after_ms` or 5 s for a 429, after 5, 15 and 45 s otherwise, offline when the network returns; `.checking` while it waits, `.didNotAnswer` after three), and the form is handed over (`requestRegistration`) only while it is `.offered`. A definitive answer is kept per server while the sheet is open. When both probes wait, `SignInOptions.probeLines` holds one `.checking` line under Create Account… and none under Forgot Password?; otherwise each waiting or given-up probe has its own line. OAuth: authorisation code with `prompt=create`. Legacy: `POST /register` with `refresh_token: true` (EI 1.9) driven by the UIA planner (registration token, terms, email, phone number with the code of its text message and Resend Code, dummy, fallback pages; terms are accepted policy by policy, and invalid terms parameters end the registration with `SignInNotice.registrationAbandoned(.invalidParameters(.terms(_)))`, 1.2.3, 1.4.5); the sign-up form checks each registration token the user types with `GET /register/m.login.registration_token/validity` first and asks again at once for one the server calls invalid, sending it anyway when the check itself fails (the stage decides). The form registers on the `ValidationHosts` of the discovered profile (`SignInOptions.validationHosts`: the homeserver, its declared identity server and its issuer), the only hosts its phone code may go to: a `submit_url` that is malformed or names another host (plain `http` is admitted only to the local insecure homeserver itself) opens the phone stage's fallback page and nothing is sent there, and the code, a `ValidationCode` sent exactly as typed, goes through `ValidationTokens.submit(token:for:hosts:trace:)`, which checks the host again before it sends (EI 1.9, CR-W4-13). Before any request the form judges the password with the one strength rule, `PasswordStrength` (FabricAccount; the spec's SHOULD: a lowercase letter, an uppercase letter, a number and a symbol, at least 8 characters, judged by Unicode properties and counted in characters), after an empty name and an empty password and before a differing confirmation: a weak password is `RegistrationProblem.passwordWeak` naming exactly the unmet requirements, and nothing is sent. Only a `StrongPassword` can be registered (`SignInFlows.register`, `SignInBackend.register`). A server whose own policy still refuses it answers `M_WEAK_PASSWORD`, which ends as `SignInFailure.weakPassword` and returns the form to `filling(.failed(.weakPassword))` with its own sentence, not the generic refusal (CR-W11-22). |
| Guest | Offered on the method page beside registration when the server's legacy registration may be used (no `m.login.sso` with `oauth_aware_preferred`, EI S14) and the server advertises v1.2 or later (EI 1.36). `POST /register?kind=guest` with only `initial_device_display_name` (`SignInFlows.signInAsGuest`, CR-W12-16); a refusal (`M_GUEST_ACCESS_FORBIDDEN`, `M_FORBIDDEN`) is `methodNotOffered` and the page says the server does not allow guests. The `GuestSession` becomes a stored guest account (`AccountGrant.guest`, EI 1.36); an optional name typed on the page is queued in the store's creation transaction as an `edge.profileEdit` intent (`set` of `displayname`, the account-security lane's existing profile writer, 3.2) and set as the display name once the account's owner runs. The headless parts are W12.4's and the pages W14.11's: `SignInOptions.guest` (from the discovery profile's versions and flows) decides whether the method page offers it, `SignInModel.continueAsGuest(name:)` runs it as `SignInWork.guest` and ends in `signedIn` like any method, `SignInBackend` gains `signInAsGuest(on:deviceName:)` (`SignInFlows` conforms already) and `AccountCompleting` takes an `AccountGrant`; a member sign-in whose user and homeserver are those of a stored `active` or `softLoggedOut` guest completes as `replacingGuest`, which retires that guest when the new row becomes `active` (EI 1.9). |
| Forgot password (legacy) | Offered on the method page exactly when the reset probe finds it (`SignInOptions.passwordReset`, decision 15, DESIGN 3.22, CR-W5-15). A page that shows the password method (`SignInOptions.password`) sends the probe once discovery has answered: `POST /account/password` with only a fresh 32-character random `new_password` (the schema requires the member; upper and lower case, a digit and a symbol), no `auth` and no access token (`PasswordReset.probe`). A 401 whose flows hold `m.login.email.identity` or `m.login.msisdn` as a flow of its own offers the reset by those media (`ResetMedia`, which the reset page's field follows); a 401 without them or without flows, a 403, a 2xx or any other 4xx offers none, and a 400 refusing the body (`M_BAD_JSON`, `M_NOT_JSON`, `M_MISSING_PARAM`, `M_WEAK_PASSWORD`) offers none and is logged as a fault. Step 1 waits for the probe, at most 5 s; a temporary answer (429, 5xx, a lost connection, the 5 s timeout, offline) shows the link disabled (`checking`) and `SignInModel` sends the probe again after the server's delay (5 s without one) for a 429, after 5, 15 and 45 s otherwise, and offline as soon as the network returns (`waitForPath`); after three temporary retries the link stays disabled (`didNotAnswer`) until the server is looked up again. A definitive answer is kept per server while the sheet is open, so Back and Continue send no second probe, and a later answer updates the page the user is on, even during a sign-in attempt. An OAuth-only page has no password method and is never probed; tuwunel answers the probe 401 `M_MISSING_TOKEN` without flows, so it offers no reset. `SignInModel.makePasswordReset()` gives the sheet's `PasswordResetModel` over the same `SignInBackend` (`SignInFlows` runs EI's `PasswordReset`, CR-W5-14): 1. `POST /account/password/{email,msisdn}/requestToken` without a token (`M_THREEPID_NOT_FOUND`, `M_THREEPID_DENIED` and an unserved medium are typed answers). 2. When the answer names a `submit_url` (always for a phone) the user types the code and Fabric POSTs `{sid, client_secret, token}` there, the code unmodified and at most 255 code points, without an access token, and only to an `https` URL on the homeserver, its declared identity server or its authorisation server, or to a local insecure homeserver's own `http` address (`ValidationTokens.submit(token:for:hosts:trace:)`, CR-W5-13); any other host is refused without a request; without `submit_url` the user follows the link. 3. The unauthenticated `POST /account/password` with `new_password` (a `StrongPassword`: the reset page judges it with the registration's `PasswordStrength` rule first and names a shortfall without sending, CR-W11-22) and `logout_devices` (the user's choice, the spec default `true`) learns the UIA session, then answers `m.login.email.identity` or `m.login.msisdn` alone with `threepid_creds {sid, client_secret}`; a server still wanting the stage (`M_UNAUTHORIZED`) means "follow the link, then try again" with the same session and no new token; `M_WEAK_PASSWORD`, `M_THREEPID_NOT_FOUND` and a server without that flow or refusing a signed-out change (`M_MISSING_TOKEN`, `M_FORBIDDEN`; tuwunel answers 403 `M_FORBIDDEN`) are typed outcomes. The reset stores no credential and never signs in: the user signs in with the new password. |
| Guest upgrade | From the guest account (1.4.7): `POST /register` with `guest_access_token`, `username` = the guest's localpart, the new password and `device_id` = the guest's device, through the same UIA planner as registration; EI's `GuestUpgrade` runs it as its journal and returns a `GuestUpgradeOutcome` (EI 1.36). It has no phone token request of its own, so its phone stage completes in the stage's fallback page and it posts no validation code anywhere (EI 1.9). The upgrade sheet (W14.11) judges the new password with `PasswordStrength` before anything is sent and maps `M_WEAK_PASSWORD` to its weak-password notice, as registration does (CR-W11-22); `GuestUpgrade.attempt` itself takes the `Passphrase` the sheet passed. |

Store creation after the first successful sign-in is EI's and DC's (backbone
2.6, Law 10); the UI reads the store from its first committed skeleton
segment: each segment commits whole rooms with their summaries (backbone 2.2),
so the room list renders them as they commit, most active first, with the
`catchingUp` freshness state and a "Loading rooms" line until the store reports
`initialized`. The first segment commits only after the whole skeleton was
computed, received and indexed (1.10, ES-B18), so this shortens only the apply
time of later segments (attacks R2-PERFORMANCE-09, R3-PERFORMANCE-05). Notifications are not affected:
the skeleton is behind every room's horizon (PN 1.7.3).

#### 1.4.4 Token refresh and rejected tokens

The order EI's `TokenRefresher` follows (EI 1.10 is the contract; only the
owner refreshes, backbone 3.4, so at most one refresh is in flight across
processes). Tokens live only in the sealed `credentials` row of the account
store and are rotated in one fenced transaction; nothing about tokens is ever
written to the Keychain, so there is no two-store update to tear (attack
R1-IC-14):

```
coordinator: request with generation g ─▶ 401 M_UNKNOWN_TOKEN
coordinator ─▶ CredentialSource.tokenRejected(g)
  owner:
    1. fenced read of the credentials row; generation > g ─▶ .retry(current)
    2. commit refresh_state = inFlight; wait for a stable path (1.3.7); refresh:
       POST /v3/refresh {refresh_token} or token endpoint grant_type=refresh_token (OAuth)
         transport, 5xx, HTML ─▶ .retryLater(failure); session unchanged
         outcome unknown ─▶ retry the same refresh token at once while the path stays satisfied
         M_UNKNOWN_TOKEN soft_logout:true ─▶ .softLoggedOut (data kept)
         invalid_grant, or M_UNKNOWN_TOKEN soft_logout:false, confirmed by whoami ─▶ .deviceRevoked (data kept)
    3. new pair, generation g+1, refresh_state = idle and the schedule (refresh_due_at, expires_at on the
       homeserver clock from the token response's Date header) committed in one fenced, power-safe transaction
    4. only now ─▶ .retry(g+1); the new access token is used for the first time after step 3
  reader (not owner): ─▶ .waitForOwner; resumes when the generation changes
  next owner after a crash, kill or yield with refresh_state = inFlight: replays step 2 first, before sync
```

Persisting before first use matters because the spec keeps the old refresh
token valid until the new pair is used, so a crash between steps 2 and 3
repeats the refresh harmlessly. tuwunel narrows that window to
`refresh_token_reuse_grace` (15 s by default, E12); the persisted `inFlight`
state makes the next owner replay within seconds, inside the window. A replay
outside it is answered as a reused token and the device is revoked; Fabric then
shows `deviceRevoked` with every byte of store and Keychain intact (the test
runs with grace 0 to make this deterministic, 4.4). Proactive refresh happens
at half the token's lifetime at a quiet moment, never as the first request
after a wake or an acquisition and never around sleep or a path change (EI
1.10). The half-life instant is persisted as a `ServerInstant`
(`credentials.refresh_due_at`), so the owner that acts on it need not be the
process that received the token: an agent that took over after the app quit
refreshes on schedule, and a wake-time refresh happens only when the Mac slept
through the whole lifetime (attack R2-PERFORMANCE-06). The coordinator's part
is `Received.serverDate` on the token response and the stable-path hold.

Offline start with an expired token: launch renders from the store and makes
no request before the first frame; requests wait for a satisfied path; the
first 401 after the network returns triggers one refresh after the stable-path
hold; the session and the device ID are unchanged (C58 test).

#### 1.4.5 Soft logout, restriction, UIA, account management

- `softLoggedOut`: sync and intents park (`ParkReason.signedOut`); the banner
  and the sheet offer the methods the sign-in sheet would offer on the server
  (`SignInOptions` of a fresh discovery, 1.4.3: password, OAuth, SSO, and only
  OAuth where `m.login.sso` sets `oauth_aware_preferred`, CR-W12-45),
  each constrained to the same user ID and device ID (legacy: `/login` with
  `device_id`; OAuth: the scope token `urn:matrix:client:device:<same id>`).
  Store, Olm account and sync position are reused, so old messages keep
  decrypting and sync resumes from the stored `since` (A5); EI's continuity
  check (own `/keys/query` lists this device with identical keys) runs before
  parked work resumes (EI 1.11).
- `restricted`: a banner names the restriction; `M_USER_LOCKED` cannot be
  cleared by re-authentication (spec v1.12), so no sign-in is offered. Each
  refused intent parks on its own (`accountRestricted`, backbone 5.1); the
  rest of the account's work goes on, and the user may retry a parked item.
  The account's `AccountRestrictionWatch` (the runtime's
  `AccountRuntime.restrictions`, fed by every authenticated request of the
  account through `AccountSender`, and by its uploads and downloads through
  `AccountTransfers`) publishes `restricted(account, kind)` when
  the server refuses a request with a restriction and `lifted(account)` when
  it is proven lifted (CR-W0-17, CR-W0-18): a lock by the first
  authenticated request begun after it that is answered (the sync engine
  keeps polling at the maintenance profile); a suspension only by a later
  answer to a request of a kind it refused (`AccountRequestKind`: the
  operation and its path parameters bar the transaction ID, so a send into
  another room or of another event type proves nothing), begun after that
  refusal: the owner's probe, which reopens the oldest restricted park at the
  owner's start and once per maintenance cap, the user's retry of a parked
  item, or the user doing the action again, parked item deleted or nothing
  parked at all. Either lift wakes the owner's `RestrictionReleaseLoop`,
  which reopens every restricted park. A `/sync` that succeeds never clears a
  suspension, which lets reading go on. Every watch also signals into the
  process's `RestrictionReports` (`RuntimeEnvironment.restrictions`), with the
  server's reason (the error's `error` text). In both roles the process
  runtime's `StoredLocks` keeps each lock with its reason in the registry
  (`account_lock`, EI 1.5; a suspension is never stored, its parked intents
  are its record), and an owner's watch starts locked from a stored lock, so
  its first answered request clears it. The app composition holds one
  `RestrictionBoard` (`AppProcess.restrictions`), started before the first
  frame from the stored locks and following the reports while the runtime
  runs; every `SessionModel` and `AccountHealthBanner` reads it through
  `RegistrySessionFacts`, which falls back to the registry's stored lock for an
  account the board has no report of (CR-W12-72). A Settings operation the
  server refuses for a restriction ends parked `accountRestricted`;
  `OwnerOperations` removes it (`IntentControl.dismiss`) so it no longer heads
  `.serial(.accountSecurity)`, and the security and sessions panes end it as
  `.failed(.accountRestricted(kind))`, the kind read from the owner's watch
  (`RestrictionReading`); an identity operation stays parked so its journal
  resumes when the restriction lifts.
- UIA in operations (device deletion, password change, deactivation, 3PID
  changes, cross-signing upload): the parked intent's `UIAProgress` drives a
  sheet from `UIANextStep` (`InteractiveAuthPrompt`, planning with
  `SupportedAuthStages.parkedOperation`); the sheet never spins without a typed
  outcome (A10, Law 15). A browser step (`m.oauth`, `m.login.sso`,
  `m.login.recaptcha`, the phone stage's and any unknown type's fallback page)
  is answered in two steps (DESIGN 3.22.12): Continue in Browser
  (`UIAAnswer.openBrowserPage`) makes `OwnerOperations` open the `m.oauth` `url`
  or `/_matrix/client/v3/auth/<type>/fallback/web?session=` through its
  `BrowserPageOpener` (the window's default-browser opener, which an off-screen
  window records in its `SurfaceRecorder`) and ask again with the request's
  `browser` at `.opened`; Done (`.browserFinished`) replies with `auth:
  {session}` alone. If the server answers with the same stage still to do, the
  step is asked again as `.unconfirmed` ("The server hasn't confirmed yet.").
  `follow` asks every challenge the intent parks with after a submitted
  answer, an identical one included, so a second wrong password or an
  unconfirmed browser step is asked again instead of waited on. A challenge
  the sheet can never finish (`InteractiveAuthPrompt.impasse`: `unsupported`,
  `invalidParameters`, or an automatic stage the server asks for again without
  progress) is not asked: the intent is cancelled and the run ends
  `OperationIntentEnd.authenticationUnavailable(UIAImpasse)`, which the panes
  show as `ConnectionNotice.authenticationUnavailable` (CR-W12-87).
- The terms stage (`m.login.terms`, CR-W2-13): `UIAStageModel` shows it as
  `UIAStageState.acceptingTerms(TermsAcceptance)`, a checkbox per policy
  labelled with a link to the policy's translation in the user's languages
  (`setAccepted(_:_:)`, `acceptedPolicies`); `acceptTerms()` answers only when
  `canAcceptTerms` (every listed policy ticked), and the ticks start empty for
  each request, a re-ask after a rejection included. The answer is the `auth`
  object of the stage type and the session alone.
- Account management on OAuth servers: menu items open
  `account_management_uri?action=<AccountManagementAction>[&device_id=]` in the
  default browser (`NSWorkspace.open`). The sessions list and Rename stay
  native (`device_management.md`); another device's sign-out is never sent
  (`device_management.yaml`'s MUST NOT) and is the account page's link with the
  first listed of `org.matrix.device_delete` and `org.matrix.device_view` (both
  with `device_id`) and `org.matrix.devices_list`, or withheld when the page
  lists none of them or there is no page (`SessionsModel.signOutRoute(for:)`
  over `AccountManagementPolicy.deviceSignOut`, CR-W11-28); while the server's
  kind cannot be read nothing is signed out. A rename is read back with
  `GET /devices/{deviceId}` and the row shows the server's answer.
- Which account actions are offered (owner decision 15): EI's
  `AccountManagementPolicy` over the stored facts of 1.2.5 (EI 1.34,
  CR-W5-12, CR-W11-28) answers the password change, contact changes, binding,
  deactivation, sign out everywhere and another device's sign-out as native,
  unavailable with a reason, or the account page's link (`org.matrix.profile`
  or the page itself for the password and contacts; `org.matrix.account_deactivate`
  only when listed; sign out everywhere never on OAuth, CR-W14-25; a device by
  the first listed device action), whether a deactivation may carry `erase`
  (v1.10), and each profile field as
  editable (removal from v1.16) or managed by the server; the settings read it
  through `AccountSettings.serverPermissions`, and the account operations
  enforce it before sending, so a request the server withholds ends
  `notPermittedByServer` without leaving.

#### 1.4.6 The web authenticator

`SystemWebAuthenticator` (`@MainActor`, FabricUI) implements EI's
`WebAuthenticator` with `ASWebAuthenticationSession(url:callback:
.customScheme(<bundle id>))` for callback requests, the key window as
presentation anchor and `prefersEphemeralWebBrowserSession = false`;
`.userDismissal` requests (UIA fallback and `m.oauth` pages) use the same
session and complete when the user closes it. A callback that reaches
`application(_:open:)` instead (the scheme is also declared in the bundle) is
handed to the pending session or ignored. One session at a time (a second
request fails `.alreadyInProgress`); `canceledLogin` maps to
`.cancelledByUser`; anything else maps to a typed failure shown in the sheet.
`AuthenticationServices` is imported only here (G5). Its behaviour in the
signed bundle (Apple Development certificate, 1.12) is acceptance test ES-S1 of
the bundle suite (4.3).

#### 1.4.7 Guest accounts at the edge

A guest account (EI 1.36, owner decision 13) appears in the window and in
Settings like any account, marked as a guest. Every view model that offers an
action asks the account's capabilities, so a guest is never offered an action
whose request the module does not list:

```swift
/// What one account may do (FabricPresentation): derived from its registry row's access and the server's facts.
package struct AccountCapabilities: Sendable, Equatable {
    /// The capabilities of an account of `access`, whose account actions follow `policy` (CR-W5-18).
    package init(access: AccountAccess, versions: Knowledge<SupportedVersions>, policy: AccountManagementPolicy)
    /// Whether `action` is offered, or why not.
    package func availability(of action: AccountAction) -> ActionAvailability
}

/// Why an action is or is not offered.
package enum ActionAvailability: Sendable, Equatable {
    /// Offered.
    case offered
    /// Offered only to a full account; the surface explains it and offers "Create Account…".
    case needsFullAccount
    /// The account's server does not let Fabric do it; the control is not shown (owner decision 15, CR-W5-18).
    case notOfferedByServer(ServerRefusal)
}
```

`AccountAction` has one case per row below. A member's capabilities offer
everything the server's facts allow: the display name and its removal, the
profile photo, the password, contact addresses, signing out everywhere and
deactivation follow EI's `AccountManagementPolicy` over the stored facts
(`ActionAvailability.notOfferedByServer(ServerRefusal)` when the server manages
the field, withholds the capability or sends the action to its OAuth account
page; the control is then not drawn, owner decision 15), and every other action
is offered. A guest's follow this table (the spec reason in each row is EI
S12's list), and what the table offers is then checked against the same policy,
so a guest whose server manages `displayname` is offered neither the name nor
its removal, and removal follows the field's editability rather than the version
alone (CR-W5-18). While the facts are unread the policy withholds nothing; the
operations ask it again before any request.

| Area | Offered to a guest | Needs a full account |
|------|--------------------|----------------------|
| Messages | text, replies, threads, edits and location in an unencrypted room on every version (all `m.room.message`); reactions, polls, stickers from room packs and every send in an encrypted room, text included (`m.room.encrypted`), on servers that advertise v1.2 or later (`guest_access.md`: guests may send event types other than `m.room.message` only from v1.2; CR-W12-74); redaction on servers that advertise v1.18 or later (EI S13) | photos, files, voice messages and every other upload; reactions, polls, stickers and any send in an encrypted room on servers before v1.2; redaction on older servers; reports |
| Conversations | joining a room whose guest access is `can_join` (or not yet known) from a link, an alias, a preview or the directory; accepting an invite, whose room's guest access is usually unknown (below); joining the room that replaced an upgraded one (DC 9.10); previews and peeking of world-readable rooms; leaving; declining an invite; inviting, removing, banning and unbanning people (accepting and declining someone's request to join, cancelling an invitation) as power levels allow, through the listed state write (`PUT /state/m.room.member/{userId}`, EI S12, DC 9.10), on servers that advertise v1.2 or later, where `guest_access.md` lists the state write (CR-W12-74) | inviting, removing, banning and unbanning on servers before v1.2; New Message, New Room, starting a direct chat, asking to join (knock), forgetting a room |
| Room settings | name, topic, join rules, history visibility, guest access (turning it off asks first, below), encryption, pins, power levels and roles, the server ACL and the policy server, removing the room photo (a state write without an upload), a room pack's removals and renames (an edit that adds no image) and a name in one conversation (`/myroomnick`), as power levels allow, on servers that advertise v1.2 or later (each is `PUT /rooms/{roomId}/state`, listed for guests from v1.2; CR-W12-74) | every room setting, and a name in one conversation (`/myroomnick`, the own `m.room.member` event), on servers before v1.2; setting a room photo (an upload), addresses and directory visibility (the directory routes are not listed), room upgrade |
| Organising | mark as read and as unread (kept on the Mac, DC 9.10) | favourites and low priority (tags), per-room notification levels, blocking people |
| Finding | local search, the public directory list and people's profiles where the server answers them without a token, jump to an event | server search, directory search terms, the user directory, space browsing, mutual rooms, third-party networks, jump to a date |
| Calls | calls in two-member rooms, without a relay: a guest never asks for TURN credentials, so only direct paths connect; placing, answering and declining on servers that advertise v1.2 or later, since the `m.call.*` events (invite, answer, reject, hangup) are not `m.room.message` (CR-W12-74). Before v1.2, or while the server's versions are not known, an incoming call is not presented: no ring, ring mirror, call window, Join, Answer or Decline; the notification is a silent "Call from" (PN 1.9) and the timeline shows the call | calls on servers before v1.2, placed or answered |
| Account | setting the display name, and removing it on servers that advertise v1.16 or later (1.2.7); the device list and renaming this Mac, key export and import, "Show when I'm online" (`set_presence` on `/sync`), verifying another person's device by comparing emoji, answered when asked or started from the person's card in any room the guest shares with them, in their direct chat when the guest has joined one and otherwise by message to their devices, never as a request posted in a group room (the trust stays on this Mac until an upgrade signs it with the account's new user-signing key, EI 1.24, 1.36) | removing the display name on older servers; profile photo, other profile fields, removing other devices, password, contact addresses, signing out everywhere, deactivation, cross-signing (a verified identity other devices can trust), recovery and key backup, pushers, integrations and widgets (OpenID) |
| Settings | "Notifications on this Mac", notification privacy, background delivery, appearance, media, storage | read receipts and typing notifications (never sent by a guest), link previews (`preview_url` is not on the list, so a guest's rooms show none, 1.5.8), keywords and every push-rule choice, invitation permissions, blocked people |

One account and room fact (CR-W12-74). `AccountCapabilities.availability(of:in:)` (FabricPresentation,
`RoomActionAvailability.swift`) answers an action for one room's encryption (`CapabilityEncryption`, DC 9.4, as
`RoomCapabilities` carries it): in an encrypted room every message event goes out as `m.room.encrypted`, so a guest's
text, replies, edits and location there need v1.2 (`AccountAction.sendInEncryptedRoom`, whose sentence the explanation
sheet shows), while in an unencrypted room they stay offered on every version. While the encryption is unknown, an
action whose two readings agree follows them and one whose readings differ is `notYetKnown` (DESIGN 3.8.5, CR-W14-20):
the composer sends and the server decides, and Reply, Reply in Thread and Edit stay in the message menu, as they do
while the power levels are unknown. The composer, the message menu and hover bar (`TimelineRowAction.available`),
the composer's room commands (`SlashCommandGate`, 1.8.6 rule 10), Details' Invite, Room Settings
(`RoomSettingsModel.changeAvailability`: read-only and saving nothing while `changeRoomSettings` is not offered) and
the calls (`AccountCalls`, which places no call and sends nothing while `placeCall` is not offered, and the Room
menu's call commands) read this one fact. Incoming calls read it too: `CallIntake` hands the registry an invite only
when the account calls' admission (`AccountCalls.inviteAdmission`) answers `answerable`, so an account not offered
`placeCall` has no session to ring, show or answer and the refusal is the launch milestone `callNotOffered`; a
notification's Answer or Decline (`AccountCalls.handle`) reads no invite and sends nothing then, the room being shown
as for any notification. The owner's ledger, which has no `LiveCapabilities`, reads the same rule from the account
store's server facts (`AccessProfile.incomingCalls`, PN 1.9 "Calls not offered"), so the agent never rings such an
account with Answer and Decline.

How the surfaces show it. Context menus and the message menu leave out a
guest's `needsFullAccount` items, as Apple's apps leave out what does not
apply. Where a guest reaches for one through a control that is always there
(the composer's Add button, a dropped file, ⌘N), Fabric shows one
explanation sheet with a sentence for that action ("Guest accounts can't
send photos or files."), Create Account… and Not Now. Settings rows that
need a full account are left out, never drawn disabled, since being a guest
is not a temporary state (owner decision 15): in the guest's own Accounts
form, and in every pane the accounts share (General only when every account
is a guest, since its rows are app-wide; Notifications and Privacy &
Security when their Account: pop-up shows the guest), with one line of
secondary text per pane where the first left-out row would be (DESIGN 3.24
"Guests", 3.24.1, CR-W14-27).
When several accounts are open, the New Message "From" pop-up lists only
full accounts. A verification request someone sends a guest
notifies exactly as a member's does (PN 1.3.7): the same title, body and
Verify action, with nothing marking the account as a guest.

Sign-in. The guest page (from "Continue as Guest…" among the method page's
uncommon ways in, 1.4.3, DESIGN.md 3.22) says what a guest is in two
sentences: it can read and join rooms that allow guests without a password,
and it lives only on this Mac and cannot be signed into again once removed.
It has an optional Name field and Continue. The first
run that follows shows only Get Notified (DESIGN 3.23): there is no device to
verify and no recovery to set up.

Accounts pane. A guest's row reads "Guest" under its name. Its form has
Create Account… (the upgrade sheet), the display name and this Mac's device
name, and Remove Guest Account…, which is disabled with the help text
"Creating your account…" while an upgrade attempt or its recovery runs (EI
1.36). Removal's confirmation names the loss: the guest account cannot be
signed into again. While an upgrade is unresolved (the store holds a
`guest_upgrade` row and no `active` account replaces the guest, EI 1.36;
every `softLoggedOut(.upgradeInterrupted)` guest holds one, and so does an
`active` guest whose attempt ended with its outcome unknown, offline for
example) that sentence may be false, since the server may already
have created the account with the password the user chose (EI 1.36), so its
confirmation says instead: "If <server> already created your account, you can
still sign in as <user ID> with the password you chose. Otherwise this guest
account can't be signed into again." An `active` guest without such a row has
a "Leave conversations" checkbox, on by default, with the line "Other people
will see that you left." Kept on, the journal leaves every room and declines
every invite after the local wipe, so peers stop sharing messages with a
device that will never return; turned off, the guest stays in its rooms on
the server, as before. A guest whose upgrade is unresolved gets no checkbox
and leaves nothing: its token may already be the full account's, and a leave
would take that account out of the room (EI 1.11). When the server had in fact
finished the upgrade on another device, confirming finishes it instead of
removing anything (EI 1.36, "Removal during an upgrade"): the sheet closes,
Settings shows the new account, and the guest's data appears under "Old
session data". The confirmation builds the `DestructiveConsent`
(backbone 5.4); the journal never sends `/logout` (EI 1.11).

Old session data. A guest that a full account on this Mac replaced (an
upgrade onto another device, or the guest's user signing in again, EI 1.9,
1.36) is no longer a guest account of its own: Settings › Accounts lists it
under that account's "Old session data" as "Old guest session", with Remove…
and nothing else.
Its confirmation reads "This removes the old guest session's data from this
Mac. Your account <user ID> is not affected.", lists the keys at risk as any
retired store's does (EI 1.11), and has no checkbox; no new-device row is
resolved and nothing is sent. Its device appears among the account's own
sessions as an old session of this Mac, offered for removal once with Remove
and Not Now (`retiredSessionsOffered`, EI 1.12): Remove signs it out with the
account's password (`account.deleteDevices`), and either answer is recorded
through `edge.deviceManagement`'s `answerOldSessions` action, so the offer is
not repeated. The same offer follows any "Sign In Again" after a revoked
device (EI 1.11).

Upgrade sheet. A sheet on the main window: "Create an Account", one sentence
that the conversations stay and that the Matrix ID stays
`@<localpart>:<server>`, New Password and Verify, Continue; then the server's
UIA stages in the same sheet (registration token, terms, email, fallback
page). It ends on the outcome of EI 1.36:

| `GuestUpgradeOutcome` | The sheet shows |
|-----------------------|-----------------|
| `upgraded` | "Your account is ready." Then the first-run pages a new sign-in shows (Verify This Mac only with other devices, Keep Your Messages Safe); the sheet keeps the password in memory until it closes, for a cross-signing upload that asks for it |
| `upgradedOnNewDevice` | the same, and a line that this Mac signed in again as a new session; the conversations, read positions and direct chats carry over (DC 9.10), and the old session appears under "Old session data" for removal |
| `separateAccount` | "<server> created a new account, <user ID>, instead of upgrading this guest account. Both are now on this Mac." |
| `notOffered` | "<server> can't turn guest accounts into full accounts." with Create New Account… (the registration window for the same server; the guest stays until the user removes it) and Cancel |
| `notUpgraded`, `failed` | the failure's sentence, with Try Again |
| the continuity check failed (EI 1.36 step 4) | "Your account is ready, but this Mac needs to sign in again." with Sign In…, the password sign-in of a new session (the old store's history is salvaged, EI 1.11) |

Sessions that end. A guest's `softLoggedOut` and `retired` states offer only
removal, because nothing can sign a guest in again. `softLoggedOut` with cause
`upgradeInterrupted` offers the same-device password sign-in instead (EI
1.36), worded "Finish creating your account: sign in with the password you
chose." A refused password asks again in the same sheet, and Remove Guest
Account… stays beside it, since the upgrade may never have reached the
server. A user who signs in through Add Account as the guest's user instead
(with the password chosen in the upgrade sheet) gets a new session of the
full account, which replaces the guest in one step (EI 1.9): the guest
becomes old session data, its keys and held read positions carry over, and
the two never run side by side.

Invitations, removals and bans. They use the same sheets and menu items as a
member's and go through the state write (DC 9.10). An invite shows as sent
once its member event is in the room; a server whose state write skips the
federation invite never delivers one to a user of another server that is not
in the room (tuwunel, EI T6), which Fabric cannot see. So when a guest adds
someone whose user ID names a server other than the guest's own, the invite
sheet shows, under that person, the secondary-text hint "Invitations from a
guest account may not reach people on other servers. A full account can
invite them reliably." It is a hint, not an error: Invite stays enabled, and
nothing else changes. A tombstoned room's "Join the new room" works as any
guest join below; on tuwunel a guest gets into the successor of an
invite-only room only once a member invites it there (DC 9.10).

Joins. The error code is not enough to word a guest's failed join, because
tuwunel answers `M_FORBIDDEN` both for a room that does not allow guests and
for a room its server is not yet in (EI T6). The sentence follows the code and
what the account knows of the room's guest access when the failure is shown
(stored state, a preview, a summary's or the directory's `guest_can_join`, an
invite's stripped state; DC 9.10):

| Failure | Guest access as known | Shown, with Create Account… |
|---------|-----------------------|-----------------------------|
| 403 | `forbidden` or another value; known state without the event; or unknown, which is the usual case for an invite, since the spec's recommended stripped state leaves `m.room.guest_access` out | "This room doesn't allow guests." An invite stays in the list with Decline, and a notification's Accept ends in the `responseNotSent` alert with this sentence (PN 1.3.7) |
| 403 | `can_join`, and the known join rule lets the guest in (public, or it holds an invite) | "<server> can't reach this room from a guest account." (on tuwunel: the guest's server is not in the room) |
| 403 | `can_join`, and the known join rule explains the refusal (invitation only, a ban) | the sentence a member gets for that refusal |
| 404, or a 502 or `M_UNKNOWN` answer whose server had no one to ask | any | "<server> can't reach this room from a guest account." |

A guest joins by room ID only, so its server must reach the room without
`via` servers (DC 9.10); Create Account… gives a full account, which joins
with the alias's servers.

Rooms that stop allowing guests. When a room's guest access stops being
`can_join`, a compliant server sets the guest's membership to `leave` (the
module's MUST), in the guest's own name. A guest may turn the room's guest
access off itself (Room Settings, as power levels allow, REQUIREMENTS 6), so
the switch asks first: the alert "Stop Allowing Guests?" says "Everyone using
a guest account, including you, will leave this room. You'll need a full
account to join it again." with Stop Allowing Guests (destructive) and Cancel
(default). Confirmed, Fabric writes the change as for a member; the leave the
server then writes is shown as below. A leave this device did not request,
whose sender is the guest itself, in a room whose guest access is no longer
`can_join`, shows the room as left with the line "This room no longer allows
guests." and Create Account… instead of the line a member gets for leaving
(DC 9.10). A leave another user sent is a removal and keeps the member's
removal line with its reason, even in a room that no longer allows guests. The
line names the remover by the display name of their member event in the room;
while the store holds none (a server that lazy-loads members may deliver the
removal first), it names them by user ID and changes to the name in place at
the commit that stores the member event, with no request of its own
(CR-W13-140). Fabric sends nothing of its own. tuwunel leaves the guest joined (EI T6), so there
the room stays joined, and its details show the guest-access row as everyone
else sees it.

Reads that go without a token (1.2.7). A server may refuse them
(`M_MISSING_TOKEN`, 401 or 403). The directory then shows "<server> doesn't
show its room directory to guests." with Create Account…, and a profile card
shows what the room's member event holds, without the error; a room preview
uses the listed state reads instead (DC 9.10). A default tuwunel refuses the
token-less directory (EI T6), so this sentence is what a guest there sees in
place of the directory list; links, aliases and previews still join.

As built (CR-W12-47). Each account's capabilities are one `LiveCapabilities`
of its session, replaced at every `serverFacts` mark and `accountsChanged`;
the models that offer actions read it when they offer or perform one. Until
W14.11's explanation sheet exists, the window says an action's sentence in its
informational sheet. The bar that takes the composer's place (DESIGN C14)
shows an invite's Accept and Decline, a refused Accept's sentence with Decline
only, and a left room's line; DC 10.5 still leaves left rooms out of the room
list, so the departure line appears where the room is shown, not as a list
row. Decline works after a refused Accept because a change of the user's own
membership dismisses the room's failed membership changes (DC 9.10).

### 1.5 Media

#### 1.5.1 Flow

```
view (cell, avatar, gallery, notification attachment)
  │ interest(key, consumer, priority, target pixel size)
  ▼
MediaRepository (actor, UI role only): one MediaFetch per MediaResourceKey, shared by every view
  ├─ DecodedImageCache hit ───────────────────────────────▶ CGImage to the cell (layer.contents)
  ├─ DiskMediaCache hit ──▶ AttachmentReader (verify, decrypt if encrypted) ──▶ ImageDecoder ──▶ cache
  └─ miss ──▶ TransferSender.download (mediaDownload class, MediaLocator request, negative cache)
              ──▶ DiskMediaCache (bytes exactly as served: ciphertext for encrypted attachments)
              ──▶ AttachmentReader ──▶ ImageDecoder (@concurrent, ImageIO at display size) ──▶ caches
```

#### 1.5.2 Identity and the fetch state machine

```swift
/// One fetchable representation of a media object.
package struct MediaResourceKey: Sendable, Hashable {
    /// Where the bytes come from.
    package let source: MediaSourceRef
    /// Which representation.
    package let variant: MediaVariant
}

/// The bytes' origin.
package enum MediaSourceRef: Sendable, Hashable {
    /// Plain `mxc` content.
    case plain(MxcUri)
    /// An encrypted attachment (`EncryptedFile` from decrypted content; key material held only in memory).
    case encrypted(EncryptedFileRef)
}

/// The representation fetched.
package enum MediaVariant: Sendable, Hashable {
    /// Original bytes.
    case original
    /// Server thumbnail in a spec bucket (unencrypted media only).
    case serverThumbnail(ThumbnailBucket, ThumbnailAnimation)
    /// The sender's thumbnail (`thumbnail_url` or `thumbnail_file`).
    case senderThumbnail
}

/// The shared state of one resource; every view observes the same value.
package enum MediaFetchState: Sendable, Equatable {
    /// Nobody wants it.
    case idle
    /// Waiting for a transfer slot.
    case queued(RequestPriority)
    /// Bytes arriving.
    case downloading(TransferID)
    /// Hash check and decryption.
    case verifying
    /// ImageIO decode at display size.
    case decoding
    /// Decoded and cached.
    case ready(DecodedMediaRef)
    /// Failed with a distinct reason and a retry rule.
    case failed(MediaFailure, MediaRetry)
}

/// Distinct failure kinds, shown distinctly (MEDIA-03): a network error never reads as "decryption failed".
package enum MediaFailure: Error, Sendable, Equatable {
    /// The request failed; the classified failure says why.
    case network(NetworkFailure)
    /// The server refused the size (`M_TOO_LARGE`).
    case tooLarge
    /// The uploader has not finished; retried with `timeout_ms` (`M_NOT_YET_UPLOADED`).
    case notYetUploaded
    /// Ciphertext SHA-256 differs from the event's hash; the file is corrupted or substituted.
    case hashMismatch
    /// The attachment cannot be decrypted (unsupported `v`, malformed key).
    case decryptionFailed(AttachmentDecryptionFailure)
    /// ImageIO or AVFoundation cannot decode it; rendered as a file row with Quick Look.
    case unsupportedFormat(DetectedType)
    /// More pixels than the decode cap (200 MP); rendered as a file row.
    case tooManyPixels
    /// More bytes than the download's bound (`ReceivedMediaBounds`); cut, deleted, fetched again only on user action.
    case largerThanAllowed(DownloadBound)
    /// Above the automatic download limit; fetched only on user action.
    case awaitingUserAction(ByteCount)
    /// The cache directory failed (disk full, I/O); the image shows a placeholder and retries later.
    case storage(MediaStorageFailure)
}

/// When a failed fetch may run again.
package enum MediaRetry: Sendable, Equatable {
    /// At this reading of the repository's awake `OpenedClock` (backoff), counted against the hourly budget
    /// (CR-W4-3, CR-W13-42).
    case at(ClockReading)
    /// On the next network epoch (wake, path change).
    case afterNetworkChange
    /// Only on explicit user action (hash mismatch, unsupported format, too large).
    case onUserAction
}
```

Rules:

- Interest is reference-counted per consumer. When it drops to zero, a running
  download is cancelled after 2 s (scrolling back within 2 s keeps it); decoded
  results stay cached.
- At most 5 network attempts per resource per rolling hour of awake time; a
  network epoch change re-arms resources in `.afterNetworkChange` and resets the
  budget, so images that failed overnight load after wake without reopening the
  room (MEDIA-03), and a thumbnail that answers 500 is requested at most 5 times
  an hour (C75 test).
- `M_NOT_YET_UPLOADED` retries with the spec's `timeout_ms` (20 s) up to the
  budget.
- Requests use `ReadOptions(retry: .callerOwned, negativeCaching: .key(.media(key)))`;
  the fetch machine owns its schedule, the coordinator owns gating.

#### 1.5.3 Caches and budgets

Disk: `~/Library/Caches/Fabric/<AccountKey>/media/`, one file per resource
named by the SHA-256 of the key's encoding, with an index in
`media-index.sqlite` beside it (through FabricSQLite; requested dependency,
6.3). The index is written only by the app's `MediaRepository` (holder of
`app.lock`), is not fenced, and is never needed for correctness: it runs
WAL with `synchronous = NORMAL` and `checkpoint_fullfsync = 1`, an index SQLite
finds damaged (`SQLITE_CORRUPT`, `SQLITE_NOTADB`) is deleted and started empty
(the launch sweep then deletes its files), and a lookup whose file is gone or
no longer has the size its row recorded deletes the row and the file, so the
media is fetched again. The cache
makes `media/` and its import folder `media/tmp/` one level at a time inside
`<AccountKey>/`, which only the account's owner makes (at acquisition, backbone
3.1); when that directory is missing (the logout wipe moved it) every write
fails as storage `io` and nothing is made (CR-W13-116).

```sql
CREATE TABLE media_entry (
  key         BLOB    PRIMARY KEY,   -- SHA-256 of the MediaResourceKey encoding
  pool        INTEGER NOT NULL,      -- CachePool: 1 avatars, 2 thumbnails, 3 originals, 4 previews
  bytes       INTEGER NOT NULL,
  content     INTEGER NOT NULL,      -- CachedContent: 1 bytes as served (plain), 2 ciphertext as served
  access_seq  INTEGER NOT NULL       -- monotonic counter: LRU order without any clock
) STRICT, WITHOUT ROWID;
CREATE INDEX media_lru ON media_entry (pool, access_seq);
CREATE TABLE media_meta (
  id        INTEGER PRIMARY KEY CHECK (id = 1),
  next_seq  INTEGER NOT NULL
) STRICT;
```

| Pool | Budget (default) | Evicted when | Purpose |
|------|------------------|--------------|---------|
| avatars (crop32, crop96; scale320x240 for avatars of 48 pt and more, CR-W14-9) | 256 MiB | own pool over budget | Room list, member list and notification avatars available offline (MEDIA-12) |
| thumbnails and sender thumbnails | 1 GiB | own pool over budget | Timeline display |
| originals | 1 GiB | own pool over budget | Opened images, files, video, audio |
| previews | 128 MiB | own pool over budget | URL preview images |

Downloads write `.<hex>.download` beside their file and imports write
`tmp/<hex>.<random>`; both are renamed into place, then indexed. A launch
sweep deletes files without rows and rows without files, so a kill at any
point leaves a consistent cache, deletes what a killed import left in `tmp/`,
and trims partial `.download` files, oldest first, until they fit in 1 GiB.
It never touches a resource this process is writing: a download claims its
resource on the cache before its request goes out and an import before it
writes, the claim ends when the bytes are indexed, and a failed or cancelled
download keeps it for the life of the process because it may resume. Claimed
files neither go nor count against the 1 GiB, and the sweep and the claims
run on the cache's actor, so a sweep sees a write either claimed or not yet
begun. It runs once per account session, after the first frame, as a
background task of the session's scope (`AccountSession.startWatching()`),
and lists the account's cache folder, its `tmp/` and `Fabric/` (1.5.6),
never the user's temporary folder. Without it nothing bounds the partial
downloads interrupted transfers leave. Access
sequence updates are batched in memory and flushed every 30 s. Eviction
removes least-recently-used entries until the pool is at 80% of budget, 200
rows per transaction, off-main. Budget eviction of re-downloadable bytes is
not a destructive action in the sense of backbone 5.4 (6.2 F-5 asks to state this);
"Clear media cache" in Settings is, and requires the confirmation that
constructs `DestructiveConsent`. Redactions evict: DC's redaction application
marks the redacted event's attachment URIs (`RedactedMedia`: the file, its thumbnail, and those of an edit's
replacement), read before the event is rewritten, as durable work marks, which the `anyOwner` job
`media.redactedRemoval` consumes in whichever process owns the account, the background part included, removing every
cache file of each URI without the index (DC 16 "Removals leave the disk"), so a deleted picture leaves the cache when
the deletion is applied, also when the app was not running (MEDIA-09). The gallery still evicts what it listed. A
viewer showing a deleted message's media takes it off the screen: its Quick Look and player windows close, deleting
their decrypted copies, and the main window's media viewer drops the picture, showing the next or closing when none is
left (`AccountSession.followDeletedMedia`).

Memory: `DecodedImageCache` (actor) costs entries by decoded bytes
(`bytesPerRow × height`), cap `min(256 MiB, physical memory / 32)` for content
plus a 32 MiB avatar pool; purges to 25% on a memory-pressure warning
(`DispatchSource.makeMemoryPressureSource`, fed to the repository's purge loop
as a `TrackedStream` by `MemoryPressureFeed.system()`; a composition without
the system's events passes `MemoryPressureFeed.none()`, CR-W13-42), to zero on
critical, and to 50% when the app is hidden. Nothing caches full-resolution decodes for timeline
display (MEM-11).

#### 1.5.4 Decoding

- `ImageDecoder.decode(_:target:)` is `@concurrent`: `CGImageSourceCreateWithData`
  (or `WithURL` above 4 MiB), type from `CGImageSourceGetType` (content sniffing;
  the event's mimetype is a hint only), pixel count from properties before
  decoding (above 200 MP: `.tooManyPixels`; properties that state no size, as a
  PDF page's: `.unsupportedFormat`, never decoded), then
  `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceThumbnailMaxPixelSize`
  = the target's longer side, `CreateThumbnailFromImageAlways`, `WithTransform`
  (EXIF orientation applied) and `ShouldCacheImmediately` (decoded off-main). At
  most 4 decodes run at once (`DecodeGate`, priority then recency). Signpost
  `media.decode`.
- Every bound on what received media may cost is one table, `ReceivedMediaBounds`
  (FabricMedia, hostile-input audit B4, B5, C11): a download may write its declared
  size and an eighth (at least 64 KiB more), an automatic one that declares nothing
  8 MiB, one the person asked for that declares nothing only the request layer's
  limit. The bound goes with the download as its answer limit
  (`SendOptions.answerLimit`), so the request layer cuts it one byte past; the
  repository checks the finished size again, deletes the file and its partial
  download, and fails it as `.largerThanAllowed`; the user's
  approval lifts the automatic limit, never this bound. Copy Image and the media
  viewer decode an original through `ImageDecoder.decodeOriginal`: at most 50 MP, a
  larger picture scaled down to it; one past the decode cap is not decoded, and Copy
  Image says "This picture is too large to copy.", the viewer "This picture is too
  large to show. Save it to open it in another app."
- Animation is decided after decoding (frame count above 1 and at most 1,000; a
  picture of more frames is a still whose later frames are never read, MEDIA-11):
  `AnimatedImage` (actor) keeps the image source and frame delays and decodes
  frames on demand at display size, three frames buffered. A cell advances
  frames, each after its own delay on the window's continuous clock
  (`TileAnimationPlayer`, one task per playing cell, none while held or still),
  only while `AnimationPolicy` allows:
  autoplay setting on, Reduce Motion off, cell visible, window key, app active.
  The autoplay setting (`AutoplaySetting`) is the system's Auto-play animated
  images setting (`AccessibilitySettings.animatedImagesEnabled`), not an app
  setting (CR-W14-26). When the cell is hidden, the window is not key or the
  app is inactive, the cell stops on its current frame with no affordance and
  resumes from it; when the autoplay setting is off or Reduce Motion is on,
  the first frame shows with a play affordance (DESIGN C6).
- Formats: whatever ImageIO and AVFoundation decode is displayed (JPEG, PNG,
  GIF, HEIC, AVIF, WebP, APNG; H.264, HEVC, AAC, Opus in MP4/MOV/WebM where the
  OS supports it); anything else is a file row with Quick Look (MEDIA-07).
- Video: the poster is the sender thumbnail or, for unencrypted media, a server
  thumbnail; playback in `AVPlayerView` from a local file (downloaded, and
  decrypted for encrypted media). AVFoundation never receives an authenticated
  URL (C92).
- Audio: duration from validated `info.duration`, else measured from the local
  file after the user plays it; a waveform is drawn only from data carried in
  the event (validated: at most 1,024 integers in 0...1,024), never by decoding
  the file (C78). Playback with `AVAudioPlayer` on demand.

#### 1.5.5 Untrusted media metadata

Event-supplied media metadata only reserves space; it never drives decoding or
API parameters. DC's content decoding (FabricProtocol) produces these values
(requested in 5.1):

```swift
/// Declared pixel size from `info.w`/`info.h` (and thumbnail info).
package enum DeclaredSize: Sendable, Hashable {
    /// Both integers in 1...32,768.
    case valid(PixelSize)
    /// Present but unusable: string, float, zero, negative, above range, or one side missing.
    case invalid
    /// Absent.
    case absent
}

/// Declared byte size from `info.size`.
package enum DeclaredByteCount: Sendable, Hashable {
    /// An integer in 0...2^53 − 1.
    case valid(ByteCount)
    /// Present but not such an integer (a string `"123"` included).
    case invalid
    /// Absent.
    case absent
}

/// Declared duration from `info.duration`.
package enum DeclaredDuration: Sendable, Hashable {
    /// Integer milliseconds in 0...86,400,000.
    case valid(Duration)
    /// Present but unusable.
    case invalid
    /// Absent.
    case absent
}

/// Declared `info.mimetype`; a hint for choosing a cell before bytes exist, never for decoding or for
/// deciding what to open (content sniffing decides, 1.5.4).
package enum DeclaredMimeType: Sendable, Hashable {
    /// A syntactically valid `type/subtype`.
    case hint(MIMEType)
    /// Present but not a MIME type.
    case invalid
    /// Absent.
    case absent
}
```

Layout reservation (FabricPresentation item builder): the display box is the
declared size fitted into 400 × 320 pt, at least 48 × 48 pt, aspect ratio
clamped to 1:4 ... 4:1 (extreme panoramas letterbox); `invalid` or `absent`
reserves 320 × 240 pt. When the decoded image's orientation-normalised aspect
differs from the reservation by more than 2%, the row height changes through
the timeline's anchored update (1.8.5), so loading images never moves what the
user is reading and cannot loop (C93). Fabric's own uploads write integer,
post-orientation `w` and `h` for image and thumbnail.

#### 1.5.6 Encrypted attachments

- Download: ciphertext streams to the cache's temporary file while
  `SHA256` (CryptoKit, incremental, 1 MiB chunks) runs over it; a mismatch with
  `hashes.sha256` deletes the file and fails `.hashMismatch` before any
  plaintext exists. Only `v: "v2"` attachments with an `A256CTR` JWK are
  accepted.
- Use: `AttachmentReader` decrypts with EI's streaming `AttachmentDecryptor`
  (EI 1.29) and uses plaintext only after `finish()` reports `.hashMatches`: into memory for images up to 16 MiB (then decode), else
  into `TMPDIR/Fabric/<pid>/<random>` with mode 0600 for decode. A plain file
  opened for Quick Look, AVFoundation, Open With or save gets a hard link of its
  cache file in the temporary area (a copy across volumes), so the cache's size
  eviction removes only its own name while the viewer or the save reads the
  bytes. A file handed to the system (the viewer, Quick Look, AVFoundation, Open
  With, a save, a share) is `TMPDIR/Fabric/<pid>/<random>/<name>`, mode 0600 in
  a 0700 folder of its own: the message's safe file name with the extension of
  the type its bytes are when the name has none or names another
  (`OpenedFileName`), so the system reads it as what it is, never a digest or a
  random name without a type; the hard link or the decrypted file is moved
  there. Temporary plaintext is deleted (a named file with its folder) when its
  consumer closes (a viewer window closing, a decode or a save ending). Each
  account's area (`TemporaryPlaintextArea`) keeps a ledger of the files it made
  that no consumer has closed, and deletes them all when the account's surface
  closes (sign-out, removal) and when the app quits, whichever way (the menu,
  the Dock, a quit event, the end of the session at log out): once every
  account yielded to the background part, the app closes its media viewers and
  deletes what every account's media still hold, before it ends
  (`AppComposition.closeMediaAtQuit`). A copy saved with Save to File… is the
  user's file elsewhere and stays. `TMPDIR/Fabric/` is Fabric's own folder
  (`PlaintextFolders`): `0700`, kept out of backups, holding one `0700` folder
  per process. A process's folder is never deleted whole while it runs, since
  the process holds several accounts' areas and the send pipeline's upload
  plaintext in it; a process runtime deletes the folders of processes that no
  longer run, listing `TMPDIR/Fabric/` only, so a crash or a kill leaves a copy
  behind only until the next launch of the app or the agent
  (`TemporaryPlaintextRoot.sweepEnded`, DC 12.5). No sweep, removal or
  creation lists the user's temporary folder itself, which every app shares
  (53,614 entries on one Mac, where listing it held a launch up to a minute);
  the one exception is a pass that removes the `TMPDIR/Fabric-<pid>/` folders
  of builds before this layout, run with the start-up sweep and never on a
  path a person waits on (`TemporaryPlaintextRoot.sweepLegacy`). The background part opens no
  media and writes no decrypted copy. The cache holds only
  ciphertext for encrypted media, and outgoing media is staged only as
  ciphertext (1.5.7), so neither direction leaves an encrypted room's media at
  rest in plaintext in Fabric's storage (attack R2-NOTIFICATIONS-17).
- Memory for any transfer or decryption is O(chunk) (MEM-05).
- Automatic download (MEDIA-05): a picture row shows the smallest source that
  is enough, the sender's `thumbnail_file` in an encrypted room and the
  server's thumbnail in an unencrypted one, and these always show. An
  original, in either kind of room, is fetched when the person opens it or
  presses Load, or automatically when it is at most the one automatic
  download limit (Settings › Media: Never, 1, 5 or 20 MB; 5 MB by default,
  the lead's decision of 2026-11-17, so that "Never" means never for both
  kinds); videos and files never auto-download.

#### 1.5.7 Sending media

The preparer always stages ciphertext and never decides whether the upload is
an encrypted attachment; that one decision stays in DC's send intent through
EI's `EncryptionService` (C94).

```swift
/// A user-chosen file made ready for a send command (FabricMedia; runs in the producing process before submit).
/// DC's send command carries it in its sealed payload (20-data-core 12.5 names it `MediaPlan`).
package struct MediaPlan: Sendable, Equatable {
    /// The file staged as ciphertext under `accounts/<key>/staging/` with a random name (backbone 3.1).
    package let content: StagedCiphertext
    /// Message kind from content sniffing.
    package let kind: AttachmentKind
    /// Sniffed MIME type.
    package let mimeType: MIMEType
    /// Exact plaintext byte count.
    package let size: ByteCount
    /// Post-orientation integer size for images and video.
    package let geometry: AttachmentGeometry
    /// Duration for audio and video.
    package let duration: AttachmentDuration
    /// Thumbnail, or why there is none; never changes `kind` (C91).
    package let thumbnail: PreparedThumbnail
    /// Safe leaf name.
    package let name: SafeFileName
}

/// A staged file that exists on disk only as `AttachmentCipher` output (EI 1.29).
package struct StagedCiphertext: Sendable, Equatable {
    /// The ciphertext file, named by 16 random bytes (no content address, so a name reveals nothing).
    package let file: StagedFile
    /// Key, IV and ciphertext SHA-256 (`EncryptedFile` without `url`); sealed wherever it is persisted.
    package let encryption: AttachmentEncryption
}

/// A thumbnail outcome.
package enum PreparedThumbnail: Sendable, Equatable {
    /// Staged JPEG ciphertext (its own key and IV) with its integer size.
    case staged(StagedCiphertext, PixelSize)
    /// Not generated; the message keeps its kind.
    case unavailable(ThumbnailUnavailable)
}
```

Preparation (`@concurrent`, off-main, before the command is submitted): sniff
the type and compute post-orientation dimensions from the user's source file;
remove the location from every picture, video and recording, and send nothing
that keeps one (ES 1.5.7, as built in `picture-location` and `media-tracks`):
- A location is coordinates (GPS in EXIF, any XMP name that starts with "gps" or
  holds "latitude" or "longitude", QuickTime `©xyz` and location keys, 3GPP
  `loci`) or a place's name (IPTC and XMP city, region, country, sublocation,
  location, the creator's address); FabricAPI's `LocationNames` is the one list.
- A still picture is written in turn by ImageIO's lossless copy with every
  location property removed from its metadata, by a hand rewrite of its
  container that keeps only image chunks (`ContainerStrip`: PNG, GIF, WebP;
  the image data byte for byte, the orientation in a one-field EXIF block), by
  a re-encode keeping its other metadata, and by a re-encode with only its
  orientation. A picture of several frames (an animation, a multi-page TIFF) is
  sent as it is when it carries no location (MEDIA-11), else rewritten by
  `ContainerStrip`, else every frame re-encoded with its delay and the loop
  count, so it stays an animation.
- A video or recording is staged as it is when it carries no location, else
  exported by AVFoundation with its sharing filter
  (`AVMetadataItemFilter.forSharing()`), passthrough into its own container,
  then for a video into a QuickTime movie, and for a recording re-encoded as an
  AAC `.m4a`.
- Every result is staged and then checked by `LocationGate`, which alone turns
  `StagedCiphertext` into the `CheckedCiphertext` a `StagedUpload` is built
  from, so no staged file reaches a send unchecked. The gate decrypts the
  file's first 32 bytes alone to read its signature; a picture or media is
  then read back whole through its key, its hash checked first, while a plain
  file is read no further. It picks its check by the file's bytes, not by what
  the caller calls it: `LocationCheck` for a picture's signature (every TIFF
  structure, XML name, IPTC record, PNG text chunk inflated, JPEG extended XMP,
  HEIF metadata item, and the bytes a TIFF file does not reference),
  `MediaLocationCheck` for a movie's or sound's (the box tree with every track's
  kind read from the file's own track table: picture, sound, timecode and
  Apple's metadata pass, subtitles, captions, text and chapter tracks do not;
  WAVE, AIFF and MPEG audio pass only without metadata chunks or tags; Matroska,
  WebM, Ogg, FLAC, AVI, Core Audio and AMR are not read). Metadata the check
  cannot read counts as a location. A result that keeps one is deleted and the
  next way tried; when none is clean nothing is uploaded and the composer
  says why ("Fabric couldn't remove where this picture was taken, so it wasn't
  sent.", or "Fabric can't check this kind of picture for location details yet,
  so it wasn't sent.", with video, recording or file in place of picture).
- A plain file whose bytes match no picture or media signature is sent as it
  is.

Generate the thumbnail with ImageIO (images) or `AVAssetImageGenerator`
(video) at most 800 × 600, JPEG quality 0.8, in memory, skipped when not
smaller than the original; then stream each result through EI's
`AttachmentCipher` (fresh key and IV per file) into `staging/` under a
temporary name, renamed to its random final name. No plaintext copy of an
outgoing file is ever written into `staging/`, the cache or any other Fabric
storage, and file names carry no content hash (attack R2-NOTIFICATIONS-17).
The size is checked against `ServerFacts.mediaConfig` so the composer shows
"too large" before any command exists.

Split for agent access (CR-W12-60, as built in CR-W12-101): the image and
file half above runs in FabricSync's `AttachmentPreparer` (below G3, shared
with the agent's files-in mechanism, AA 7.7), which writes a still image's
GPS-free rewrite straight into staged ciphertext through an encrypting
`CGDataConsumer`, so no temporary plaintext copy is made for images any more;
FabricMedia's `MediaPreparer` keeps video and audio (AVFoundation) and returns
the `MediaPlan` below; both stage through FabricAPI's `StagingWriter`. The
interface's `MediaSends` asks the core first, FabricMedia for video and audio,
and the core's file branch for anything else, maps a `MediaPlan` into the core's
`PreparedAttachment`, and builds every message with `AttachmentContent`. The
shared values (`AttachmentKind`, `AttachmentGeometry`, `AttachmentDuration`,
`ThumbnailUnavailable`, `SafeFileName`) live in FabricProtocol.

The UI then submits DC's send command carrying the `MediaPlan` (sealed in the
inbox, backbone 4.2). DC's intent steps (backbone 4.5, 4.7; 20-data-core
12.5): decide encryption (local; an unknown encryption state waits), `create`
(remote), upload (remote, `TransferSender`), send the event (local encrypt,
remote PUT). For an encrypted room the staged ciphertext is uploaded as it is
and the event carries its `EncryptedFile`; for a room confirmed unencrypted a
local step decrypts it into a 0600 temporary file that the upload streams and
that is deleted when the upload step ends (the bytes become public on the
server anyway, and the launch sweep removes a file left by a kill). The
decision is the event's one decision (C94); the preparer never makes it. The
intent survives restarts and handovers, is ordered in the room lane, and is
cancellable at every stage (cancel removes the echo and closes the transfer
at once, DC 12.7; a cancel after a file reached the server keeps the echo as
the notice that says so, since the server keeps it and no client may delete
media).
Progress comes from `TransferProgressBoard` by the item's transaction ID
(`TransferID.outgoing`): the window's `TimelineModel` follows the uploading
echo's files there and shows the live figure in the echo's phase, which the
media's progress bar [C42] and the composer's upload row [C56] draw
(1.3.8, CR-W13-162).

Local echo media (MEDIA-10): the echo renders from the staged ciphertext
through `AttachmentReader` with the plan's key (in memory in the producing
process; from DC's sealed outgoing row elsewhere). After success DC keeps the
staged ciphertext until the media repository has imported it or 10,000 commits
have passed (20-data-core 16); on the first request for the uploaded URI,
`MediaRepository` asks DC's `OutgoingMediaReader` for the staged file and
imports it into the cache (as served: the ciphertext itself for encrypted
rooms, its decryption for unencrypted ones), so neither the image nor its
thumbnail is downloaded again. The hold records how the file went up
(`sync.stagedMedia` version 2, `mode`): an encrypted reference imports only the
ciphertext whose hash it names, and a plain reference imports the decryption
only of a file that went up in clear. A plain `url` someone posts to a file
this device sent encrypted is downloaded as the server holds it, so the
decryption never reaches the cache under a plain key; a version 1 hold
(no `mode`) imports only through an encrypted reference (C-13). Check:
`MediaRepositoryTests/plainReferenceToAnUploadNotSentInClearIsDownloaded`.

App-role composition of media (W12.1, CR-W12-7): every account the window
opens gets one `MediaRepository` over its own disk cache
(`accounts/<key>/media/`), downloading through the request coordinator with the
account's token, importing this device's staged uploads through DC's
`OutgoingMediaRecords`, and sharing the process's one `DecodeGate` and
`DecodedImageCache`, so the decode budget covers every account; its `run` is a
child of the composition's running group (nothing before the first frame). The
window's one timeline asks the shown account's repository through
`WindowMediaInterest` over FabricUI's `RepositoryMediaInterest` (a token is
released with the source that issued it, even after the window switched
accounts), and the inline pictures and custom emotes of its text through
`WindowInlineImages` over the account's `RepositoryInlineImages` (1.7.4) in the
same way; a double-clicked media row opens its original through `MediaViewing`
(Quick Look or the player window), the conversation header's Files tab opens,
saves, copies and forwards the room's files through the same paths (there is no
gallery window), and a file that does not open says why. The composer's
attachment chips (FabricUI's `ComposerHost` gains
`composer(_:sendAttachments:)`, called when Return sends with chips, which
leave the composer at once) and long pasted text the user chose to send as a
file are staged by the account's `MediaPreparer` (bytes that exist only in
memory go through a `0600` file of the process's temporary area first) and sent
as one `sync.sendRoomEvent` each with the plan's content and the staged files
(`SendAttachment.media`); a file that cannot be staged or recorded tells the
user why. The automatic download limit of original pictures in either kind of
room, the timeline's and the galleries' (5 MB by default, 1.5.6), is FabricUI's `AutomaticDownloadLimit`, one instance
per window shared by the timeline's interest and the galleries, set in Settings
› Media and kept in the app's user defaults beside the text size. The room
list's avatars (1.8.4) come from the same repository: each row of a room with
an avatar subscribes to its `crop32` or `crop96` server thumbnail
(`RepositoryRoomAvatars`, role `avatar`, downloaded automatically), shows the
decoded image in place of the title's initial, and releases the subscription
when the row shows another room or is reused.

#### 1.5.8 URL previews

`PreviewPolicy.decide(room: PreviewRoomEncryption, setting: LinkPreviewSetting, roomSetting: RoomPreviewSetting, access: TokenAccess, links: [MessageLink]) -> PreviewDecision`
is the only decision point (`Sources/FabricMedia/Preview/PreviewPolicy.swift`;
`PreviewRoomEncryption` is DC's tri-state without its evidence, and W12.4 adds
the `access` parameter, without a default, and `PreviewSkip.guestAccount`):

| Room encryption (DC enum) | Decision |
|---------------------------|----------|
| any, for a token whose access is `guest` | `.skip(.guestAccount)`, never a request: `preview_url` is not on `guest_access.md`'s list (1.2.7), so no `PreviewPermit` exists for a guest, the setting's row needs a full account (1.4.7), and the coordinator's refusal is never reached. The transcript's link cards (PLAN W14.5) are the only production caller; they pass the account's token access and are tested with a guest account there |
| `encrypted` or `unknown` | never request (the URL would leak to the homeserver) |
| `unencrypted` | request when the setting "Link previews in unencrypted rooms" is on (default on) and the room has not turned them off (its state event `org.matrix.room.preview_urls` with `disable: true`, which Fabric reads and never sets: it is not in the specification); first URL of the message only; never URLs inside code |

Fetches use `preview_url` (authenticated), visible priority, negative caching:
an answer (a preview, an answer with nothing to show, a refusal) is kept for an
hour, a failure that may pass (no network, no answer, a 429, a 5xx;
`LinkPreviewOutcome.mayPass`) only for 2 s, 4 s, 8 s and so on, capped at 600 s
(the best-effort backoff, or the server's longer rate-limit delay), and a
network change ends that pause. A row whose link failed that way asks again
after the same backoff while it is within one screen of the viewport, and when
it next comes near if the backoff passed away from it
(`TimelineLinkPreviews`); the preview block is inserted below the message
through the anchored update; a failure renders nothing and never affects the
message (MEDIA-08).

#### 1.5.9 File names, saving, copying, dragging

`SafeFileName(untrusted:)` is total: last path component after `/` and `\`;
control characters, bidi controls (U+061C, U+200E, U+200F, U+202A to U+202E,
U+2066 to U+2069) and leading dots and spaces removed; NFC; at most 200 bytes
cut on a grapheme boundary keeping the extension; empty becomes `file` plus the
sniffed extension. Saving uses `NSSavePanel`; drag-out uses
`NSFilePromiseProvider` and writes the (decrypted) file at drop time; "Copy
Image" writes the full-resolution image (DESKTOP-07, C61).

### 1.6 Calls

#### 1.6.1 Scope

Fabric implements the v1.19 VoIP module: `m.call.invite`, `candidates`,
`answer`, `select_answer`, `reject`, `negotiate`, `hangup`,
`sdp_stream_metadata_changed`, `/voip/turnServer`, glare, party IDs, invitees,
politeness, screen-share streams, DTMF reception, and through `m.call.negotiate`
ICE restarts, hold and resume, the voice-to-video upgrade (Turn On Camera), a
peer's upgrade or downgrade, and sharing a screen during a call (CR-W14-50). MatrixRTC (`m.rtc.*`,
`m.call.member`, `m.call.notify`) is not in v1.19 (no occurrence in the spec
source); such events decode as `unrecognized`, render a "call started in an
unsupported app" tile, and do not ring. Calls are 1:1: placing a call is
offered only in rooms with exactly two joined members, as the spec's security
section advises.

#### 1.6.2 WebRTC: obtaining and linking

- `scripts/fetch-webrtc.sh` (backbone 1.4) downloads the stasel M154
  XCFramework, verifies its SHA-256 and unpacks it to
  `.tools/vendor/WebRTC.xcframework`; `scripts/test.sh` and `scripts/bundle.sh`
  call it first. The manifest declares `.binaryTarget(name: "WebRTC", path:)`;
  no URL binary target (F10).
- Only `FabricCallMedia` imports WebRTC (G5); only the `Fabric` executable
  needs the two rpaths of F9; test bundles already carry loader-relative rpaths
  (E1). The loader maps the framework in both roles of the executable; only
  the UI role's composition root ever constructs a factory (1.1).
- `scripts/bundle.sh` copies `WebRTC.framework` into `Contents/Frameworks` and
  signs it before the app (1.12) with the app's identity. The app runs with the
  hardened runtime (backbone 1.4, CR-W12-88): library validation admits the
  re-signed framework because it carries the app's Team ID (AA-P5), and the
  camera, microphone and location need the entitlements of
  `Packaging/Fabric.entitlements` besides the `Info.plist` usage strings (1.12).

#### 1.6.3 Call state projection (both roles)

`CallStateProjection` (backbone 2.3: stage `perRoom`, output `callState`)
reduces each room's call events over the whole batch after decryption (Law 7).
Schema module `voip` (ES):

```sql
CREATE TABLE call (
  room_nid          INTEGER NOT NULL,
  call_id           TEXT    NOT NULL,     -- opaque ID, byte comparison
  direction         INTEGER NOT NULL,     -- CallDirection: 1 incoming, 2 outgoing (own user sent the invite)
  caller_nid        INTEGER NOT NULL,
  caller_party      TEXT,                 -- NULL only when the invite has no party_id (v0)
  invite_event_nid  INTEGER NOT NULL,
  invitee           INTEGER NOT NULL,     -- InviteeScope: 1 any member, 2 own user, 3 another user
  media             INTEGER NOT NULL,     -- CallMedia: 1 voice, 2 video (offer has a sending video m-line)
  lifetime_ms       INTEGER NOT NULL,
  origin_ts         INTEGER NOT NULL,     -- invite origin_server_ts (server clock)
  age_ms            INTEGER,              -- unsigned.age at receipt; NULL iff the server omitted it
  phase             INTEGER NOT NULL,     -- CallRecordPhase
  hangup_reason     TEXT,                 -- m.call.hangup reason raw value (open set); NULL iff phase <> 4
  answer_origin     INTEGER NOT NULL,     -- AnswerOrigin: 1 none, 2 own user (any device), 3 other user
  answer_party      TEXT,                 -- party of the selected (or first) answer; NULL iff answer_origin = 1
  PRIMARY KEY (room_nid, call_id),
  CHECK ((phase = 4) = (hangup_reason IS NOT NULL)),
  CHECK ((answer_origin = 1) = (answer_party IS NULL))
) STRICT;
```

`CallRecordPhase`: 1 invited, 2 answered, 3 rejected, 4 hung up, 5 other party
left the room (spec: treated as hangup), 6 another answer was selected.
Expiry is time, not an event, so it is never stored. Whether an invite can
ring is decided by PN's ledger: only an invite that is a notification candidate
(first placed after the room's horizon) classified `live` rings (PN 1.3.4, 1.9);
records reached through history pagination, context or fetch before the horizon
never ring.

Inputs: `timeline`, `decryption`, `redactions`, `membership`, `roomState`
(the backbone lists only the first three; 6.3). A late room key that decrypts
a waiting invite marks `decryption` for that event in the key's transaction, so
the projection and PN's ledger see the call then, within its lifetime (C87,
C106).

`CallStateReader` gives PN's ring decider (10-process-and-notifications 1.9,
which owns `RingDecision`, ring deadlines, owner-change re-validation and
presentation) the facts it needs, normalised across `version` variants (V11):

```swift
/// One call as committed, for PN's ring decider and the call UI (FabricVoIP, read inside transactions).
package struct CallRecord: Sendable, Equatable {
    /// Room and call.
    package let call: CallKey
    /// Incoming or outgoing for this account.
    package let direction: CallDirection
    /// Caller and the caller's party, when the invite named one.
    package let caller: CallParty
    /// Who the invite is for.
    package let invitee: InviteeScope
    /// Voice or video.
    package let media: CallMedia
    /// Declared lifetime.
    package let lifetime: Duration
    /// Clamped age at receipt (backbone 3.7), or `.unknown(.notReportedByServer)`; never zero by default.
    /// Evidence only: tuwunel computes it from the sending server's clock (backbone F21).
    package let ageAtReceipt: Knowledge<EventAge>
    /// How the invite reached the store (diagnostic; PN's candidate classification decides ringing).
    package let arrival: Arrival
    /// Settlement so far.
    package let phase: CallRecordPhase
    /// Who answered, if anyone.
    package let answer: AnswerState
}

/// Whether this account has a call in progress (PN shows a silent call-waiting alert then).
package enum ActiveCallState: Sendable, Equatable {
    /// No answered, unsettled call younger than 4 hours of server age.
    case none
    /// A call in this room is answered and not hung up.
    case active(CallKey)
}
```

`ActiveCallState` ignores answered calls older than 4 hours without a hangup
(a peer that vanished mid-call), so a stale record cannot silence future rings
forever.

An undecryptable event cannot be recognised as a call before decryption, so no
client can ring for it; to-device keys are applied before room events in the
same transaction (backbone 2.2) and a late key re-runs the projection, so the
ring starts the moment decryption succeeds within the lifetime (PN adds the
encrypted-DM placeholder rule, its 1.9). While an incoming call is ringing the
owner keeps long-polling as usual (V3, V10).

#### 1.6.4 Call sessions (UI role only)

`CallSessionRegistry` (actor) holds at most one session per room and at most
one session in `connecting`, `connected` or `renegotiating` at a time; an
incoming invite during an active call is presented as "call waiting" in the
call window (the system notification is posted as usual), never dropped (V6).
Views observe sessions and never own them; closing windows or switching rooms
cannot create, mute or end a session (V4).

```swift
/// One call's lifecycle on this device. Every phase has a transition to `ended`.
package enum CallSessionPhase: Sendable, Equatable {
    /// Local media and the offer are being prepared. An incoming invite for the room now wins (glare rule 1).
    case preparingInvite(CallSetup)
    /// Invite sent; waiting for an answer until its lifetime ends.
    case inviting(OutgoingInvite)
    /// An incoming invite is presented; the user decides.
    case incoming(IncomingInvite)
    /// The user accepted; local media and the answer are being prepared.
    case answering(IncomingInvite)
    /// Offer and answer exchanged; ICE and DTLS in progress.
    case connecting(ConnectedParty, since: ContinuousClock.Instant)
    /// Media flowing.
    case connected(ConnectedParty, MediaState)
    /// `m.call.negotiate` in progress; this device is polite iff it is the callee (spec politeness).
    case renegotiating(ConnectedParty, Negotiation)
    /// Terminal; capture, power assertion and peer connection are released on entry.
    case ended(CallEndReason)
}
```

| Phase | Event | Action | Next |
|-------|-------|--------|------|
| none | user starts a call (2-member room) | `party_id` = 8 random alphanumerics; prepare engine | `preparingInvite` |
| `preparingInvite` | offer ready | send invite (`version: "1"`, `lifetime: 90000`, `invitee`, offer with candidates gathered within 200 ms) | `inviting` |
| `preparingInvite` | incoming invite for the room | abandon own offer, reuse local media, answer the incoming call | `answering` |
| `inviting` | incoming invite for the room | compare call IDs bytewise; the lesser call survives; if it is the incoming one, hang up own and answer it | `answering` or unchanged |
| `inviting` | first `m.call.answer` | send `select_answer` naming its party; accept answer | `connecting` |
| `inviting` | later answers from other parties | ignore (those devices end on our `select_answer`) | unchanged |
| `inviting` | `reject` | send `select_answer` naming the reject's party (untracked), so a device that already answered stops (spec `m.call.reject`) | `ended(.rejected)` |
| `inviting` | lifetime elapsed | send hangup `invite_timeout` | `ended(.inviteTimeout)` |
| `incoming` | user answers | prepare engine with the invite's offer | `answering` |
| `incoming` | user declines | send `m.call.reject` | `ended(.declined)` |
| `incoming` | caller hangup, own answer elsewhere, lifetime | | `ended(...)` |
| `answering` | answer ready | send answer (candidates within 200 ms) | `connecting` |
| `connecting`, `connected`, `renegotiating` (callee) | `m.call.reject` from another device of the account | remember its party | unchanged |
| `connecting`, `connected`, `renegotiating` (callee) | `select_answer` naming a remembered reject | send nothing | `ended(.declinedElsewhere)` |
| `connecting`, `connected` | `select_answer` naming another party | send nothing | `ended(.answeredElsewhere)` |
| `connecting` | ICE connected | begin power activity | `connected` |
| `connecting` | 30 s without ICE connection | send hangup `ice_failed` (no media connection was established) | `ended(.iceFailed)` |
| `connecting` | ICE failed | send hangup `ice_failed` at once | `ended(.iceFailed)` |
| `connected` | ICE disconnected 5 s (5 s after this device last answered the peer's offer, when that is later), ICE failed, or a network epoch change (wake, path restored, primary interface changed: the request coordinator's `epochAdvances()`, which `AccountCallRunner` hands to `CallSessionRegistry.networkChanged()`; the runner subscribes when its task starts, so an epoch change before that is not seen, which loses nothing, since no call is connected before the account's call tasks run: a decision, not a gap, 2026-11-17) | ICE restart through `m.call.negotiate`, as often as these come | `renegotiating(.iceRestart)` |
| `connected`, `renegotiating(.iceRestart)` | 30 s since the connection was lost, whatever restarts ran meanwhile (`CallSession.outageLimit`; Slack and FaceTime hold a call about as long) | send hangup `ice_timeout` (media had been exchanged; "even if the ICE renegotiation itself failed", spec `m.call.hangup`) | `ended(.iceTimeout)` |
| `connected` with a version 0 peer | any interruption | no ICE restart; ICE failed ends the call at once, a disconnection 30 s after it began | `connected` or `ended(.iceTimeout)` |
| `renegotiating(.iceRestart)` | answer applied and ICE connected | | `connected` |
| `renegotiating(.iceRestart)`, descriptions applied, ICE not connected | a network epoch change | a fresh ICE restart at once | `renegotiating(.iceRestart)` |
| `renegotiating(.iceRestart)`, offer or answer being made or awaited | a network epoch change | remember it; once the descriptions are applied with ICE still not connected, a fresh ICE restart at once (what was gathered may predate the change) | unchanged |
| `renegotiating(.iceRestart)` begun while ICE was connected | 15 s without its answer applied (`restartPatience`) | roll the offer back; the call goes on over the connection it has | `connected` |
| `connected` | user holds (`CallMediaChange.hold`) | replace every sender's track by none, turn sending transceivers `sendonly` (`recvonly` ones `inactive`), negotiate offer; hold `local` at once | `renegotiating(.hold)` |
| `connected`, held locally | user resumes | restore the tracks and directions, negotiate offer | `renegotiating(.resume)` |
| `connected`, voice call | user turns on the camera | start the camera in the call's `m.usermedia` stream, negotiate offer | `renegotiating(.addVideo)` |
| `connected`, call placed by sharing, peer describes its streams | user turns on the camera | start the camera in a second `m.usermedia` stream (the microphone stays in the `m.screenshare` stream), negotiate offer | `renegotiating(.addVideo)` |
| `connected`, not placed by sharing, peer describes its streams | user shares a screen | start the screen in a second, video-only `m.screenshare` stream, negotiate offer | `renegotiating(.addVideo)` |
| `connected`, sharing during the call | Stop Sharing (the control, the system's menu bar item, a closed shared window) | stop the track and capture, send `video_muted` true untracked, then remove the sender and negotiate offer without the stream | `renegotiating(.removeStream)` |
| `renegotiating` (any purpose but ICE restart) | answer applied | keep the change; a resume clears the local hold | `connected` |
| `renegotiating` (any purpose but ICE restart) | the 90 s lifetime the offer declared passed, or the engine refused | roll the offer back and undo: a hold restores the tracks, a resume leaves the call held, an added track is stopped, a removed stream stays muted; nothing is hung up | `connected` |
| `connecting`, `connected` | negotiate offer | answer with an `m.call.negotiate` answer; the peer's already negotiated audio turned `sendonly` or `inactive` is a remote hold (a new send-only `m.screenshare` section is not), its sending video is the remote video | unchanged |
| `renegotiating`, callee | negotiate offer (collision) | polite: give up an own change (undone as above) or turn an ICE restart into answering, then answer | `connected` or `renegotiating(.iceRestart)` |
| `renegotiating`, caller | negotiate offer (collision) | impolite: ignore | unchanged |
| `renegotiating`, awaiting its answer, after this device gave up an offer of its own unanswered in this call (`CallSession.givenUpOffers`) | negotiate answer the server says was sent more than 30 s before this negotiation began (its known age plus its wait for a key exceeds the time since the negotiation started by more than `staleAnswerMargin`, a margin for two servers' clocks; an unknown age says nothing) | ignore: it answers the offer given up; one answer is ignored per offer given up. A call that gave up no offer applies every answer, whatever its age reads | unchanged |
| `connecting`, `connected`, `renegotiating` | the engine's answer to a negotiate offer of the peer that the call answered outside a negotiation of its own | send it as that offer's answer; a negotiation this device began meanwhile goes on (the engine makes answers in the order asked, and the session counts the ones it owes the peer, `CallSession.plainAnswers`) | unchanged |
| any established | negotiate whose known age (plus its wait for a key) reached its `lifetime`, or any negotiate of a version 0 call | ignore, send nothing | unchanged |
| any non-ended | user hangs up | send hangup `user_hangup` | `ended(.localHangup)` |
| any non-ended | remote hangup, or the other party leaves the room | | `ended(.remoteHangup(reason))` |
| any non-ended | capture or engine failure | send hangup `user_media_failed` | `ended(.mediaFailed(reason))` |
| any non-ended | a signalling send whose transmit request has been attempted and has not succeeded within 10 s of its first attempt (time spent before the first transmit attempt, waiting for key shares or the once-per-boot identity gate, does not count, attack R1-IC-12), or an invite or answer still unsent when the invite's lifetime ends | cancel pending signalling intents; then, when this device had submitted its invite (`inviting`) or its answer (`connecting` and later), one untracked `m.call.hangup` (`user_hangup`), which its send's retry delivers when the network returns | `ended(.signallingFailed)` |
| any non-ended | any ending | first cancel the call's sends still waiting from earlier steps (candidates, negotiations, metadata), then send what this step sends (a reject, a `select_answer`, the hangup): nothing about a call that is over reaches the other person but its hangup | `ended(...)` |
| `connecting`, `connected`, `renegotiating` | the call answers a negotiate offer of the peer | local candidates collect anew for the answer (once the earlier batching finished; always when this device's own restart turns into answering, whose candidates belong to the offer it gives up); an own offer rolled back drops the candidates gathered for it | unchanged |

Signalling sends are commands into DC's room-send intent kind (backbone 10.4)
on a dedicated lane per call (`LaneKey.call(RoomId, CallID)`, requested, 6.3):
invite, candidates and hangup stay ordered among themselves, and a parked text
message at the head of the room's lane can never hold a call event back.
Encryption in E2EE rooms is EncryptionService's, as for any event.

Candidates (spec batching): candidates gathered within 200 ms are embedded in
the invite or answer SDP; later ones are batched for 2 s after an invite or
500 ms after an answer, the rest are sent when gathering completes, followed by
the end-of-candidates marker (an empty `candidate`). Remote candidates for a
party not yet known are buffered until its answer or `select_answer`. Peers
that embed every candidate in the SDP (aiortc, E7) need nothing more.

Interop (V11): `version` accepted as `"1"`, `1` or `0` (v0 invites without
`party_id`, no `select_answer`); sent as `"1"`. Only the number `0` is version 0;
every other value, the string `"0"` included, is version 1 (`voip_events.md`
lines 15-17). `ConnectedParty.level` is `legacy` when the peer's invite (callee)
or selected answer (caller) is version 0: such a call never restarts ICE,
ignores received negotiations and offers no negotiated control, so a
version 0 peer is never sent `m.call.negotiate`.

Renegotiation (CR-W14-50, spec `m.call.negotiate`): `CallSessionRegistry.change(_:in:)`
(or `requestChange(_:in:)`, whose `ChangeRequest.outcome()` is collected later)
takes a `CallMediaChange` (`hold`, `resume`, `turnOnCamera(CameraSource)`,
`startSharing(ScreenShareSelection)`, `stopSharing`) and returns a
`MediaChangeOutcome` (`changed`, `unavailable`, `failed(capture | negotiationFailed
| callEnded)`) once the peer answered, the negotiation failed or the call ended;
a failed removal is `changed`, since sharing stopped. A change starts only while
`CallSessionPhase.controls` (`NegotiatedControls`: `hold`, `camera`, `sharing`,
each `absent`, `disabled` or `enabled`) enables it: no control before an answer
is selected or with a version 0 peer; the camera in a voice call, or in a call
placed by sharing whose peer describes its streams; sharing in a call not placed
by sharing whose peer describes its streams; all disabled while connecting or
renegotiating, the camera and sharing also while either side holds. The power to
send `m.call.negotiate` in the room is the window's fact (W14.12, CR-W14-17
"Gating"). `Negotiation` carries its `NegotiationPurpose` (`iceRestart`, `hold`,
`resume`, `addVideo(VideoAddition)`, `removeStream(LocalStream)`); only the ICE
restart ends the call (30 s after the connection was lost, `IceLink.interrupted`
keeping the outage's start across every restart and every other negotiation; a hold,
resume or stream change begun or running during an outage ends the call at that same
instant, not at its own lifetime), every other
purpose fails after the 90 s lifetime it declared (the sender's rule of
`m.call.negotiate`'s `lifetime`). `ConnectedParty` keeps the change across
phases: `stream` (a voice call's stream gains video), `added` (the second
stream), `hold` (`HoldState`: `none`, `local`, `remote`, `both`) and
`remoteSends` (the peer's latest offer's video and audio sections); its `media`
is derived, video while either side negotiated sending video. Fabric never sends a
downgrade: camera off in a video call is the `video_muted` mute. The window shows
a renegotiation that is not an ICE restart as connected, not reconnecting. Unknown hangup reasons are
kept raw. `sdp_stream_metadata` absent means a single stream (spec
compatibility rule).

Streams (spec "Streams", CR-W14-17, CR-W14-36): a call sends exactly one
stream, `CapturePlan.stream`: `fabric-usermedia` with purpose `m.usermedia`
(the microphone and the camera or synthetic picture), or, for a call placed
by sharing, `fabric-screenshare` with purpose `m.screenshare` holding the
microphone's audio and the screen's video (a recorded deviation from
`sdp_stream_metadata.yaml`). The invite, the answer and every
`m.call.negotiate` carry its `sdp_stream_metadata` entry, with `audio_muted`
and `video_muted` true for a muted or absent track. A mute change of an
established call that changes the entry is sent untracked as
`m.call.sdp_stream_metadata_changed`, so a refused one leaves the mute and
the call as they are; a mute changed while the invite rings is applied at
once and sent again in one metadata change right after the answer is
selected. On receipt, `InviteSignal`, `AnswerSignal` and `NegotiateSignal`
carry a `RemoteStreamDescription` (`.notDescribed`, or the decoded entries
with unknown purposes kept), and `.streamMetadataChanged` carries the new
entries. The call's description is fixed to `.notDescribed` when the
peer's invite (callee) or selected answer (caller) has none; otherwise each
negotiation or metadata change of the selected party replaces it, and other
parties' and own echoes are ignored. The session hands it to the engine
(`describeRemoteStreams`, effect `describeRemote`) before the description it
came with is applied. An invite that lists an `m.screenshare` stream and no
`m.usermedia` stream (`RemoteStreamDescription.placement == .bySharing`) is
answered by `RegistryCallActions` with the microphone and no camera. A
capture that fails while the invite is still being prepared ends the call
with nothing sent, not even a hangup.

App-role composition (W12.1, CR-W12-5): each account the window opens gets
its `AccountCalls`: one registry over the process's one `WebRTCCallEngine`
(constructed with the first account, its factory created at the first
prepared call), `RoomCallSignals` as the `CallSignalSender` (a
`sync.sendRoomEvent` command on `SendLane.call`; the send's `outgoing` row
moving to `sending` reports the first transmit attempt, `sent` or the
reconciled `event_txn` link reports delivery, `failed` reports refusal; one
follower task re-reads the pending sends at each commit of the account's UI
feed), `CallIntake` (at each commit of the UI feed, the events after the last
one read whose `first_arrival` is a live or catch-up sync: `m.call.*` events
and decrypted encrypted events go to `receive(_:in:age:sinceReceipt:joinRule:)`
with their `unsigned.age`, the time since receipt (an encrypted event without its
key is looked at again for 90 s, and its wait travels apart from its age) and
the room's `m.room.join_rules` read in the same read transaction; a member's
leave or ban goes to `memberLeft`, any other member event to nothing; the intake starts after the newest event stored when the
account's calls are built, so history never reaches a session), the TURN cache
(told of each received invite) and the `CallSurfaceCoordinator`. The
registry, intake and follower run in the composition's task tree after the
first frame. A notification's call action (`Destination.call`) shows the room
and then opens the call window, answers or declines; an invite that arrived
before the app started is read from the `call` row while its phase is
`invited` and handed to the registry first.

Presentation (R149): the registry presents an invite only under PN 1.9's ring
rules, through the `InviteLiveness` FabricVoIP shares with `RingDecider`: not in
a room whose join rule is `public`, not with less than 10 s of ring time left,
the ring time being min(lifetime, 120 s) − min(age, 10 s) − time since receipt,
or min(lifetime, 60 s) − time since receipt without an age; the presented
invite expires when that time has passed. A call-waiting invite follows the same
rules. An invite read back for a notification's action has no receipt time in
the store and counts from the action.

TURN: `TurnCredentialCache` (actor, UI role only) fetches `/voip/turnServer` at
call setup when its entry is older than half its `ttl` (seconds), and when a
ring arrives; 404 means `confirmedAbsent` (host and reflexive candidates only),
rechecked after 6 hours. Each URI is validated alone (`stun`, `stuns`, `turn`,
`turns`; host; port 1 to 65535; `transport=udp|tcp` only on `turn`/`turns`,
stripped from `stun`); invalid URIs are dropped with a `notice` line and the
call proceeds with the rest, because one invalid URI makes WebRTC reject the
whole configuration (V8). This is an idempotent read with an in-memory cache,
not an intent (6.2 F-6). The fetch runs as a task of its own: a ring only
starts it (the intake and the rings still open at launch), and a call being set
up waits for it at most `setupPatience` (3 s), then prepares its media with what
the entry holds (none while it is empty) and the fetch goes on for later calls.
The app's requests carry the account's token only once it owns the account, so
at launch, while the agent still yields, the fetch can wait for the hand-over;
without the bound an answer to a call ringing at launch waited for it until the
invite ran out.

A call outlives the credentials it started with, and WebRTC asks the relay again only when it gathers again, at an
ICE restart. So every restart first hands the peer connection the servers the cache holds then
(`CallSessionEffect.refreshIceServers`, `CallMediaEngine.setIceServers`, WebRTC's `setConfiguration` with the rest of
the configuration kept), fetched first when they are past half their `ttl` (the same 3 s bound). While a call holds a
media session the registry also wakes when the held credentials reach half their `ttl`
(`IceServerSource.untilRefresh`) and starts a fetch without waiting for it (`prefetch`), so a restart rarely waits;
while that fetch has not landed it looks again 30 s later, doubling to 10 minutes.

#### 1.6.5 The media engine protocol

```swift
/// Media for one call session; implemented by FabricCallMedia over WebRTC, by a fake in unit tests.
package protocol CallMediaEngine: Sendable {
    /// Creates a peer connection with these ICE servers and capture plan.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID
    /// Creates and applies a local offer (also for ICE restarts).
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SessionDescription
    /// Replaces the peer connection's STUN and TURN servers; the next gathering (an ICE restart) uses them.
    func setIceServers(_ session: MediaSessionID, _ servers: [IceServer]) async
    /// Applies a remote offer and returns the applied local answer.
    func answer(_ session: MediaSessionID, _ offer: SessionDescription) async throws(CallMediaFailure) -> SessionDescription
    /// Applies a remote answer.
    func accept(_ session: MediaSessionID, _ answer: SessionDescription) async throws(CallMediaFailure)
    /// Hold: replaces every sender's track by none and turns sending transceivers send-only (receive-only ones
    /// inactive); resume puts the same tracks and directions back (CR-W14-50).
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async
    /// Starts the capture of an added video track (camera or screen) and adds it to the stream it names; a failure
    /// adds nothing (CR-W14-50).
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure)
    /// Stops an added track's capture and removes its sender (CR-W14-50).
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async
    /// Rolls back an unanswered local offer (a failed or expired negotiation, CR-W14-50).
    func rollback(_ session: MediaSessionID) async
    /// Adds remote candidates; the empty candidate ends remote gathering.
    func addRemote(_ session: MediaSessionID, _ candidates: [IceCandidate]) async
    /// Mutes or unmutes a local track (`microphone`, `camera`, or `screen` for Stop Sharing in a call placed by
    /// sharing; unmuting the screen does nothing, sharing starts again only through `shareScreen`).
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async
    /// Shares a picked screen again in a call placed by sharing: the capture switches to it, the same track sends
    /// it, no renegotiation (CR-W14-36).
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure)
    /// Applies the peer's `sdp_stream_metadata` (CR-W14-36).
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async
    /// Local candidates, gathering and connection states, remote stream changes, stats; a `TrackedStream`, so the
    /// registry's follower parks as a tracked wait (BB 3.7, CR-W13-42).
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent>
    /// Closes the peer connection and releases capture.
    func end(_ session: MediaSessionID) async
}

/// What to capture.
package struct CapturePlan: Sendable, Hashable {
    /// Audio source.
    package let audio: AudioCapture
    /// Video source.
    package let video: VideoCapture
}

/// Audio source of a session.
package enum AudioCapture: Sendable, Hashable {
    /// The system default input (WebRTC's audio device module follows it).
    case microphone
    /// No sending audio track: the audio transceiver is `recvOnly` (E5). Used when microphone access is
    /// denied (the user chose to answer listen-only) and in every automated test.
    case receiveOnly
}

/// Video source of a session.
package enum VideoCapture: Sendable, Hashable {
    /// A camera, system default unless pinned.
    case camera(CameraChoice)
    /// A screen or window chosen in `SCContentSharingPicker`.
    case screen(ScreenShareSelection)
    /// Generated frames carrying a frame counter (tests and the host; unsafe island, 6.4).
    case synthetic(SyntheticPattern)
    /// No sending video: `recvOnly` when the remote offers video, absent otherwise. Voice calls always
    /// use this; answering a video call never requires a camera (V7).
    case none
}

/// Distinct media failures; a peer-connection or TURN problem never reads as a microphone problem (V8).
package enum CallMediaFailure: Error, Sendable, Equatable {
    /// The user denied this permission.
    case permissionDenied(CaptureKind)
    /// No such device.
    case noDevice(CaptureKind)
    /// The device is in use or failed to start.
    case deviceUnavailable(CaptureKind)
    /// WebRTC rejected a description (SDP) with this message.
    case negotiationFailed(EngineMessage)
    /// The ICE server configuration was rejected even after dropping invalid URIs.
    case iceConfigurationRejected
    /// The session ID is unknown (a Fabric bug).
    case unknownSession
}
```

#### 1.6.6 FabricCallMedia over WebRTC

- Isolation: `WebRTCCallEngine` is `@MainActor`, and every WebRTC object
  (factory, sources, capturers, peer connections, retained track wrappers)
  lives in it, the single domain E2 requires. The main actor is chosen because
  the remote view (`RTCMTLNSVideoView`, an `NSView`) must be added as a
  renderer to a track wrapper, and both must live in one domain; WebRTC's ObjC
  wrappers forward work to WebRTC's own signalling and worker threads, and
  capture, encode, decode and network I/O never run on the main thread.
  Delegate callbacks arrive through `DelegateBridge` (E2) as `Sendable` events
  on an `AsyncStream`. Each engine call is only a few WebRTC API dispatches;
  a main-thread interval is a signpost and report figure, never a test
  failure (backbone 6.2); the factory is created when the first
  call is prepared or a ring arrives, never at launch.
- Track wrappers: the engine stores every `RTCVideoTrack` it renders and
  releases it only when the session ends (E6).
- Capture authorisation (`CaptureAuthorizer`): status from
  `AVCaptureDevice.authorizationStatus` for the camera and the microphone
  (`CaptureAccessProvider` takes a `CaptureDevice`, which has no screen); the
  app requests their access before capture (`AVCaptureDevice.requestAccess`).
  A screen is neither preflighted nor requested (CR-W14-17, CR-W14-36):
  `SCContentSharingPicker` is the consent, and only ScreenCaptureKit's
  user-declined error, when capture starts, fails as
  `permissionDenied(.screen)` (`ScreenCaptureRefusal`); every other start
  failure is `deviceUnavailable(.screen)`. The test host's policy is
  `neverRequest`, which yields `receiveOnly` audio and `none` or `synthetic`
  video, so no automated test can trigger a TCC prompt (E5). A suite bundle's
  is `syntheticMicrophone`, which keeps the microphone (its silent audio
  device records a tone) and otherwise narrows as `neverRequest` does.
- Audio devices (`CallAudioDevices`): the app's factory plays and records
  through WebRTC's default audio device module, the Mac's default output and
  input (`CallMediaConfiguration.app`). Every test, the test host and a suite
  bundle (`.automated`, `.suiteBundle`) build it over `SilentAudioDevice`
  (`RTCPeerConnectionFactory(encoderFactory:decoderFactory:audioDevice:)`;
  the protocol's header, which the macOS slice leaves out, is declared again
  in `FabricWebRTCAudio`): WebRTC's module starts and stops playout and
  recording on it and nothing opens, and while a session's media is connected
  the engine's `SilentAudioPump`, a tracked tick loop on the engine's clock,
  calls
  `tick()` every 10 ms, which pulls the mixed received audio as a speaker's
  render callback would (so WebRTC decodes it and measures its inbound
  `audioLevel`) and drops it, and delivers 10 ms of a 440 Hz tone while
  recording runs. `audioDevices()` reports which devices the factory uses and
  what the silent one played (samples and the loudest) and recorded, the
  record the call tests assert instead of a speaker. No test makes a sound.
- Device gate (`SystemDeviceGate`): an engine whose configuration names the
  Mac's devices (`.system` audio or `requestWhenNeeded`) opens them only in
  the shipping app, an application bundle without `FabricTestSuite`; in a
  test process, a suite bundle or an unbundled `swift run Fabric`, `prepare`
  fails with `outsideTheBundledApp` (logged "devices are available only in
  the bundled app", never a microphone fault) before the authoriser asks
  anything or a factory exists, and `prewarm` creates none. A test engine
  asks nothing (`NoCaptureAccess`) and its screen picker is
  `SilentContentSharingPicker`, which never shows a window. The same gate
  stands in front of the app's other outputs: outside the shipping app
  `SystemAlertSounds` records the alert sound it refused instead of beeping,
  the capture prompt answers `denied` without asking, the system's screen
  picker never presents, the verification camera (`SystemQRCodeCameras`)
  refuses before it reads access, and a media viewer shown on screen
  (`AVMediaViewers`, whose owners must name a presentation) keeps its player
  paused and counts the refusal; a suite bundle's notification presenter
  posts every notification without sound and never asks for the permission
  (`NotificationSounds`, read from the bundle). The windows read cameras,
  capture permissions and the verification camera from
  `InterfaceParts.capture`, the Mac's only in the shipping app. Lint L41 keeps test code off
  the shipping app's configuration, on-screen media viewers and every sound
  and capture API. Its one approved exception (docs/TESTING.md section 2
  "Devices") is the opt-in `GlassScreenCheck` capture of the glass probe
  shell's window, which no call media test reaches.
- Cameras: `RTCCameraVideoCapturer` with the system default unless pinned; a
  pinned camera that disappears falls back to the default; device
  connect/disconnect notifications re-evaluate. Audio input and output follow
  the macOS defaults (WebRTC's audio device module).
- Screen share: `SCStream` sample buffers → `CMSampleBufferGetImageBuffer` →
  `RTCCVPixelBuffer` → the screen source. A call placed by sharing (A105,
  CR-W14-36) is `AccountCalls.startScreenShare(_:in:)` over the picked
  content `AccountCalls.registerScreenContent(_:)` handed over as
  `PickedScreenContent` (only FabricCallMedia may import ScreenCaptureKit,
  lint L1): the plan is `CapturePlan(audio: .microphone, video:
  .screen(selection))`, every track joins the one `fabric-screenshare` stream,
  a selection the engine does not hold is refused as
  `captureFailed(.noDevice(.screen))` before anything is prepared, and a
  capture refused when it starts is `captureFailed` with that failure.
  `setMute(_, .screen, .muted)` (Stop Sharing) disables the track and stops
  the capture without renegotiating, and an `SCStream` that stops on its own
  (the system's menu bar item, a closed shared window) reports
  `CallMediaEvent.screenShareStopped`, which the session takes as the same
  Stop Sharing, so the call goes on. Unmuting the screen through `setMute`
  is ignored: the restart from the picker, or other content picked while
  sharing, is `AccountCalls.shareScreen(_:in:)` →
  `CallSessionRegistry.shareScreen(_:in:)`, which queues the session effect
  `shareScreen` (in order with the session's other engine operations) and
  returns a `ScreenShareOutcome`: the engine's `shareScreen` stops the
  running `SCStream` and starts one on the new content feeding the same
  source and track, and only once it runs does the session send `video_muted`
  false (while the invite rings, after the answer is selected). A refusal
  (`noDevice(.screen)` for content no longer picked, `permissionDenied(.screen)`
  for the user-declined error, `deviceUnavailable(.screen)` otherwise) leaves
  the screen muted and sends nothing; `noScreenStream` answers a call not
  placed by sharing. Neither path touches the SDP (CR-W14-17 (1)). The camera
  of a call placed by sharing (a second, camera-only `m.usermedia` stream) and
  a share during any other call (a second, video-only `m.screenshare` stream)
  are added through `addVideo` and `m.call.negotiate` and removed through
  `removeVideo` (CR-W14-50): `LocalMedia` keeps each added track with the
  sender `addTrack` returned, mutes it with the track of its kind, and stops it
  on removal and at `stop()`; Turn On Camera in a voice call adds the camera
  to the call's own `fabric-usermedia` stream the same way. Under
  `.automated` only synthetic frames are added.
- Hold (CR-W14-50): `MediaSession.setHold(.hold)` records each transceiver's
  track and direction, sets every sender's track to none (`RTCRtpSender.track
  = nil`, WebRTC's `replaceTrack`) and turns `sendrecv` into `sendonly` and
  `recvonly` into `inactive` through `TransceiverDirectionIsland.swift` (BB 1.6:
  `setDirection:error:` is the only setter and takes an out-pointer); resume
  restores both, so each track keeps its `isEnabled` (mute). A sender removed
  while held (`MediaSession.removeSender`) has no track for WebRTC's
  `removeTrack` to drop, which then changes nothing, so its held record is
  rewritten instead: no track, the direction without sending (`sendrecv` to
  `recvonly`), and the transceiver takes that direction's held form. Resume
  never sends a removed stream again and leaves its section receive-only, as a
  removal outside a hold does.
  `rollback` sets a rollback description while the session has a local offer.
- Remote streams (A104, CR-W14-36): `RemoteRouting` decides from the
  applied remote description's sections (`RemoteSections`: each section's
  `a=mid`, kind, direction and first `a=msid` stream) and the peer's
  `RemoteStreamDescription` which remote media is used. Streamless tracks are
  ignored; a peer that does not describe its streams gives only its first
  incoming stream, as the camera; a peer that does gives the streams it lists
  as `m.usermedia` or `m.screenshare`, and unlisted or unknown-purpose
  streams are ignored. The audio of every stream given plays, whatever its
  `audio_muted` or `video_muted`; an ignored audio track is disabled. The
  video of the first stream given of each purpose feeds that purpose's
  renderers (`remoteVideoView(for:view:)`, `remoteVideoFrames(of:view:)` with
  `RemoteVideoPurpose`), so a shared screen never draws as the camera; a
  stream whose `video_muted` is true feeds none. The routing is recomputed
  when a description is applied, the receivers change or the peer redescribes
  its streams, and the engine reports it as `CallMediaEvent.remoteMedia`
  (`RemoteMedia`: per purpose absent, or present with its audio and its
  video drawn, muted or none), which `MediaState.drawn` keeps for the call
  window. The display stays awake while any remote video is drawn, and the
  setup interval ends at connection when no camera video is drawn.
- Power: `ProcessInfo.beginActivity` with `.userInitiated`,
  `.idleSystemSleepDisabled` (and `.idleDisplaySleepDisabled` for video) from
  ICE connected until `ended` (V10, 1.6.4); safe API, no IOKit.
- Surface (CR-W8-1): `CallMediaConfiguration`, `CaptureAccessPolicy`,
  `CallAudioDevices`, `SystemDeviceGate`, `CaptureAccessProvider` with
  `CaptureDevice`, `PickedScreenContent`, `RemoteVideoPurpose`, and the
  engine's `prewarm`, `registerScreenContent`, `forgetScreenContent`,
  `holdsScreenContent`, `remoteVideoView` (also per view), `localPreview`,
  `setStatisticsSampling`, `statistics`, `remoteVideoFrames` (also per view),
  `audioDevices` and `resources` (CR-W14-36).
- Stats: `statistics()` every 2 s only while the call window is visible
  (quality indicator). The engine takes the composition's `TimeSource`
  (`WebRTCCallEngine(configuration:time:)`, CR-W13-42): the quality sampler
  and the synthetic capture are tick loops on its continuous clock, tracked
  roots of its activity that the sampler and the capture own and cancel
  (BB 6.4, 3.7), so a test on a manual clock sees exactly one sample after
  exactly 2 s and exactly 31 synthetic frames in 1 s (frames are due on the
  grid `n / 30` s after start and stamped with the point they were due at).
  A late tick (a main-actor stall, or a machine sleep, which the continuous
  clock counts) is followed by the first grid point after the clock's
  reading, never by the ticks it missed: like the DispatchSource timers the
  loops replaced, missed ticks merge into one, so a call window left open
  across an hour of sleep takes one sample on wake, not 1,800, and the
  synthetic capture draws no burst on the main actor (`TickGrid`).
  WebRTC's statistics answer is an
  `ExternalWait`; a sample answered after sampling paused is dropped. The
  engine's event streams and `remoteVideoFrames` are `TrackedStream`s.

#### 1.6.7 Call UI

AppKit `CallWindowController` (floating panel): remote video in
`RTCMTLNSVideoView`, local preview from the camera capturer's
`AVCaptureSession` (`AVCaptureVideoPreviewLayer`), labelled controls (mute,
camera, screen share, hang up, device menu; screen share is shown disabled with `UnavailableReason.chosenBeforeTheCall` and the device menu pins `CameraChoice` for the next call, CR-W11-5). CR-W14-17 replaces the always-disabled screen share control: W14.12 builds DESIGN 3.25's states (sharing during a call, a call placed by sharing, hold, the voice to video upgrade, remote camera off and remote screen share), each gated by the call's facts there. The incoming-call alert is PN's
system notification with Answer and Decline; Decline sends `m.call.reject`
through a command from whichever process received the action; Answer
activates the app with `Destination.call(account, room, call, .answer)`; Call
Back on a missed-call notification opens `.callBack`, which starts a new call.
When the app is frontmost an in-app panel mirrors the ring silently (the
system ring is the only ringing sound, PN 1.9). The mirror shows only what the
system ring would ring for: the registry presents an invite under the same
`InviteLiveness` rule and the same public-room rule `RingDecider` applies
(1.6.4 "Presentation", R149).

### 1.7 Rich text and text layout

#### 1.7.1 One content pipeline

```
decrypted content (DC: Decoded<RoomMessageContent>, edits already applied by the relations projection)
  ├─ ReplyFallback.strip, once, when m.relates_to.m.in_reply_to is present (<mx-reply> and leading "> " lines)
  ├─ format == org.matrix.custom.html ─▶ HTMLTokenizer ─▶ TreeBuilder ─▶ Sanitizer ─▶ RichDocument
  └─ otherwise body ─▶ PlainBodyParser (paragraphs, line breaks, LinkScanner) ─▶ RichDocument
RichDocument ─┬─▶ AttributedBuilder + TextLayoutEngine (timeline, composer, thread and search rows)
              ├─▶ PlainProjection(.notification | .preview | .accessibility | .searchIndex | .export)
              └─▶ HTMLSerializer (outgoing messages and edits)
```

No surface parses HTML or interprets text itself (Law 18, RENDER-06). The
receiving side never interprets `body` as Markdown (RENDER-03).
`NSAttributedString(html:)` and WebKit are never used (lint ES3).

#### 1.7.2 The document

```swift
/// Sanitised rich content: the only representation of message text any surface consumes.
package struct RichDocument: Sendable, Hashable {
    /// Top-level blocks.
    package let blocks: [RichBlock]
}

/// Block content.
package indirect enum RichBlock: Sendable, Hashable {
    /// A paragraph.
    case paragraph([RichInline])
    /// `h1` to `h6`.
    case heading(HeadingLevel, [RichInline])
    /// `blockquote`.
    case quote([RichBlock])
    /// `pre`/`code`; language from `class="language-*"`.
    case codeBlock(CodeLanguage, UserText)
    /// `ul` or `ol` with `start`.
    case list(ListStyle, items: [[RichBlock]])
    /// `table` with optional caption, header and body rows.
    case table(RichTable)
    /// `details`/`summary`, collapsed by default.
    case details(summary: [RichInline], body: [RichBlock])
    /// `hr`.
    case rule
    /// `div data-mx-maths`: the LaTeX source and the sender's HTML fallback. The timeline typesets the source
    /// (W12.6, CR-W12-99); a source the typesetter cannot set shows the fallback, and the source in monospace only
    /// when the fallback shows nothing (`MathsDisplay`, CR-W3-16).
    case maths(source: UserText, fallback: [RichBlock])
}

/// Inline content.
package indirect enum RichInline: Sendable, Hashable {
    /// Text, entities already decoded exactly once.
    case text(UserText)
    /// Bold, italic, underline, strike, superscript, subscript, inline code.
    case styled(InlineStyle, [RichInline])
    /// A web or Matrix link (allowlisted schemes only).
    case link(LinkTarget, [RichInline])
    /// A user, room or event mention (matrix.to or `matrix:` target); shown as a pill.
    case mention(MentionTarget, [RichInline])
    /// `data-mx-color` / `data-mx-bg-color` (`#RRGGBB` only).
    case colored(TextColors, [RichInline])
    /// `data-mx-spoiler` with its optional reason.
    case spoiler(SpoilerReason, [RichInline])
    /// `img` with an `mxc` source: drawn at most two line heights tall; `kind` says whether it is a picture
    /// with its declared size or a custom emote (`data-mx-emoticon` present, whatever its value, `title` kept,
    /// no declared size, since it is always sent at height 32) (`image_packs.md`).
    case inlineImage(MxcUri, alt: UserText, kind: InlineImageKind)
    /// `span data-mx-maths`: shown like the block form, the fallback in the surrounding style, or the source in
    /// monospace when the fallback shows nothing.
    case maths(source: UserText, fallback: [RichInline])
    /// `br`.
    case lineBreak
}
```

#### 1.7.3 Parsing and sanitising

- `HTMLTokenizer`: a byte-level state machine over UTF-8, O(n), no regular
  expressions; quoted and unquoted attributes; comments, `script`, `style`,
  `template`, `head`, `noscript` and `title` contents dropped; named entities
  from the generated WHATWG table (G7), numeric references, invalid references
  become U+FFFD; decoded once (RENDER-07, the `&amp;amp;` case).
- `TreeBuilder`: open-element stack with implicit closes for `p`, `li`, `td`,
  `th`, `tr`, `thead`, `tbody`; mis-nested inline elements closed to the
  nearest match; void elements `br`, `hr`, `img`; elements deeper than 100 are
  unwrapped into their text (spec limit).
- `Sanitizer` keeps the spec allowlist: `del`, `h1`-`h6`, `blockquote`, `p`,
  `a`, `ul`, `ol` (`start`), `sup`, `sub`, `li`, `b`, `i`, `u`, `strong`, `em`,
  `s`, `code` (`class` with `language-` only), `hr`, `br`, `div`
  (`data-mx-maths`), `table`, `thead`, `tbody`, `tr`, `th`, `td`, `caption`,
  `pre`, `span` (`data-mx-color`, `data-mx-bg-color`, `data-mx-spoiler`,
  `data-mx-maths`), `img` (`src` with `mxc://` only, `width`, `height`, `alt`,
  `title`, `data-mx-emoticon`: present, whatever its value, it makes the image
  a custom emote, `InlineImageKind.customEmote(title:)`, whose declared size is dropped; absent, a picture, `.picture(DeclaredSize)`,
  `image_packs.md`), `details`, `summary`; deprecated `font` maps to `span`. `a href`
  accepts `https`, `http`, `ftp`, `mailto`, `magnet` (spec) and `matrix:`
  URIs (the spec's own URI scheme, handled in-process). `mx-reply` is removed
  with its content. Unknown elements are unwrapped keeping their text. An `img`
  with a non-`mxc` source keeps only its `alt` text; no external fetch is ever
  made (C61).
- Whitespace follows HTML rules outside `pre`; `br` is a hard break and `p`
  separates paragraphs, with no added blank lines (RENDER-12).
- Events are at most 64 KiB (spec size limit), so parsing is bounded; the
  reported target is p50 20 µs for a typical message, 5 ms for a 64 KiB worst
  case (ES-B7, *report only*).

#### 1.7.4 Plain bodies, links and mentions

- `PlainBodyParser`: `\n` is a line break, a blank line separates paragraphs;
  no other interpretation.
- `LinkScanner` (linear, deterministic, the same on every macOS version): web
  URLs (`http`, `https`, `www.` as https), `mailto:`, `matrix:` URIs,
  `matrix.to` permalinks (to mentions or event links), bare Matrix identifiers
  (`@user:server`, `#alias:server`, `!room:server`) by the spec grammar;
  trailing `.,:;!?` and unbalanced closing brackets and quotes trimmed; never
  inside code. A link whose visible text is itself an address (a URL, or a
  word that reads as a host name such as `yourbank.com`) that is not plainly its
  target's host gets a "destination differs" marker (`LinkDisclosure`); hosts
  are compared by `ComparableHost` after normalising case, one trailing dot,
  Punycode (read in both forms), percent-encoding, full-width letters and a
  leading `www.`, and a host holding a direction or invisible formatting
  character, a mixed-script label or a slash look-alike never counts as the
  shown one. An address that misleads whatever the text says (a name before an
  `@`, a look-alike host) is marked too. A click, Open Link and VoiceOver's
  press on a marked link ask first, naming the real host, with Cancel the
  default; a link's tooltip shows the address it goes to, with direction and
  invisible characters percent-encoded.
- `MatrixLink.parse(_:)` is the one parser of matrix.to permalinks and
  `matrix:` URIs (CR-W14-35): it returns the target (`MentionTarget`) and,
  for a `matrix:` URI only, its `action` (`MatrixURIAction.join` or
  `.chat`; `appendices.md` lines 783-784 and 831-844). `join` is kept only on
  a room or event target and `chat` only on a user; a mismatched, unknown,
  empty, differently cased or repeated `action` is ignored without failing
  the parse ("it has no meaning and is ignored otherwise"). matrix.to links
  carry no action. `MentionTarget.fromLink` is its target-only view, which
  pills, `m.mentions` and the HTML round trip use. `LinkScanner`'s
  `.mention` match, the sanitized `RichInline.mention` and the laid-out
  pill's `RegionTarget.mention` carry the action, so a clicked pill reaches
  the window's link path (1.8.2) with the intent;
  `HTMLSerializer` writes a mention with an action back as its `matrix:`
  URI (`MatrixLink.matrixURI`) and every other mention as a matrix.to link,
  so Fabric's own pills serialise byte for byte as before.
- `Permalink.event(_:in:via:)` and `Permalink.room(_:canonicalAlias:via:)`
  (FabricRichText, beside the encoder) write every link Fabric hands out:
  Copy Link, W14.4's Copy Link to Conversation and any Share action. Every
  component is percent-encoded (`appendices.md` 902-914: version 3 event IDs
  hold `/` and `+`), a room with a canonical alias is linked by the alias
  without `via`, and other links carry the servers of FabricSync's
  `PermalinkServers` ("Routing", 966-990: the server of the most powerful
  joined member at 50 or above, a version 12 creator first, then the most
  populous; unique, at most three, never an IP literal or an ACL-denied
  server).
- `MentionExtractor.mentions(in:)` returns the user and room mentions of a
  document (for legacy events without `m.mentions`, and for the composer's
  `m.mentions`), the extraction DC asks for (20-data-core 21.4).
- Mentions render as pills whose names come from the timeline's
  `TimelineMentionNames` (synchronous lookup, no network): a person by the member
  name their messages in a shown conversation carry, or, for a person a shown message mentions
  (its `m.mentions.user_ids` and the person links of its `formatted_body`), the name the store holds
  for them, read with the window's rows by the reader senders are named by (`MentionedPeople`: the
  room's members, then member events stored from pages, searches and lookups), a room by its name in the
  account's room list. A target this Mac does not know shows its identifier
  (`@user:server`, `!room:server`, `#alias:server`), never the link text the
  sender chose, which anyone can make read "#announcements" or "@Alice (IT)". For
  a person a shown row mentions of whom the store holds nothing in the room, the
  timeline asks `EventFetching.resolveMentioned` once, which queues the
  resolution of unknown senders (`SenderLookups`, `ResolveSendersKind`: the
  room's member list for a room of at most 500, else the person's member state,
  from the account's own homeserver only, never a profile; the outcome is kept,
  so no draw or scroll asks again). A name learned after a row was laid out
  changes the row's layout key (`ContentRevision`'s pill texts), so only the rows
  naming that person are measured, typeset and configured again, in place. The
  Threads tab's cards, the conversation list's preview (the summary projection
  names the latest message's pills from the store), search cards
  (`ProjectionPurpose.searchResult`) and notifications read pills the same way. `@room` is drawn as a pill but is no link: no interactive region,
  the arrow pointer, nothing to press, no VoiceOver link element.
- Maths (`data-mx-maths`, `instant_messaging.md`: clients SHOULD support the
  basic LaTeX2e and TeX maths commands and present the fallback for syntax they
  cannot render; owner decision 16, answers 9 and 19; W12.6, CR-W12-99):
  FabricTextLayout's own typesetter (`Sources/FabricTextLayout/Maths/`, no web
  view, no third-party renderer) sets a formula off the main thread inside the
  layout functions like any prepared text. `MathsParser` reads the source into
  a maths list, all of it or nothing: groups, scripts and primes, `\frac`,
  `\dfrac`, `\tfrac`, `\binom`, `\sqrt` with an index, `\left`, `\middle`,
  `\right` and `\big` to `\Bigg`, the Greek letters of LaTeX2e and their
  `var` forms (mapped to the Unicode maths italic letters, capitals upright),
  relations, binary operations, arrows and symbols, large operators with
  `\limits` and `\nolimits`, the named functions and `\operatorname`,
  accents, `\overline` and `\underline`, the maths alphabets (`\mathbf`,
  `\mathbb`, `\mathcal`, `\mathfrak` and the rest, as Unicode maths
  alphanumerics), `\text`, explicit spaces, style switches and the `matrix`
  family, `cases`, `aligned` and `array`. It expands no macros, refuses every
  other command and environment, and bounds the source (4,096 characters), the
  nesting (32) and the item count (2,000), which meets the specification's
  security warning. `MathsTypesetter` lays the list out by the TeXbook's
  Appendix G (styles, the spacing table, rules 11 to 19) with Computer
  Modern's parameters as fractions of the em and the body font's own x-height
  and maths axis (the middle of its minus sign), measuring glyph runs with
  Core Text in the bubble's font, colour and size; the cascade supplies the
  maths code points (STIX Two Math), and `FontRegistryWarmUp` makes those
  fallback fonts once before any parallel layout. An inline formula is set in
  text style as one object character whose run delegate reserves its width
  and, above and below the baseline, the farther of its box's edge and its ink
  (`MathsBox.ink`: a radical's strokes reach past TeX's depth) plus one point
  (`TypesetFormula.inkClearance`), so its ink, antialiased edges included,
  lies inside its line box, which spoilers, the selection and its region are
  drawn from; a block formula is set in display style as its own
  paragraph on the code block background; a formula wider than its column is
  set again smaller, down to half size. Whether a formula is typeset depends
  on its source alone (`MathsFormula.typesets`), never on the width, so the
  spoiler and `details` counters agree with the writer. A source the
  typesetter cannot set is never typeset in part: the formula draws the
  sender's HTML fallback like any other content (body font, its own styles,
  links, pills and spoilers). Only a fallback that shows nothing (no text but
  whitespace, no image, pill, list or `details`) is replaced by the source in
  monospace, a code paragraph for a block, inline code inside a table cell, so
  a message is never blank. `MathsDisplay` (FabricRichText) is that fallback
  rule: the layout, table cells, the spoiler and `details` counters and
  `VisibleText.shown(of:)` (the timeline's one-line text,
  `TimelineText.summary`) follow it. Every formula keeps its source:
  `PreparedText.maths` lists each formula's `MathsRegion` (source, range,
  rectangles, `MathsPresentation` typeset, fallback or source),
  `mathsRegion(at:)` finds the one under the pointer for the source view's
  tooltip, `accessibilityText(in:)` reads every formula as its source,
  `text(in:)` copies a typeset formula as its source, and
  `drawMaths(in:)` draws the typeset formulas after the lines and before the
  decorations over them (`MessageTextView`), so a spoiler still covers one. The composer and the send-time
  check (`VisibleText.of`) and every plain projection (1.7.5) read the source;
  the row's VoiceOver label reads it too, as DESIGN [C41] and owner decision
  16, answer 19 ask (CR-W3-16).
- Mentions are drawn as a pill decoration behind their text in a translucent
  accent tint; links get no decoration, only the link colour (`mentions.md`).
- Inline pictures and received custom emotes (`img` with an `mxc` source,
  `image_packs.md`): the layout reserves the slot (1.7.2) and its
  `.inlineImage` decoration carries an `InlineImage` with the source, the alt
  text and the `InlineImageKind` (an emote's `title`). `MessageTextView`
  asks the timeline's `TimelineInlineImages` once per distinct source of the
  text it shows, at the slot's longer side times the window's backing scale;
  `RepositoryInlineImages` turns that into a `MediaRequest` for the plain
  server thumbnail of `ThumbnailBucket.fitting(_:role: .content)`, role
  `.content`, priority `.visible`, demand `.automatic` (an inline image is
  never encrypted, so the 1.5.6 limit does not apply), over the account's
  `MediaRepository` and its cache pools and authenticated-media path. An
  `img` with any other scheme never becomes an image (the sanitizer keeps
  its alt text), so it is never fetched. The decoded image is drawn
  aspect-fit into the slot, clipped to the slot's 3 pt rounded rectangle;
  the `tertiaryLabel` placeholder fills the slot while it loads and stays
  after a failure. An animated image shows its first frame only: Fabric takes
  the permission to pause animations (`image_packs.md`: clients MAY pause
  animations) for inline images as for image rows. Hovering a slot shows a
  standard tooltip: an emote's `title` (its shortcode), else the alt text,
  none when both are empty. The interest is released with the text: when the
  view shows another text or none (a reused row), when the row view leaves the
  table (`tableView(_:didRemove:forRow:)`; AppKit may keep the view in its
  reuse queue, so the view keeps its text, releases its images and asks again
  when it is shown in the table again), and all at once when the timeline
  stops or shows another room (`releaseAll`), so no inline image interest
  outlives its row's place in the table (C78). W14.5's transcript keeps this fetch and
  adds DESIGN [C41]'s aspect-ratio re-measure and alt-text fallback
  (CR-W11-25).
- Display names are always plain text; a display name that looks like a pill
  or HTML renders literally (RENDER-11); confusable disambiguation is DC's
  (`DisplayName` carries the decision).

#### 1.7.5 Projections and string rules

| Purpose | Rules |
|---------|-------|
| `.notification` | one line, at most 240 grapheme clusters, mentions as display names, spoilers as "spoiler", images as their alt text, no markup or entities |
| `.preview` | first two lines joined, at most 200 grapheme clusters |
| `.accessibility` | full text with localised structure words (quote, code block, list item), spoilers announced as hidden |
| `.searchIndex` | full text including spoiler text and code; mentions as name and ID |
| `.export` | full text with block structure (what Copy writes) |
| `.outgoingBody` | as `.export`, spoilers as `[Spoiler]` / `[Spoiler for reason]`, never their text (the `body` of outgoing messages, CR-W14-46) |

The same document yields identical text in every surface except for length
rules (RENDER-06 test). Truncation and every user-visible string operation work
on `Character` (grapheme clusters); reaction keys are compared byte for byte
(RENDER-08). Emoji-only messages (up to 10 clusters, each an emoji by Unicode
properties: emoji presentation, emoji with VS16, ZWJ or tag sequences, keycaps)
render large with the system emoji font. `BidiIsolation.isolate(_:)` wraps
every user string inserted into a localised template in FSI…PDI; paragraphs
use natural base direction detected per paragraph; copy returns the source text
without added isolates (RENDER-09).

#### 1.7.6 Outgoing content

`ComposerSerializer.document(from:)` (main actor, O(length), composer text
capped at 64 KiB) turns the composer's text storage into a `RichDocument`;
`HTMLSerializer` emits only the allowlisted subset (no wrapping `p` for a single
paragraph, `br` for newlines, `matrix.to` links for pills, a custom emote as
`<img data-mx-emoticon src alt title height="32">` with no `width`, as
`image_packs.md` requires; `RichInline.customEmote(_:)` builds one from a pack
image with the image's `body`, else its shortcode, as `alt` and the shortcode as
`title`); `PlainProjection`
gives `body` with the `.outgoingBody` purpose (pills as display names, quotes
prefixed `> `, list items `- ` or `1. `, a spoiler as the spec's fallback
`[Spoiler]` or `[Spoiler for <reason>]`, English wire strings that are not
localised, the reason revealed like other user text; `instant_messaging.md`
339 to 343). A document with no formatting omits `format` and `formatted_body`.
`m.mentions` lists the pills' users, never the account's own user (outgoing
messages cannot self-notify, `mentions.md` 34 to 36; `OutgoingText.sent(by:)`),
and `room: true` for an `@room` pill. Fabric never sends reply fallbacks. A
send-time check re-parses the produced HTML and requires its plain projection to
equal the composer's visible text; on a mismatch the message is sent as plain
text exactly as shown (C98), except that each spoiler is its fallback there too,
so a spoiler's hidden text never reaches `body` and a spoiler is never sent
without `formatted_body` carrying it. Fabric does not upload a spoiler's text to
the media repository, which the spec only "strongly encourages": in an encrypted
room an `mxc://` link in `body` cannot carry decryption keys, so the text would
go up as plaintext and the server would read what end-to-end encryption hides
(CR-W14-46). Editing
parses the target's `formatted_body` back into the same model; Fabric's subset
round-trips losslessly (property test: document → HTML → document is the
identity), so editing never loses formatting (RENDER-04). An edit carries two
`m.mentions` (spec "Edits of events with mentions"): `m.new_content` holds the
full set of the new version, and the top-level object only the mentions due to
this revision, the users the new version mentions that the edited revision (its
latest applied replacement, or the original) does not, and `room: true` only when
`@room` is newly added; an unchanged set gives an empty top-level object, so an
edit pings no one again. The edited revision's mentions come from the timeline:
`MessageItem.mentions` is the shown revision's own `m.mentions`, or the pills of
its document when it carries none (DC 21.4), and `EditableMessage` hands them to
`ComposerMode.edit(_:mentions:)`.

#### 1.7.7 Markdown as visible shortcuts

The composer is a rich-text editor; Markdown is an input shortcut applied
visibly, never a hidden conversion at send (RENDER-03, C98):

- Applied only when no text is marked, at the moment the trigger is typed, as
  one undo group; one Undo restores the literal characters (I18N-06).
- Block triggers at a paragraph start followed by a space: `- ` or `* ` bullet,
  `1. ` numbered (start from the number), `> ` quote, triple backtick then
  Return code block; `#` to `###` headings only with the "Markdown headings"
  setting (off by default, because `#room` aliases start lines).
- Inline triggers when the closing delimiter is typed, at word boundaries
  only: `**x**` bold, `*x*` or `_x_` italic (never inside a word, so
  `snake_case_name` and URLs with underscores stay literal), `~~x~~` strike,
  `` `x` `` code, `[text](url)` link for allowlisted schemes.
- URLs, Matrix identifiers, pills and code spans are opaque to the scanner.
  Link-reference definitions, raw HTML, LaTeX delimiters and tables are never
  interpreted; typed `<client>` stays text.
- Paste: plain text is pasted literally; rich pasteboard HTML goes through the
  same tokenizer and sanitiser, RTF through `NSAttributedString(rtf:)` mapped
  onto the subset; "Paste as Formatted Markdown" (Edit menu) converts pasted
  Markdown with the same block and inline subset and shows the result before
  sending. The "Format as you type" setting turns all shortcuts off.

#### 1.7.8 Text layout

```swift
/// Everything that fixes a layout result.
package struct LayoutKey: Sendable, Hashable {
    /// Timeline item (event ID or transaction ID for echoes, so the echo and the remote echo share it).
    package let item: TimelineItemID
    /// Bumped by edits, redactions, decryption and name changes of mentioned users.
    package let content: ContentRevision
    /// Column width rounded to whole points.
    package let width: LayoutWidth
    /// Font size and appearance settings.
    package let style: StyleRevision
}

/// The `Sendable` result of measuring one item (computed in parallel).
package struct TextMeasurement: Sendable, Hashable {
    /// Height in points.
    package let height: Double
    /// Number of lines.
    package let lineCount: Int
    /// Link and mention hit regions with their targets.
    package let interactiveRegions: [InteractiveRegion]
}

/// Core Text lines for one item; not `Sendable`. Created off-main and moved once to the main actor.
package final class PreparedText {
    /// Typeset lines with their origins and string ranges.
    package let lines: [PreparedLine]
}

/// Core Text work, always off the main actor.
package enum TextLayoutEngine {
    /// Measures items in parallel (task group of `@concurrent` children).
    @concurrent package static func measure(_ requests: [LayoutRequest]) async -> [TextMeasurement]
    /// Typesets items serially and returns lines for the main actor's cache.
    @concurrent package static func prepare(_ requests: [LayoutRequest]) async -> sending [PreparedText]
}
```

`AttributedBuilder` builds the attributed string inside these functions
(`NSAttributedString` never crosses isolation). Typesetting uses
`CTTypesetterSuggestLineBreak` and `CTTypesetterCreateLine`; calls with
out-pointers (`CTLineGetTypographicBounds`, `CTLineGetOffsetForStringIndex`)
live in the backbone's `CoreTextBridge.swift` island. `PreparedTextCache` and
`HeightCache` are `@MainActor` LRUs keyed by `LayoutKey` (open room plus four
recent rooms for prepared text, ten for heights). Every range used for
drawing, hit-testing and selection is computed from the same attributed string
instance and snapped to grapheme clusters, so no text API ever receives an
invalid range (C97). Reported target: p50 60 µs per typical message (ES-B8,
*report only*).

#### 1.7.9 Fault isolation

Decoding (DC) is total; item building, parsing, layout and cell configuration
are total functions in ES: any input that fails a stage becomes an
`.unsupported(RawEventRef)` item rendering "Unsupported or invalid event" with
View Source, and a `fault` line carries the hash-masked event ID. A failure in
one row cannot affect another row or the process (C97). Fuzz targets in
`FabricRichTextTests` and `FabricTextLayoutTests` run a seeded 10,000-input
corpus (mutated real shapes, lone surrogates, 1,000-deep HTML, 64 KiB bodies,
every RGI emoji sequence) through parse, sanitise, project and layout on every
test run.

### 1.8 UI

#### 1.8.1 AppKit or SwiftUI, per surface

Rule: a surface is AppKit when it is custom-drawn, high-volume, on the
input path, or must be accessibility-audited in-process (E8); SwiftUI only for
forms built entirely from standard controls, hosted in `NSHostingController`.

| Surface | Framework | Why |
|---------|-----------|-----|
| App lifecycle, menus, windows, split view, toolbar | AppKit (`main.swift`, `NSApplicationDelegate`, menus in code) | Launch order under control, no SwiftUI scene graph on the launch path, no nibs under the CLT. |
| Spaces rail, room list, member list, timeline, thread timeline, search results, gallery | AppKit (`NSTableView`, `NSCollectionView`, layer-backed cells, Core Text drawing) | Cell reuse, constant-time heights, anchored updates, in-process accessibility audit. |
| Composer (main, thread, edit) | AppKit `NSTextView` (TextKit 2) | The platform text system: input methods, dictation, spell check, autocorrect, services, undo (Law 18). |
| Quick switcher, autocomplete, emoji picker | AppKit (`NSPanel`, table) | Must take first responder synchronously (DESKTOP-05). |
| Details panel, tapback picker, reply overlay, photo grid, New Message pane (CR-W14-11) | AppKit (`NSSplitViewItem` inspector, `NSPanel`, views in the content pane's overlay slot) | Custom-drawn over the transcript or beside it, with glass, dims and focus return that SwiftUI hosting would not give in-process. |
| Call window | AppKit with `RTCMTLNSVideoView` | WebRTC renderer is an `NSView`. |
| Image viewer, files | Quick Look (`QLPreviewView` in a Fabric-owned window, CR-W11-2) over local files; `AVPlayerView` | System zoom, share, full screen; no tokens leave the process. |
| Sign-in, registration, settings, notifications settings, sessions, security and recovery setup, verification sheets, room settings, create room, invite, directory, space explorer, report, log export | SwiftUI in `NSHostingController` | Forms of standard, inherently accessible controls; lint ES4 requires every `Button`, `Toggle`, `Image` and `TextField` in FabricUI's SwiftUI files to carry a text label or `.accessibilityLabel`. |
| OAuth and SSO | `ASWebAuthenticationSession` | System browser; no embedded web view. |
| Notifications | UserNotifications through PN's poster | System notification centre. |

Form rules of the room forms (CR-W12-89). A topic the user enters is limited to 1,000 characters, counted as
grapheme clusters (`RoomTopicLimit`, FabricSync; `m.room.topic.yaml`: clients "SHOULD limit the length of topics
during both entry and display"), on every entry path: Room Settings' topic (`RoomSettingsModel` refuses the change
with `topicTooLong` before the editor and the backend refuses it again), New Room (`CreateRoomProblem.topicTooLong`,
and the creator refuses a spec over it) and `/topic` (`RoomSlashCommands.setTopic` ends `refused(.topicTooLong)`,
which the window words in a sheet). A longer text, typed or pasted, is refused whole and never cut; a received topic
is shown whatever its length, capped by line limits. The join-rule picker lists only the rules the room's version
has (`RoomSettingsModel.joinRules`, `pickableJoinRules(current:)`), shows a rule in effect that the list lacks as it
is, and never collapses `restricted`, `knock_restricted` or a rule Fabric does not know into another (`RoomJoinRule`
holds each, with the allow list). New Room offers a room for a space's members and co-creators only when the server
lists a room version with `restricted` (version 8 on) or `additional_creators` (version 12 on)
(`AccountSession.creationOffer`, owner decisions 3 and 15).

#### 1.8.2 Windows and navigation

```
┌──────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  (▤)        (‹ ›) ( ⌕ Search example.org )        (in-call item)       │ band 40: the field
│ ┌──┐ ╭────────────────╮ ╭──────────────────────────────╮ ╭──────────────╮    │
│ │E │ │ list pane      │ │ header slot [C35] (78 pt)    │ │ right card   │    │
│ │⌂ │ │ (the wash,     │ │ status card slot [C37]       │ │ (thread [C54]│    │
│ │💬│ │  2.9.5)        │ │ transcript                   │ │  or profile  │    │
│ │@ │ │                │ │ overlay slot                 │ │  [S13])      │    │
│ │+ │ │                │ │ composer slot [C55] / [C60]  │ │              │    │
│ └──┘ ╰────────────────╯ ╰──────────────────────────────╯ ╰──────────────╯    │
└──────────────────────────────────────────────────────────────────────────────┘
 rail   list pane          conversation card                right card
```

(CR-W14-64, revising CR-W14-1 for DESIGN.md revision 3.) The window's content view
controller is `ShellRootController` (FabricUI `Shell/`), whose view is the field
(`FieldView`, C30): it holds exactly the rail (`RailView`, C31, x 0 to 72 below the
40 pt band) and the split view. `MainSplitViewController` holds the list pane
(`ListPaneController`: the wash over the whole sidebar item, the account's list
on it; 260 pt, 200 to 420, a drag below 200 snapping to the 56 pt icon-only list),
the conversation card and the right card (`CardHostController`s drawing a
`FloatingCardView` each; the right card 400 pt, 320 to 520, collapsed until a
thread, a profile or another of its contents opens; below 1100 pt opening it
collapses the list pane, and closing it brings the pane back only when the shell
collapsed it). The split view (`ShellSplitView`) has a clear 0 pt divider whose
drag area covers the 8 pt gutter; in the floating layout it stops 8 pt above the
window's bottom and each card insets itself 8 pt from the list pane, the rail or
the window edge and 4 pt from an edge it shares with the other card; below 980 pt,
or when `ShellLayout.floatingAllowed` is false, the shell is edge to edge. The
toolbar is DESIGN.md 3.3.2's compact one (`MainToolbar`: Show Sidebar, Back and
Forward in one group, the centred `NSSearchToolbarItem`, and the in-call item
while a call runs). The conversation card's content is `ConversationCardController`,
whose `ContentPaneSlots` (header, status card, composer, overlay) are laid out
inside the card; the shell fills the header slot with the conversation header
(`ConversationHeaderView`, C35). The space tiles are the rail's region
(`SpacesRailViewController`, moved to `Shell/`); the list pane holds only the
list. Threads and profiles open in the right card; search results are W14.18's
results card (DESIGN.md 3.6). Navigation is typed:

```swift
/// Where navigation goes: parsed from `matrix:` URIs, matrix.to links, notification activations,
/// the dock menu and menus.
package enum Destination: Sendable, Hashable {
    /// A room by ID or alias, with routing servers.
    case room(AccountKey, RoomOrAlias, via: [ServerName])
    /// An event, in the main timeline or a thread (notifications, search, pins).
    case event(AccountKey, RoomId, EventId, ThreadSelection)
    /// A room or event a link named, with its `via` and intent (CR-W14-35).
    case link(AccountKey, RoomLink)
    /// The direct chat a `matrix:` URI asked for with `action=chat`.
    case chat(AccountKey, UserId)
    /// A user's profile.
    case user(AccountKey, UserId)
    /// A call action from a notification.
    case call(AccountKey, RoomId, CallID, CallAction)
    /// A settings pane (for example the background-delivery fix from a health banner).
    case settings(SettingsPane)
}
```

The app declares the `matrix` URL scheme (`CFBundleURLTypes`) for external
links. Both roles install PN's `NotificationResponseRouter`, so a click is
handled whichever process macOS gives it to (PN 1.8.7). Destinations reach the
UI role in exactly two forms, both decoded by PN's `ActivationURL` codec into a
`Destination`: an `x-fabric-open:` URL delivered to `application(_:open:)` (PN
F-PN5: on cold launch and while running, without scheme registration), and the
launch argument `--activation <seq>` naming an `activation_request` row, which
PN's `ActivationRelay` writes when the agent role received the click and
launches a fresh UI-role instance. If a UI role already runs, that fresh
instance is an activator: it fails `app.lock` while still in activation policy
`.accessory` (1.9), yields activation to the running UI
(`NSApp.yieldActivation(to:)`, fallbacks in PN 0.3 W0-3), signals the
destination and exits without a window. Which requests a UI navigates to is
PN 1.8.7's rule (step 4: rows newer than the UI's consumed position, at
window-ready and at every activation), so a click that arrives while a Dock
launch is starting is opened, never swallowed. Which process macOS chooses, with both
roles running and with only the agent role running, is measured with the owner
in wave 0 (PN 0.3 W0-1 to W0-3, run by PLAN W0.7) and only sets PN's primary
branch; nothing on the ES side depends on the answer, because every branch ends
in one of the two forms above. LaunchServices never passes the agent-role
argument, so a cold launch from a click always starts the UI role. A destination that arrives
before the UI is ready is queued and applied after the first frame
(DESKTOP-10). Links Fabric does not handle open through `NSWorkspace` (http,
https, mailto only), with failures shown. Link parsing returns a
`LinkResolution`: `destination(Destination)`, `external(LinkURL)` or
`unsupported`. Every room and event link (a matrix.to permalink, a `matrix:`
URI, a pill) is `Destination.link(AccountKey, RoomLink)`: the room by ID or
alias, the event of a permalink, the link's `via` and its intent (`open`, or
`join` for a room link with `action=join`; DESIGN 3.15 ignores `join` on an
event link). The window opens every one through one membership-aware path,
`RoomLinks.state(of:)` (CR-W14-35): an alias is resolved by a server query
first and its servers join the `via`; then the store's own membership
decides: joined opens at once (around the event of a permalink), invited
shows the invite and never joins silently, anything else is
`notJoined(RoomId, via:)`, which today asks the join question and joins
through `via` (a refused join is said, worded for the account's access; one
the store could not record is said as `/join` says it; each answer is counted
in `MainWindowStatistics.linkJoinAnswers` once the join it started ended,
whichever way), and which W14.10's preview opens in
`AccountSurface.makeRoomPreview()`'s model instead. `Destination.event` stays
the direct path of notifications, search and pins. A `matrix:` user URI with
`action=chat` is `Destination.chat`: the existing direct chat
(`DirectRooms.existing`, joined or invited) opens, and with none the user is
asked before New Message's direct chat starts (`appendices.md`: "prompt for
confirmation prior to creating the DM"). A `matrix:` URL handed to
`application(_:open:)` is parsed by `ActivationQueue.open(urls:)` and queued
like other targets until the window is ready, then opened for the account the
window shows; one that names nothing Fabric opens, or arrives with no account
shown, is logged and counted in `ActivationStatistics.refusedURLs`.

#### 1.8.3 View models and per-frame application

- `@MainActor @Observable` view models in FabricPresentation own a
  `ChangeSubscription` (backbone 2.5) and cancel it in an isolated `deinit`.
- A wakeup marks the model dirty and asks FabricUI's `FrameScheduler` for a
  frame; the scheduler runs from `NSView.displayLink(target:selector:)` on the
  window and is paused whenever nothing is pending, so an idle app has no
  running display link (PERF-05). FabricPresentation imports no AppKit (backbone
  1.1); window facts reach it as values.
- At a frame the model drains every pending record, and if a record touches
  its scopes it starts one off-main job: one `ReaderPool.read` for the whole
  page (never per row, PERF-07), then a `@concurrent` pure builder and differ.
  The resulting diff is applied at a later frame. One application per model per
  frame, so a catch-up of 300 commits is one update (BB-A8).
- Every list and timeline model carries DC's `ViewFreshness` (`live`,
  `catchingUp`, `offline`, `neverLoaded`; `StreamFreshness` in code) and
  renders it (STARTUP-06). The models read the app's one `FreshnessBoard`,
  which `AppProcess` hands to the runtime as `RuntimeEnvironment.freshness`:
  each owner's `AccountFreshness` reports the sync engine's freshness with the
  process's path, the engine's server trouble and the coordinator's
  connectivity of the homeserver (1.3.7) folded in (DC 6.3 "Who reports
  freshness"), and the composition seeds each opened account from its store
  before the first frame (`StoredStream`), so a loaded account reads
  `catchingUp`, never stored data shown as live, until its owner has applied
  a response (CR-W13-164). The board holds each account's `StreamStanding`
  (CR-W13-169), whose freshness the lists and timelines read
  (`freshness(of:)`), and which the footer and the list's server-trouble mark
  read whole (`standing(of:)`): `answering(freshness)`; `serverTrouble(freshness)`,
  the homeserver answering with errors, never offline, which W14.4's grey
  triangle and the footer show beside the freshness (both carry
  `ReachableFreshness`: `live`, `catchingUp` or `neverLoaded`, never
  `offline`); `serverUnreachable`, no
  answer while the network is up, `offline` with "Can't reach example.org ·
  Fabric will keep trying" (DESIGN 3.20.2, surface map 21); and `noPath`,
  `offline` with "Offline · Fabric will reconnect". The board reports facts at
  once; a line that waits before it shows (the footer's offline line, 3 s
  after the network goes, DESIGN 3.20.2) applies its own delay.

#### 1.8.4 Room list

- Data: DC's `RoomListPage` in `RoomListOrder` order, filtered by indexed
  queries (space, people, unread, favourites). Launch reads DC's first page (60 rows, `RoomListRepository.firstPage`);
  the rest load on the next frame.
- View-based `NSTableView` with row heights by row kind (the Home list's 28 pt
  rows; the DMs view's rows with previews, as tall as their preview; no density
  setting, DESIGN.md D5), cell reuse, names and previews pre-truncated off-main, avatars from
  `MediaRepository` (crop96 or crop32, available offline). A row subscribes to
  its room's avatar through the session's `RepositoryRoomAvatars` and gives it
  back when it shows another room, is reused, or is let go without reuse; it
  refers to that source weakly, because the source belongs to the session and
  AppKit may keep a table that had keyboard focus after its window went
  (C77, C78, CR-W13-170; the source's reads follow 1.8.5).
- Diffs by `RoomId` with moves inside one `beginUpdates`/`endUpdates`;
  selection follows the room ID. While the pointer is over the list or a drag is
  in progress, reorders wait up to 2 s. The table sets
  `refusesFirstResponder = true`: a click selects a room without making the
  list the first responder, so keyboard focus stays where it was (the composer
  of the opened room, 1.8.7), while Tab and the key-view loop still focus the
  list for keyboard navigation (AppKit's documented behaviour of that
  property). While the list or one of its rows has keyboard focus (reached only
  by the keyboard) or accessibility focus (`NSAccessibility` focused element
  inside the table, VoiceOver cursor included), reorders are frozen: inserts,
  removals and badge updates apply in place, moves wait until focus leaves the
  list or the user asks for a refresh (VO action "Update list"), and one
  announcement "Room list updated" is posted when they apply (attack R1-P16). A
  mouse user who clicks a room and reads it therefore never freezes the list
  (attack R2-PERFORMANCE-14).
- Badges from DC's counts: `exact(n)` shows n, `atLeast(n)` shows "n+"; a
  room in degraded health renders its last good summary with a repair marker
  and never empties the list (C88).
- Previews: DC's summary preview, except that a latest message from a device
  its owner has not cross-signed is never previewed: the read asks EI's
  `TrustReader` for the latest event's authenticity (`LatestMessageReader`,
  so `RoomListDefinition(own:)` and `RoomListModel(own:)` take this device and
  listen to `trust`), and a `notCrossSigned` message shows as
  `RoomPreview.fromUnverifiedDevice(sender)`, "Alice sent a message from an
  unverified device", as its notification does (owner decision 16, answer 5;
  PN 1.7.10; CR-W7-22). A device listed or cross-signed later changes only
  trust and shows the text again at the read it starts; a latest message
  decrypted later changes its summary, whose read decides the authenticity in
  the same snapshot, so the list does not listen to `decryption`.
- The filter field queries DC's local room index off-main, cancelled per
  keystroke, under one frame for 5,000 rooms (SEARCH-06/07).

#### 1.8.5 Timeline

- Window: DC's `TimelineWindow` (at most 400 materialised items, pages of 100
  from the store, gap items explicit). Its size is counted in the rows the list
  draws: a window drawing more than 300 rows moves and keeps 300, one drawing
  fewer grows and drops nothing, up to 10,000 stored rows, so the list is never
  handed a window that sits at its other end (the list that swapped between
  two windows of a folded stretch, 2026-11-16). A window that holds 10,000
  stored rows and draws too few to scroll on shows a row at that end ("Older
  messages", "Newer messages", DESIGN 3.8.1) whose button moves it on to the
  stored rows beyond; a page says exactly whether rows are stored before and
  after it (one row read each way), and carries the newest rows beyond a window
  that does not reach them, which the list counts for its new-messages pill
  without moving the window. The scroll anchor (item ID plus offset)
  is stored in `ui.sqlite` per room for restoration without layout reads.
- Items (pure builder): text, notice, emote, image, sticker, video, audio, file,
  location, call event (an incoming invite whose ring PN suppressed is
  `CallEventKind.ignored` with its reason, read from PN's `notify_ring_ignored`:
  a public conversation, the notification settings, or another member the call
  was for; PN 1.9, CR-W7-21), verification request, state-change summary, collapsed
  runs of membership and hidden events, redacted, undecryptable (with EI's typed
  reason), unsupported, gap (with fill state), day separator, read marker.
- Per-item reads (audit A55 to A58 and A123; CR-W14-39 to CR-W14-42), each read
  in the window's one snapshot. Edits: an event is an edit when its cleartext
  `m.relates_to` says `m.replace` (an encrypted edit's relation is in the clear,
  `event_replacements.md` 78 and 119); it folds into its original unless the
  relations index refused it (`RelationInvalidReason` other than
  `targetNotStored`), and then shows as an ordinary message of its own;
  `m.new_content` replaces the original's content entirely, while the quote and
  the thread stay the original's. Media items carry their caption (`filename`
  present and different from `body`, the formatted form preferred) from the
  shown revision. Every replying kind (message, media, sticker, location,
  poll) carries its `ReplyMark`, and the model fetches each missing target from
  `TimelineItemContent.reply`. Membership lines follow the `m.room.member`
  transition table as DESIGN C11 gives it (`MembershipChange` with `reason`, the
  knock outcomes,
  `kickedAndBanned`, `profileChanged(ProfileChange)`, `thirdPartyInviteBound`;
  no row for the no-change and must-never-happen cells, `leave` when
  `prev_content` is absent); removals, bans, knocks, knock outcomes and any line
  with a reason never fold into a collapsed run. State lines add the server ACL
  difference, third-party invitations and their revocation, and a wiped policy
  server. `EventHeader.authenticity` carries EI's `MessageAuthenticity` of the
  shown content (a decrypted edit's when it applies) and `disclosure` collapses
  a `notCrossSigned` message behind Show Message (owner decision 16, answer 5);
  the window re-reads on any `trust` change, and only rows whose value changed
  differ in the diff. Message and media items carry `MentionsOfYou`: the pills
  that name the account's user (received messages only) and, apart from them,
  whether the push rules highlighted the event, from DC's one unread
  classification (`EventHighlights`, DC 11.2); the window re-reads on a
  `pushRules` change.
- Activity lines (DESIGN 3.8.8). Built: the account's choices are read by `ActivityLineChoices` (FabricSync, the
  pending edits overlaid) and written by `ActivityLinesBackend` (FabricAppRole, one shared-document edit followed by
  `IntentFollower` until the server took it, the echo read by `AccountDataEchoes`), the Settings section's
  `ActivityLinesSettingsPane` holds a change until sync stores the account's document after it, the details read the
  conversation's choices with their facts (`DetailsRoomFacts.activity`, the watch already wakes on `accountData`), and
  `ActivityLinesCarryOver` carries the old switches once per account when the session starts watching. A window still
  carries `TimelineChurn` (`folded`, or `hidden` from this Mac's per-room `ConversationSwitch.joinsAndLeaves`), and
  `TimelineBuilder` drops folding membership changes when it is `hidden`. Being built on `activity-lines-filter`:
  - `TimelineParameters` carries `ActivityLineVisibility`, the set of `ActivityLineKind`s hidden in the room, resolved
    by the session from the account's choices (DC 13.3's `app.fabric.activity_lines`, global and the room's, read
    through `ActivityLineChoices` with the pending edits' echo overlaid) at every rebuild; it replaces `churn`. The
    window's live query adds the account's `accountData` changes for the account scope and for the room, so a choice
    saved here or arriving from another device rebuilds the window from the rows it holds (an anchored update, no
    request).
  - `TimelineBuilder` decides each entry's kind with one pure function, `ActivityLines.kind(of:account:)`, which
    answers a kind or `nil` (never hidden), and turns an entry of a hidden kind into `.hidden` before the run, the day
    separators and the read marker are placed: a run then counts only shown changes and is not broken by a hidden
    standalone line, a day with no shown item gets no separator, and the read marker's "someone else's item follows"
    reads shown items only. The creation setup's folding runs first and is unchanged.
  - The model's row target counts shown rows: a window whose stored rows yield none (or too few) asks for older
    history until it has a screen of rows, reaches the boundary, or meets a gap, within the pagination's bounds
    (`PageVisibility`, PERF-08). This lands only after the fix of the list that swaps between two row sets (branch
    `list-flips-between-row-sets`), which the same shape of window triggers today.
  - What the list reports as read is computed over the window's rows as if every kind were shown (the newest event the
    user did not send, DC 11.5), so receipts and the fully-read marker never depend on the choice.
  - The inventory, every row the list can draw that no person wrote, with its kind:

    | Line (`TimelineItemContent`, `StateChange`, `MembershipChangeKind`) | Kind | Why |
    |---|---|---|
    | incoming membership notices about the account, including invitations, removals and bans | never hidden | the person's access changed, including the held room's last row |
    | membership `.joined`, `.left`, `.invited`, `.declinedInvite`, `.inviteWithdrawn`, `.thirdPartyInviteBound`, `.other` | `joinsAndLeaves` | people arriving and going |
    | membership `.knocked`, `.knockedAgain`, `.knockAccepted`, `.knockWithdrawn`, `.knockDeclined` | `joinsAndLeaves` | a request to join; the row has no button, and waiting requests stay in the header's count and the Members tab |
    | `stateChange(.thirdPartyInvite)`, `.thirdPartyInviteRevoked` | `joinsAndLeaves` | an invitation sent or cancelled |
    | membership `.profileChanged` | `profileChanges` | a name or picture |
    | membership `.kicked`, `.banned`, `.kickedAndBanned`, `.unbanned` (with or without a reason) | `removalsAndBans` | moderation of another person |
    | `stateChange(.policyRule)` (added or removed) | `removalsAndBans` | a moderation list's rule to ban or take down |
    | `stateChange(.roomName)`, `.topic`, `.avatar`, `.canonicalAlias`, `.joinRules`, `.historyVisibility`, `.powerLevels`, `.serverACL`, `.policyServer` | `conversationChanges` | the conversation's settings |
    | `stateChange(.pinnedEvents)` | `pins` | pinned messages changed |
    | `redacted` | `deletedMessages` | "This message was deleted." |
    | `redacted` of a thread root with replies (`header.thread` is `.root`) | never hidden | it carries the replies bar, the way into the thread |
    | `unsupported` (`.unknownType`, `.malformed`) | `unsupported` | an event Fabric cannot show |
    | `stateChange(.encryptionEnabled)` | never hidden | encryption |
    | `stateChange(.created)` | never hidden | the top of history; carries Go to Earlier Room when the room has a predecessor |
    | `stateChange(.tombstone)` | never hidden | the conversation was replaced |
    | `call` | never hidden | calls |
    | `verificationRequest` | never hidden | trust |
    | `awaitingDecryption`, `undecryptable`, `fromUnverifiedDevice`, the shared-history line | never hidden | a message and its encryption state |
    | `collapsedRun` | each change by its own kind | the run is rebuilt from the shown changes |
    | `message`, `media`, `location`, `poll`, `outgoing` | not an activity line | written by a person |
    | `gap`, `boundary`, `daySeparator`, `readMarker`, the intro | not an activity line | the list's structure |

    Events the classifier already shows nothing for (edits, reactions, verification steps, unknown state, an
    `m.server_notice` outside its room, the creation setup of a new room and a direct conversation's opening) are not
    in the table: they draw no line whatever is chosen.
- Heights are measured off-main before a row is inserted; `heightOfRow` is a
  cache lookup; media rows use the reservation of 1.5.5. Cells are reused by
  kind, layer-backed (`wantsUpdateLayer`), manually framed (no Auto Layout in
  cells), and only assign precomputed values; `prepareForReuse` releases media
  interest. A row view's configuration (`TimelineRowConfiguration`) sends its
  actions, link activations and focus changes to the timeline controller
  through a weak `handler`: the controller owns the table, the table its row
  views (the shown ones and those AppKit queues for reuse, which keep their
  configuration until reused) and each view its configuration, so nothing a
  row keeps owns the controller, and a window's timeline controller, the
  timeline it showed last and that timeline's listeners go with the window
  (C77, CR-W13-170). The timeline's image and inline image interest
  (`TimelineMediaInterest`, `TimelineInlineImages`) is given back when the
  timeline is hidden, switches rooms, or goes with its window without either.
  The session's media sources (`RepositoryMediaInterest`,
  `RepositoryInlineImages`, and the room list's `RepositoryRoomAvatars`, 1.8.4)
  read each subscription in a task that holds the source only while it records
  the subscription, never across the read: once the session lets a source go,
  the source goes, its reads are cancelled and each gives its subscription back
  to the repository, so no source or read outlives the session or window it
  served (C77, C78, CR-W13-170).
- Live resize: the visible rows (about 20) are re-measured on the main thread
  (about 2 ms); the rest off-main after `viewDidEndLiveResize`, applied in one
  anchored update.
- Anchored update: before a diff, record the first fully visible item and its
  offset from the visible top, and the item that holds keyboard or accessibility
  focus; apply inserts, removes and height changes (a kept row whose cell kind
  changed is removed and inserted again, so it gets a view of its new kind,
  CR-W11-9); in the same run-loop pass,
  scroll so the item keeps its offset, and if the focused item's row view was
  replaced, move focus to the new row view of the same `TimelineItemID` and post
  `focusedUIElementChanged` for it (attack R1-P16). Prepends,
  image-height corrections, preview insertions and pill re-measures therefore
  never move what the user is reading (C93). At the live edge (within 2 pt) the
  view stays pinned; otherwise a "new messages" pill appears.
- Pagination: when the visible top comes within 1.5 screens of the window top
  or of a gap, the model asks DC to paginate (one request per direction in
  flight, DC). The list asks again after each update of its rows and after each
  new read of the window, which may draw the same rows (a window that grew
  through rows that draw nothing), and asks while it draws no row at all. A gap row names its kind (`HistoryGap`: a room gap or a thread
  gap, whose rowids are separate), and the kind picks the demand: `visibleGap`
  for a room gap, `threadGap` for a thread view's gap, filled through
  `/relations` (DC 7.4, 8.5). Gap rows show "Loading messages…" with a spinner and no button, because
  the window pages a gap near what is shown and the history sync pages every conversation's gaps by themselves (owner
  2026-11-22); only a gap whose request failed offers "Couldn't load messages. Try again"; offline they show "Offline", and because DC's request waits at the coordinator's gate, an
  offline scroll issues no requests (C75 test).
- Media prefetch: visible ± 2 screens; interest released beyond 4 screens.
- Text: `MessageTextView` draws `PreparedText` with `CTLineDraw`, hit-tests,
  selects within one message, copies plain and RTF, supports Look Up, Services,
  link and pill clicks, spoiler reveal. Actions (reply, thread, react, edit,
  copy, copy link, forward, pin, remove, report, view source, share) are in the
  context menu, in the hover bar, as keyboard commands and as accessibility
  actions; no action is hover-only (C102).
- Receipts and typing never re-lay out message rows: receipt avatars occupy a
  fixed trailing area, and typing is a fixed-height row outside the table
  (PERF-15).
- Per-item facts read in the row's snapshot (CR-W12-76, CR-W12-77): every event
  row's `EventHeader` carries its pending redaction (`PendingRedactionMark`:
  `none`, or a `PendingRedaction` from DC 12.7's `OutgoingRedactions.pending`,
  `queued` or `sending`, an `unsend` of the account's own event or a `removal`
  of another's, with its reason). `TimelineSnapshot` reads the room's queue once
  per page, in the snapshot of the rows, so the mark clears in the frame the
  redaction lands (the row turns `redacted`), is cancelled or is refused; the
  window's live query listens to `outgoing` changes marked at one of the room's
  events (not at the room alone, which an echo's phase marks), and the diff by
  identity changes only that row. Each reaction pill's `OwnReactionMark` carries
  what taking it back acts on: `reacted(EventId)` (redact the annotation) or
  `sending(TransactionId)` (withdraw the queued item); `RoomActions.toggleReaction`
  is the one headless place every reaction control calls (DC 8.4).
- Room switch: the click is acknowledged in the same frame (selection and
  header from the summary); a warm room (items and layouts for 5 rooms, heights
  for 10) shows at once; a cold room shows after one reader query and off-main
  layout of the visible rows (PERF-14).

#### 1.8.6 Composer

`ComposerTextView` is an `NSTextView` subclass; its `NSTextStorage` is the
single source of truth (DESKTOP-06). Rules, each a unit test driven through
`NSTextInputClient` (E9):

1. While `hasMarkedText()` is true, the composer interprets no command and
   mutates no text: Return, Tab and Escape go to `super` and the input context;
   autocomplete, shortcuts, pill conversion and draft restore are suspended
   (C103).
2. Return (no marked text, no modifier) sends; Shift-Return and Option-Return
   insert a newline (setting can swap). Up in an empty composer edits the last
   own message; Escape cancels reply or edit.
3. Reactions to typing (autocomplete query, Markdown shortcuts) run in
   `textDidChange` after a commit, synchronously with the input event, using
   `shouldChangeText(in:replacementString:)`, `replaceCharacters` and
   `didChangeText` in one undo group, preserving selection.
4. The keystroke path does no store access, crypto or network and nothing
   proportional to room size; autocomplete (`@` members from DC's name index,
   `#` rooms, `:` emoji from the generated table and image packs, `/` commands)
   runs off-main, is cancelled by the next keystroke and returns at most 50
   results (PERF-04). The popup never takes key status; arrows, Tab, Return and
   Escape reach it through `doCommand(by:)` only while it is visible
   (I18N-03). `ComposerSuggestions` (FabricAppRole) is the production source:
   `@` offers the shown room's joined members from DC's member rows
   (`MentionCandidates`, FabricPresentation; the account's own user left out),
   matched by prefix and word start of the room name or the user ID's localpart,
   or by prefix of the whole user ID (a server name never matches alone), case-
   and diacritic-insensitive, recent speakers first, and `@room` only when the
   account's power reaches `notifications.room` (`RoomCapabilities.mentionRoom`
   known `allowed`); `#` offers joined rooms by canonical and alternative alias,
   the pill naming the canonical alias, else the alias that matched. Choosing one
   inserts a pill (`.mention(.user)` with the member's room name, `@room` as
   `.roomNotification`), so `m.mentions` notifies (CR-W14-49).
5. Pills are `PillAttachment: NSTextAttachment` conforming to `NSSecureCoding`
   (target ID and display text encoded), drawn by an attachment view provider;
   their plain-text fallback for the pasteboard and Services is the display name
   (RENDER-10). Copy inside Fabric uses a private pasteboard type that keeps
   pills.
6. Spell check, grammar, autocorrect, text replacement, dictation and Writing
   Tools are enabled; smart quotes and dashes default off (they corrupt code).
7. Paste reads the richest supported type (files and images become attachment
   chips, idempotent per pasteboard change count); plain text above 64 KiB opens
   "Send as file?" instead of inserting (DESKTOP-07).
8. Drafts per room and thread are saved 2 s after the last change by
   `DraftStore` (actor over the crash-safe `ui.sqlite`, backbone 2.4), capped at
   256 KiB, and at once when the composer is let go (another conversation shown,
   the thread card closed, the composer released): the window's `DraftKeeper`
   holds each draft in memory until the file has it, a composer made again reads
   the held text first, and a save that fails is said in the notice row ("This
   draft couldn't be saved on your Mac yet…") and tried again at 2 s doubling to
   a minute with the newest text. Quit hands every composer's text over, tries
   each held draft once more and asks before one the file still refuses is lost;
   the end of the session asks nothing.
9. A composer belongs to its timeline (`ComposerModel.timeline`): a thread's
   view (View › Threads, a thread notification, W14.6's overlay) writes plain
   thread messages of its root (`rel_type` `m.thread`, `is_falling_back` true,
   `m.in_reply_to` the thread's latest message or sticker the store holds, read
   at send time by `StoredThreadFallback`), and after a reply and after Escape it
   is back in its thread. Reply in Thread follows `ThreadReplyRule`: from the main
   timeline it starts the thread of an event that may root one (no
   `m.relates_to.rel_type`, `EventHeader.rooting`) through
   `ComposerModel.beginThread(root:rooting:)` for one send, and is withheld on
   any other; in a thread's view it answers within the thread, its root
   unchanged, a reply to the root itself being the plain thread message. Text,
   attachment chips, stickers and locations take their relation from one builder
   (`MessagePlacement`, `MessageRelation`, FabricSync), so a file or sticker sent
   in a thread or while replying relates as the text beside it would; an
   attachment-only send ends a reply like a text send (CR-W14-44, CR-W14-45).
   Send: `ComposerSerializer` → `CommandSubmitter.submit` (backbone 4.2). The
   echo renders from the in-memory submission in the same frame (p95 16 ms even
   under parallel disk load, attack R1-P7); the composer clears at once and the
   submission keeps the document in memory until the power-safe inbox commit
   returns; on `CommandSubmitFailure.diskFull` (or any failure) the document is
   restored into the composer with a banner (backbone 5.2), and the echo is
   removed. With exactly one draft attachment, on a server that advertises
   v1.10 or later, the serializer makes the text that attachment's caption
   (`filename`, `body`, `format`/`formatted_body`, `m.mentions`) and one
   Return submits one media message; with several attachments, or on an
   older server, the attachments are submitted first and the text after
   them as its own message, each with the reply overlay's relation
   (DESIGN [C13], CR-W14-22).
10. Slash commands are recognised only at the message start: `/me`, `/shrug`,
    `/plain` (sends the literal text), `/spoiler`, `/myroomnick`, `/topic`,
    `/invite`, `/join`, `/leave`, `/ban`, `/kick`, `/unban`; an unknown command asks
    whether to send it as text. A command with a missing or invalid argument
    (a user that is not a user ID, a `/join` target that is neither a room
    address nor a room ID) stays in the composer with a notice, so the user
    corrects it in place; the composer reads the `/join` target
    (`SlashAction.join(JoinTarget)`). The same holds for `/invite`, `/kick`,
    `/ban`, `/unban` and `/topic` when the room's `RoomCapabilities` (DC 9.7) already
    say the user lacks the power, or that a `/kick`, `/ban` or `/unban` target's level
    is the same as the user's or higher: the command stays in the composer,
    nothing is submitted, and the notice is that command's sentence (DESIGN
    3.11, CR-W14-22, CR-W12-73); a command the account's capabilities do not
    offer (a guest's on a server before v1.2, 1.4.7, `/myroomnick` included)
    stays too, with the explanation sheet. `SlashCommandGate` (FabricPresentation) decides, reading
    the composer's room through the timeline's live `RoomCapabilitiesModel`.
    While the capabilities are unknown the command is carried out and a refusal
    takes the sheet below: the window's `RoomModeration` reads the room's
    capabilities from the store again before it records `/kick`, `/ban` or
    `/unban` (records nothing on a known denial, records on an unknown answer),
    and records the moderation commands in the order they were typed
    (`OrderedJobs`). The room commands are
    handed to the window (`ComposerHost.composer(_:perform:)`), which
    carries them out for
    the composer's room through the menus' and forms' backends, each one
    command on the room's lane: `/invite` as Invite People, `/topic` as Room
    Info's topic change, `/myroomnick` as the own `m.room.member` event sent
    again with the new `displayname` (other members kept), `/ban`, `/kick` and `/unban`
    as `sync.membership` with the typed reason, `/join #alias` resolved by the
    server and `/join !room` joined directly, the room shown once joined.
    Typing the command with its argument is the decision, so none of them
    asks, except `/leave`, which names nothing and is Room › Leave with its
    question. What cannot be done is said in a sheet, since the composer is
    already empty (an `/invite` the server refused, `M_INVITE_BLOCKED`
    included, once the server answered, CR-W12-68), and a carried-out command deletes the room's draft like a
    recorded send.
11. Typing notifications start on the first committed keystroke, refresh on
    the first keystroke 6 s after the last start, before the 10 s server timeout
    that start carried runs out (DC 12.1 `sync.typing`; the refresh is that
    timeout less a 4 s lead for the triggering keystroke and the request's
    delivery), and stop (a best-effort DC command) on send or clear, on a pause
    of 5 s after the last committed keystroke with text left in the field
    (`TypingPolicy.idleLimit`, shorter than the server timeout so the stop is
    what clears the user), on a room switch (the composer of the room left is
    released), when the main window closes and when the app quits
    (`typing_notifications.md` 23 to 31). Starts are at most one per 4 s,
    counted from the notification before; once a start was sent, a stop is
    always sent at once, so other clients stop showing the user as typing when
    the message arrives (CR-W10-13). The account's `TypingLedger`
    (FabricPresentation) records which rooms have an announced start: a start in
    room B stops room A first, `release(room)` and `releaseAll()` stop what was
    announced and nothing else, and its one timer per account sleeps on the
    injected clock until the earliest idle deadline, where the room's composer
    applies its policy's idle decision (CR-W14-47).
    "Started composing in room R" is one debounced signal per room per 30 s to
    EI for key pre-sharing, never per key event (PERF-04). The account
    session's `ComposingCommands` is the signal sink of every composer it builds:
    it hands each typing notification to the ledger, which submits it as DC's
    `SetTypingCommand` on the independent lane, in the order the composer
    produced them (DC 12.1 `sync.typing`); `AccountSession.show` releases the
    previous room, the window's close releases all, and `AppComposition.quit` awaits `stopAll()`, which releases all and returns once the stops are in the inbox, so a quit never loses them (the next owner sends them). The "started composing" signal has no receiver yet, since
    EI offers no pre-share entry point (EI 1.17 shares at send time; CR-W6-10).

```swift
/// What the composer will send.
package enum ComposerMode: Sendable, Equatable {
    /// A new message in the main timeline.
    case new
    /// A reply, optionally inside a thread.
    case reply(to: EventId, ThreadSelection)
    /// An edit of an own message, loaded from its content.
    case edit(EventId)
    /// A new message in a thread.
    case thread(root: EventId)
}
```

#### 1.8.7 Focus

```swift
/// The field that owns keyboard focus in a window (DESKTOP-05; CR-W14-5).
package enum FocusOwner: Sendable, Hashable {
    /// A room's main composer.
    case mainComposer(RoomId)
    /// The composer of the reply overlay [C27], replying to `root` or in its thread.
    case overlayComposer(RoomId, root: EventId)
    /// The field of a message being edited in place [C26].
    case editField(RoomId, EventId)
    /// The toolbar's search field (DESIGN.md 3.3.2, 3.6), which replaces the quick switcher and the room filter.
    case searchField
    /// A sheet or popover.
    case transient(TransientSurface)
    /// The timeline (selection mode).
    case timeline(RoomId)
    /// The room list itself (keyboard navigation of its rows).
    case roomList
}
```

Opening a room by a pointer click in the room list, a search result or a
link moves focus to that room's main composer (`mainComposer(room)`); opening
it from the keyboard inside the list (Return or Space on a focused row) keeps
focus in the list so the user can continue navigating, and Escape or Tab moves
on. `FocusCoordinator` (one per window) keeps a stack of owners. Transient
surfaces and the overlay composer push and restore the previous owner on dismissal
(`close(_:)`); a field focused by a shortcut (⌘F, the search field) becomes first
responder inside the shortcut handler before it returns,
so every following key event reaches it in order (no timing); typing while the
timeline has focus forwards the event, first character included, to the active
composer; Escape returns to the previous owner.

#### 1.8.8 Menus and shortcuts

Every command is an `NSMenuItem` with a character key equivalent (layout
independent, localised, discoverable); no `keyDown` handler intercepts keys
owned by menus or the text system, and no macOS reserved combination is reused
(DESKTOP-04).

(CR-W14-6, CR-W14-24.) The menu bar is DESIGN.md 3.29's table, in Messages'
order (Fabric, File, Edit, View, Conversation, Format, Window, Help); the Go
and Room menus go and their items move as listed there; Find in Room becomes
Edit › Find › Find in Conversation ⌥⌘F, and ⌘F is Search (the sidebar's field).
Every Fabric item sends a selector of `FabricMenuActions` (an `@objc` protocol in
`Sources/FabricUI/Menus/`) with no target, so the responder chain reaches the
main window's delegate, `FabricMenuRouter`, which hands the action to the
responder registered for it. Each surface package registers its own responders;
an action nobody has registered for is not answered, so its item is visible and
disabled. Items gated by a server, room or account fact are hidden instead
(owner decision 15): the Conversation and Help menus ask the window from
`menuNeedsUpdate(_:)` (`MenuBarFacts`, `ConversationMenuRules`), and a responder
that adopts `FabricMenuVisibility` answers for its own gated items (Contact
Server Support…, the four message items). A key whose item is hidden or
disabled beeps, except ⌥⌘M for a guest over a joined conversation, which
explains that guest accounts can't change alerts.

Composition of the commands (W12.1, CR-W12-4, CR-W14-6): the shell's own responder
(`MenuCommandResponder`, registered with the router for the actions W14.3
answers) maps each to a `MenuCommand` of the main window's controller, the one
`MenuCommandHandling`, which enables a command exactly when it can act on what the
window shows. Room commands are commands of the shown account in its
inbox (Mark as Read `sync.markRoomRead`; Mark as Unread `sync.setMarkedUnread`
with the flag set, which sends no receipt and leaves `m.fully_read` alone
(`read_markers.md`); Pin, Unpin, Move to Low Priority and Remove from Low
Priority `sync.editSharedDocument` tag edits of the room's `m.tag` on its tag
lane, where Pin first removes `m.lowpriority` and Move to Low Priority first
removes `m.favourite` (each removal a no-op where the server holds no such tag),
and Pin's `order` comes from `PinOrder` (`RoomActions`, CR-W14-34); Leave
`sync.membership` after a confirmation, followed to the server's answer: the
window keeps showing the room until the server took the leave, then stops
showing it and its inspector, and a refused leave, such as the server notices
room's `M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`, leaves the room shown and listed
with a sheet saying why, as does a refused Decline of an invite
(`server_notices.md`, CR-W12-68); React an `m.annotation` send with the reaction chosen from the
picker, whose Frequently Used is the window's `RecentReactions` (the shown account's `m.recent_emoji`, followed by
`AccountRecentEmoji`, then Slack's ✅ 👀 🙌, the hover bar's emoji the first three); New Message the conversation with the people chosen in its To field: the existing one shown under its pane, or created
only by the first send, `sync.openDM` (one person) or `sync.createRoom` version 3 (several) carrying the message, and shown once
created unless the user moved on; New Room `sync.createRoom`; Join
Room the directory through the account's device and a `sync.membership` join;
Room Info `sync.setState` per changed setting, a chosen photo staged as an attachment is and queued as
`sync.setRoomPhoto`, Remove and Use Monogram `m.room.avatar` with content `{}`; a photo change the room's power levels
refuse queues nothing, CR-W7-27). New Room and Join Room open
their forms in a window of their own with a close box (the forms have no
cancel of their own). Members, Threads, Room Info and Search All Rooms fill the
inspector and show it; Back and Forward walk the last 100 rooms shown;
Previous/Next (Unread) Room follow the list as drawn without wrapping; Space 1
to 9 select the rail's spaces; Bigger, Smaller and Actual Size step the
timeline's text size from 9 to 40 pt (13 pt actual size), kept in the app's
user defaults. Fabric ships no help book: Help › Fabric Help opens a window
listing the commands of the main menu with their shortcuts.

A test enumerates the menu bar: key equivalents unique, none in the
reserved list (⌘`, ⇧⌘`, ⌘Tab, ⌘Space, ⌘Q, ⌘H, ⌥⌘H, ⌘M as minimise only), the
text system's standard equivalents (⌘B, ⌘I, ⌘U, ⌘G, ⌘Z) bound only to their
standard actions, with the two exceptions of CR-W14-6, ⌘F (Search) and ⌘E (Edit
Last Message), and every Fabric item without a registered responder disabled.

#### 1.8.9 Accessibility

- Timeline rows: one element per row, role `.group`, label "sender, time,
  plain body projection (accessibility purpose), edited, reactions summary,
  thread summary"; children for links (role link) so they can be activated;
  custom actions Reply, React, Reply in Thread, Edit, Copy, Copy Link, Delete,
  View Source; custom rotors for links, mentions and unread messages.
- Read receipts and decorative avatars are summarised in the row label ("read
  by Alice and 2 others") and are not separate elements; timestamps are not
  live regions.
- New messages in the focused room are announced with
  `NSAccessibility.post(element:notification: .announcementRequested)` only
  when VoiceOver runs, at most once per 5 s, a count for bursts ("3 new
  messages from Alice").
- Room rows read name, unread and mention counts and the preview; every control
  has a label; all panes are in the key-view loop; lists support arrows and
  type-select once focused through the key-view loop (the room list refuses
  focus by click, 1.8.4); colours are semantic dynamic `NSColor`s with Increase Contrast
  variants meeting WCAG AA (checked by test against both appearances);
  information is never colour-only; Reduce Motion and Reduce Transparency are
  honoured; layouts scroll rather than clip at the largest text size (I18N-08).
- `AccessibilityAudit` (FabricUITests, in-process, E8) walks the window's
  accessibility tree with seeded models: every interactive element has a role
  and non-empty label, rows carry expected labels and actions, performing Reply
  opens the reply composer, a 100-message flood stays within the announcement
  limit (C102).

#### 1.8.10 Window, dock, badge, appearance

- The first window is created with the effective appearance and background
  before content appears (no white flash); colours are dynamic and resolved at
  draw time; windows and splits use frame autosave names; a window whose screen
  disappeared is moved onto a visible screen; font size is a setting
  independent of appearance (DESKTOP-08).
- Dock badge: the Dock badge is PN 1.11.2's `DockBadge.value` (rooms with
  notifications or highlights plus pending invites, "99+" above 99, hidden at
  0; tested by PN-T8), applied at most once a second. ES states no formula and
  computes the number nowhere else (attack R2-NOTIFICATIONS-14). The dock menu
  lists rooms with highlights, opening `Destination.room` (DESKTOP-09). The
  headless role has no Dock tile (it is no application, PN 1.2.4); the badge
  reappears when the UI role launches, from the store.
- The UI role is a single instance (backbone 3.3 `app.lock`); a second launch
  behaves as the activator of PN 1.8.7: it yields activation to the running UI,
  posts `activationRequested` and exits without a window. The headless role is
  a separate process of the same executable and never takes `app.lock`.

#### 1.8.11 Health, settings and security surfaces

One banner area (highest severity first, one visible) renders, each with one
action: storage (`StorageHealth`: disk full with "Show storage", corrupt with
the salvage flow, read-only for a newer schema), session
(`SessionPresentation`), background delivery (PN's `DeliveryHealth` and agent
registration: requires approval, not registered, Fabric's notification
permission denied or alerts off (one permission for both roles), with buttons
that open the right System Settings pane through PN's platform API; for the
permission, Fabric's own page in System Settings > Notifications;
`DeliveryHealth.catchingUp(.serverPreparing)` and `.catchingUp(.slowLink)` are
rendered as progress, never as a problem or a banner severity), connectivity (after 3 s offline), ownership blocked, sealing key
waiting, identity changes (EI); PN's quit sheet, its "waiting for helper"
state and the Login Items button are views over PN's models. Settings panes: accounts and sessions (devices,
OAuth account management links), notifications (agent status, per-room
rules, keywords, sounds), security (recovery, backup, cross-signing,
verification, key export and import), appearance, media and previews (cache
use and Clear Media Cache, auto-download limit, link previews), calls
(devices, permissions), advanced (Export Logs…, developer: view source
toggle). Verification sheets (SAS emoji with the generated localised table, QR
display and scan via camera) and recovery setup are SwiftUI forms over EI's
models. A received request offering no method Fabric runs has its own step
(`incomingRequestWithoutSupportedMethod`), which says so and offers Decline
alone; each step's request answers come from `VerificationStep.requestAnswers`.
A sheet the window opened for an incoming request and the user never touched
closes by itself when the request ends elsewhere (the requester's cancel, an
answer on another own device, its prompt deadline), and with two open requests
the newest is offered; a sheet the user acted on keeps its result, whose
sentence names this device's cancel cause, so a found mismatch never reads as
the user's cancel (CR-W7-23, CR-W7-24). Search UI: one field, local results first with coverage labels (DC's
coverage per room), server results for unencrypted history merged by event ID
and labelled, every result of a page listed with its text, its kind (a message,
a room name or topic change) and the server's highlights, including the ones
the local query cannot match (a "Search Older Messages on the Server" button
under the results while a searched unencrypted room's stored history does not
reach its start, DC 14.9; each press asks for one page, CR-W6-11, CR-W6-14,
CR-W6-15); queries carry sequence numbers and only current results apply;
opening a result opens an event-focused timeline (DC) (SEARCH-05/08/09). Since
2026-11-16 the window being built is DESIGN.md 3.6.8, to the owner's order on
search: relevance order by default with Newest and Oldest, Slack's query
language and filters, and the server searched by itself in place of the button
above (DC 14.5, 14.9).

Composition in the app role (W12.1, CR-W12-8): every pane, the banner, the
quit sheet and the sheets are views over FabricUI's models, and their backends
run in the account's owner, as the owner's own command import would (the app
owns every account while it runs; the test host's control lines do the same).
An operation asked for while the coordinator is still acquiring the account
(right after launch, or re-acquiring after a stage change) waits up to 10 s
for the owner, woken by the account feed's commits, instead of failing:

| Surface | Model | Backend |
|---|---|---|
| Accounts | `SessionsModel` (with the account-management links of an OAuth account, found by the homeserver's discovery) | `DeviceSessions`: `GET /devices` through the coordinator; rename and sign-out are EI's `account.renameDevice` and `account.deleteDevices` intents inserted by the owner's writer; the devices of the user's retired stores on this Mac are marked as old sessions while `retiredSessionsOffered` waits for the user (`DeviceSession.origin` `.oldSessionOfThisMac`, an old device the server no longer lists added to the list, read through FabricRuntime's `OldSessionsOffer`), and the offer's answer (removed or declined) is `edge.deviceManagement`'s `answerOldSessions` action, which records the item (EI 1.12; W12.5). `SessionsModel` gives it: `removed` once a sign-out that included an old session the list offers succeeded and left none the server still lists (in the same bounded action; one the server no longer lists counts as removed already, EI 1.12 T9, so the old sessions may go one sign-out at a time, as the rows offer them), `declined` for the row's Not Now (`declineOldSessions`, `SessionsActivity.decliningOldSessions`, notice `oldSessionsKept`); once the pane answered, its lists show no old session even before the owner imported the answer (one the server still lists shows as an ordinary session, one it no longer lists is left out). `DeviceSessions` lives in FabricUI over any `AccountOperationRunner` (the app's `OwnerOperations`, now in FabricRuntime), so the test host's session lines drive it too (CR-W12-30) |
| Notifications | `NotificationSettingsModel`, built at the first read of the account's facts and updated at every commit, health change and agent state | `NotificationSettingsBackend`: push-rule choices become `NotificationSettingsEditor`'s minimal `sync.editSharedDocument` commands over the stored rules (PN's `NotificationRulesReading`); "Notifications on this Mac", privacy and receipts are `LedgerPreferences` writes in the owner; background delivery is `DevicePreferences`, whose `agentStatusChanged` lets the registrar reconcile |
| Security | `SecurityModel` (its `SecurityOverview.keyStorage` is EI 1.26's verdict), `SecurityActionModel` | `SecurityGateway`: EI's identity operations (`IdentityOperations.start` with the prepared material in one owner transaction, followed to the journal's end; turning backup on and off, `disableBackup`, and the key-storage repairs `storeHeldSecrets`, `reencryptUnderDefault` and `removeOtherCopies`, the last only with its consent, CR-W8-15, CR-W10-15), recovery entry checked with `RecoveryValidator` then `adoptIdentity`, or adopted as the backup's own decryption key when it opens no secret-storage key but opens the current version (`EnteredBackupKey`), the default key the user entered, or the new default key an operation the pane started made (its key ID chosen by `PreparedIdentityOperation`, kept once the operation succeeded, never the passphrase), kept in memory for the backup actions, key export and import through the lease's key transfers (`AccountRuntime.exportKeys`/`importKeys`), verification through the account's flows, withdrawal and acceptance as `e2ee.pin` |
| Appearance | the text size pop-up | the window's text size (View › Bigger) |
| Media | cache use, Clear Media Cache, the automatic download limit | the opened accounts' `DiskMediaCache`; the consent is built by the confirmation only |
| Calls | the next call's camera, the capture permissions | the account's `CallDeviceChoice`; the privacy panes of System Settings |
| Storage | `StorageSettingsModel` | `FileDamagedUIStateAccess` over the data root; FabricUI's `DraftStore` restores salvaged drafts (never over a newer draft) |
| Advanced | Export Logs | PN's exporter |
| Banner | `HealthBannerModel` | the account's `SessionModel`, the process's `HealthBoard` (with the registrar's needs-approval or not-running state while background delivery is on), the network path of PN's system events, and the security overview's identity state; nothing is read and no SwiftUI view is built before the first frame |
| Sign in another device | `LoginTokenModel` (Settings › Accounts), built the first time it is asked for and following the account's stored server facts from then on; offered only to an account whose stored `CredentialAPI` is `.legacy` (EI 1.10: the endpoint authenticates by UIA, which the OAuth 2.0 API cannot use, so an OAuth account is `signedInThroughOAuth` whatever the server says) while its facts list `m.get_login_token` with `enabled: true` (absent, `false` or not yet read: not offered, `LoginTokenAvailability`, owner decision 15); never offered to a guest, whose `guest_access.md` list has no `POST /login/get_token` (EI S12: `guestAccount`, read from the stored credentials' `access` in the same snapshot as the API, `CredentialsIssuer`, CR-W11-23); generating asks through the account's `UIAStageModel`, then shows the token with a countdown on an injected clock that clears it when `expires_in_ms` has passed; typed failures (`LoginTokenFailure`: authentication abandoned, refused, connection), a cancel returns to idle; an `M_LIMIT_EXCEEDED` answer is the temporary `rateLimited(remaining:)`, counted down on the same clock from `retry_after_ms` (60 s without one, `login_token.yaml`'s one request per minute), during which `generate()` and `dismiss()` do nothing, ending in idle; the token (`LoginTokenText`, unloggable) is never logged or stored (CR-W11-23) | `AccountLoginTokens`: the credentials' issuer and their access (`CredentialsIssuer`, the `auth_api` and `access` columns only) and the stored facts read in one snapshot through the account's readers, woken by `serverFacts` changes; re-checked before each request, which is EI's `SignInFlows.generateLoginToken` (`POST /login/get_token`, UIA, never an intent, so the token never reaches a store) |
| Interactive authentication | `UIAStageModel`, one per account | the window's form window while an operation waits; the answer is applied to the parked intent in the owner (`account.provideInteractiveAuth`'s effect, or `IdentityOperations.provideAuthentication`) |
| Quit sheet | `QuitSheetModel` | `applicationShouldTerminate` computes every ownable account's `EffectiveNotificationState`; Fix carries out the most important reason's button and keeps the app running; the silenced reasons live in the app's user defaults |
| Re-authentication | `ReauthenticationModel` | `FlowsReauthentication` with the store's identity keys and the owner's token refresher (`AccountRuntime.refresher`), after the homeserver's discovery, the owner waited for as above while the coordinator re-acquires a soft-logged-out account |
| Guest upgrade | `GuestUpgradeModel` (1.4.7) | EI's `GuestUpgrade` (EI 1.36) in the account's owner: the journal's commits through the owner's writer and token refresher, the `/register` exchange under the anonymous scope, the outcome's new account (if any) through `AccountCreation`; the sheet stays until the re-composed member owner holds the account |
| Capabilities | `AccountCapabilities` (1.4.7), one per account | the account's registry row (`RegisteredAccount.access`) and its stored server facts; changes with `accountsChanged` |

A banner's or pane's System Settings button goes through PN's registration
(Login Items) or an opener of Fabric's page in System Settings ›
Notifications and the privacy panes, which in-process tests replace. Link
previews are not offered: no timeline code renders a preview yet (1.5.8), so a
switch would change nothing.

#### 1.8.12 Attention publication

PN's `ReceiptGate` (10-process-and-notifications 1.11.3) decides when a
receipt may be sent and builds the `ReadEvidence`; PN's focus predicate (its
1.7.9) decides suppression. ES supplies their inputs as raw facts: FabricUI's
`AttentionPublisher` (main actor) maintains the backbone's `AttentionFacts`
(backbone 2.3) and writes it into the process's `Mutex` source on every change,
at most once per frame:

- `window` from `NSApp.isActive`, the key window and `occlusionState`
  (miniaturised counts as not attended);
- `session` from PN's `SystemEvents` session-lock events; the session is also
  inactive while every display sleeps (`displaysAsleep` until `displaysAwake`,
  PN 1.3.6);
- `lastInput`: the `ContinuousClock` instant of the last input event in
  Fabric's windows (an `NSEvent` local monitor, no global monitoring). It is
  not limited to those windows: consumers refresh it from PN's system-wide
  `InputIdleSource` (`CGEventSource.secondsSinceLastEventType`, no permission;
  PN 1.3.6), so a user who reads the open room while using the mouse or
  keyboard elsewhere is still attentive. The publisher never converts it into
  "recent" or "idle": consumers judge recency against their own clock, so a
  user who walks away is not focused after 5 minutes and sends no receipts
  after 120 s of system-wide idle even though no event and no frame happens
  (attack R1-B2, R2-NOTIFICATIONS-06);
- `timeline`: the account, room and thread shown, whether the newest row is
  visible, and each row that is at least 50% visible with the instant it became
  so (`visibleSince`, kept while it stays visible) and whether the user sent it.
  Thread rows are reported only from an open thread view.

The timeline controller computes visibility from the table's visible rect and
row frames during the frame update it already performs, so publication adds no
layout pass; because `visibleSince` is an instant, a row that stays visible
needs no further frames for the gate's 1 s dwell to complete (the gate's driver
has its own timer). A message scrolled past while the window is occluded is
never reported as visible, so it can never be marked read (C5).

#### 1.8.13 Localisation

- No asset catalogs or string catalogs exist under the CLT. Base strings live
  in `Localization/en.strings`; `scripts/gen-strings.rb` generates `L10n`, one
  function per key with typed positional parameters (`L10n.memberJoined(name:
  UserText)`), so base formats and arguments cannot disagree. Other languages
  are `Localization/<lang>.lproj/Localizable.strings`, copied into the bundle
  by `scripts/bundle.sh` (not SwiftPM resources, G7); both roles read them from
  `Bundle.main`.
- `L10nFormatter` is a single-pass positional formatter over `%1$@`, `%1$d`
  placeholders; arguments are inserted, never re-scanned (C98); a template whose
  placeholders differ from the base yields the base string and a `fault` line,
  never a throw (C104). User content is only ever an argument, bidi-isolated.
- `L10n` and the formatter live in a new ES target `FabricStrings` (level 3)
  linked by FabricNotify, so notification titles and bodies in the agent use the
  same checked strings and have a non-localised fallback (requested, 6.1).
- Dates and times use `Date.FormatStyle` with the autoupdating locale in
  FabricPresentation only, refreshed on `NSSystemTimeZoneDidChange`,
  `NSCurrentLocaleDidChange` and `NSCalendarDayChanged` (I18N-07).

#### 1.8.14 UI state store

`ui.sqlite` (backbone 3.1: single writer, the app holding `app.lock`;
crash-safe, backbone 2.4) holds UI state only: drafts, scroll anchors and the
selection. No decision that changes behaviour lives here (the
background-delivery preference and the registration stamp are in
`registry.sqlite`, PN 1.2.3), so losing this file can never turn background
syncing back on (attack R1-IC-15). A missing file is created empty. The file's
`CorruptionPolicy` is `.recreate` (backbone 2.4): a corrupt file is renamed
aside to `ui.sqlite.corrupt-<n>` and kept (never deleted, backbone 5.4) and a
new one is created, so the UI starts with defaults (STARTUP-04; attack
R2-INTEGRITY-05); Settings
→ Storage lists the damaged file, offers "Recover drafts" (read-only open of the
renamed file, sealed drafts unsealed with the account key) and "Remove damaged
UI data", whose confirmation constructs the `DestructiveConsent`.

```sql
CREATE TABLE draft (
  account     BLOB    NOT NULL,      -- AccountKey
  room_id     TEXT    NOT NULL,
  thread      TEXT    NOT NULL,      -- ThreadSelection encoding: `main` or `thread:<root event ID>`
  document    BLOB    NOT NULL,      -- sealed RichDocument plus pill targets (<= 256 KiB)
  PRIMARY KEY (account, room_id, thread)
) STRICT, WITHOUT ROWID;

-- uiDraft version 2: the send a draft's text became, written with the draft in one transaction before the send is
-- submitted (`DraftStore.markSending`) and deleted with it once the inbox recorded the send. A kill or a power cut
-- between that record (power-safe) and the deletion (crash-safe) leaves both rows; the next restore drops the draft
-- when the account recorded `txn_id` (its outgoing items, the inbox, the store's rows, or an event linked to it), puts
-- it back when the account never did, and leaves it unshown while the store cannot say. Every other write of the draft
-- deletes this row, and the row counts only while `draft.document` is still byte for byte its `document`, so a save by
-- a build of version 1 (which never touches this table) makes it void.
CREATE TABLE draft_sent (
  account   BLOB  NOT NULL,
  room_id   TEXT  NOT NULL,
  thread    TEXT  NOT NULL,
  txn_id    TEXT  NOT NULL,
  document  BLOB  NOT NULL,
  PRIMARY KEY (account, room_id, thread)
) STRICT, WITHOUT ROWID;

CREATE TABLE scroll_anchor (
  account    BLOB    NOT NULL,
  room_id    TEXT    NOT NULL,
  anchor     INTEGER NOT NULL,       -- AnchorKind: 1 live edge, 2 item
  item_id    TEXT,                   -- event or transaction ID; NULL iff anchor = 1
  offset_pt  REAL,                   -- NULL iff anchor = 1
  PRIMARY KEY (account, room_id),
  CHECK ((anchor = 1) = (item_id IS NULL)),
  CHECK ((item_id IS NULL) = (offset_pt IS NULL))
) STRICT, WITHOUT ROWID;

CREATE TABLE selection (
  id       INTEGER PRIMARY KEY CHECK (id = 1),
  account  BLOB    NOT NULL,
  room_id  TEXT    NOT NULL
) STRICT;
```

Drafts are sealed with the account's sealing key (they are user text). A
missing row for `selection` means "no room selected"; window frames and split
positions use AppKit's frame autosave.

### 1.9 Launch and offline behaviour (ES side)

PN owns the startup state machine; ES guarantees the UI side:

1. `Sources/Fabric/main.swift` contains only the role dispatch, byte-identical
   to the backbone's template (G8, lint L15): the parser of backbone 1.4.1 reads
   the agent-role argument defined there and calls `AgentRole.run()` from the
   agent-role library, calls `AppRole.run()` from FabricAppRole (the UI
   composition root) when no role argument is present, and exits with
   `EX_USAGE` on any malformed or unknown role argument, so a plist and parser
   that disagree fail at the first launchd start instead of starting a UI
   (attacks R3-NOTIFICATIONS-02, R3-INTEGRITY-05). ES names neither the
   argument's spelling nor the parser's type; both are the backbone's. The
   agent role creates no `NSApplication` (PN 1.2.4) and nothing below runs. In the UI role,
   `AppRole.run()`: `FabricApplication.shared`, Fabric's `NSApplication`
   subclass, named before anything else touches the shared application so that
   AppKit's `terminate:` and the quit Apple event are its own and Quit is
   answered while a sheet is open (backbone 3.3, App quits), with activation policy `.accessory`
   (no Dock tile, menu bar or switcher entry, but able to be active and to
   yield activation), installs PN's `NotificationResponseRouter` as the
   `UNUserNotificationCenter` delegate before `finishLaunching`, handles the
   `--activation <seq>` launch argument (reads the `agent.sqlite`
   `activation_request` row) and tries `app.lock` (PN 1.13 `instanceLock`).
   When a running UI holds it, this instance is the activator of PN 1.8.7:
   it yields activation, posts `activationRequested` and exits without a
   window, never having been a regular application, so Fabric's own code adds
   no second Dock tile or menu-bar switch for a relayed click; whether
   LaunchServices shows a tile for a launching instance before its first
   instruction runs is measured, unattended through `FabricTestDriver`
   (1.13.7), by PN's wave-0 check W0-3, which names the fallback if it does
   (attack R3-NOTIFICATIONS-09). When it
   takes the lock, it sets `.regular` and calls `run()`; both happen before
   `finishLaunching`, so the UI's own Dock tile appears exactly once. No
   SwiftUI scene, nib or resource bundle is loaded.
2. `applicationWillFinishLaunching`: the window shell with the correct
   appearance and restored frame.
3. Off-main, in parallel: open the `ReaderPool` (query-only) and read
   the first `RoomListPage` (60 rows), the last selection from `ui.sqlite`, and the
   selected room's cached `TimelineWindow` (last 50 items) with visible-row
   layout; avatars only from the disk cache.
4. Apply; `launch.firstFrame` ends at the first display-link callback with the
   room list populated. No request, decryption, Keychain prompt, WebRTC factory
   or SwiftUI view precedes it (C83). The sealing-key read runs off-main with
   PN's and EI's 50 ms budget; rows needing it show placeholders until it
   arrives.
5. After the first frame: runtime start (ownership, sync), launch sweep of the
   media cache (per account, when its session starts watching; 1.5.3),
   server-facts job, prefetch of visible avatars.
   AppKit activates the app before the process is open and the first frame
   drawn; an activation heard during the launch is kept and handed to the
   runtime when it starts (`ProcessRuntime.activated()`, PN 1.8.1), so the
   launch's activation still asks for a notification permission nobody
   decided, never before the first frame (CR-W12-9).

Offline launch is the same sequence: the coordinator's gate holds requests;
connectivity starts `unknown` and becomes `online` only after an answer; the
UI, cached timelines, media from the disk cache and local search work; no
server-derived fact flips to a negative value on failure (STARTUP-10). A store
that cannot be opened is a visible error state with its actions, never an empty
or memory-only UI (C81).

### 1.10 Performance budgets and the benchmark harness

Release builds on this machine (backbone 0.3 environment). Budgets may only be
tightened (backbone 9.1). Each row is a product target protected by a counted
test in the unit, ui, integration or system suite (backbone Law 22, owner
decision 18, docs/TESTING.md rule 4; ES-B12's `RigTimeTests` runs in system and
ES-B17's `CallSetupSignallingTests` in unit): requests and decryptions before the first
paint, store reads, rows read, layout passes and row views per frame, frame
applications, held bytes, cache entries, timer firings. "Protected by" names
that count; a count another run-17 package still owes names the package until
its test lands (CR-W13-99). The scenario column names the release-report
measurement, which never fails a run or holds a package's Done (CR-W13-26). A
row marked *report only* says why no count bounds it further. ES-B18 and
ES-B19 are the owner's sliding-sync trigger (attack R3-PERFORMANCE-05).

| ID | Metric | Budget (reported target) | Protected by (gating count) | Scenario (report) |
|----|--------|--------------------------|-----------------------------|-------------------|
| ES-B1 | Cold launch to first frame, 2,000 cached rooms, network blocked | p50 250 ms, p95 350 ms; zero requests and zero decryptions before the paint | Zero requests and zero decrypt calls before the first frame (`LaunchPathTests/firstFrameMakesZeroRequestsAndZeroDecryptCalls`, FabricAppRoleTests); the first page's steps equal at 100, 1,000 and 10,000 rooms (`RoomListVolumeTests/firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms`); zero Megolm decryptions on a relaunch (`DecryptionCountTests/relaunchOverDecryptedEventsMakesZeroMegolmDecryptions`); a launch on just over two pages of rooms shows one page, with no request and no decryption, runs the account store's fixed list of statements before its first frame as often as a launch on just over one page, and every statement but the spaces rail's top-level spaces read takes the same steps at both sizes (that read walks the room list until it has its page of spaces, an open item) (`LaunchPathTests/firstFrameOnTwoPagesOfRoomsRunsTheStatementsOfOnePageAndNoRequest`, CR-W13-141, CR-W13-145) | `app.coldLaunch` |
| ES-B2 | Room switch, warm room | p95 16 ms from click to first timeline frame | The warm room's rows at the first refresh with every read held, and no Core Text work on the `LayoutWorkMeter` (`TimelineWorkTests/warmRoomSwitchShowsItsRowsAtTheFirstRefreshWithNoReadAndNoLayout`, CR-W13-141) | `app.roomSwitchWarm` |
| ES-B3 | Room switch, cold room with 100,000 events | p95 60 ms | Two reads (the window of at most 100 rows and the room's capabilities) and the same layout work in rooms of 120 and 1,200 messages: each window row measured once off the main actor and only the first screen typeset (`TimelineWorkTests/coldRoomSwitchMakesTheSameTwoReadsAndLayoutWorkWhateverTheRoomsSize`, CR-W13-141); the window statements never scan a large table (`StatementPlanTests/hotStatementsNeverScanLargeTables`) | `app.roomSwitchCold` |
| ES-B4 | Scrolling 10,000 mixed messages at 120 Hz | frame time p99 under 8.3 ms, none over 16.7 ms; main-thread work per frame p99 under 4 ms | Scrolling a two-page window from the live edge to its top measures no row again, typesets each row at most once, reads nothing, and no step configures or typesets more rows than lie within a screen of the viewport (`TimelineWorkTests/scrollingATwoPageWindowMeasuresNothingAgainAndTypesetsEachRowAtMostOnce`, `LayoutWorkMeter`, CR-W13-141, CR-W13-145); a client that keeps asking is bounded per frame (`FrameSchedulerTests/clientThatKeepsAskingIsBoundedPerFrame`) | `app.scroll10k` |
| ES-B5 | Typing at 30 keys/s in a room with 10,000 members while 50 events/s arrive elsewhere | main-thread time per keystroke p99 under 8 ms; no store, crypto or network signpost interval starts on the main thread | Mentions against 10,000 members are asked off the main thread (`ComposerVolumeTests/mentionsAgainstTenThousandMembersAreAskedOffTheMainThread`); each keystroke is one reaction with no layout pass and no draft-store call, and the held answers show the popup once (`ComposerVolumeTests/keystrokeMakesAtMostOneLayoutPassAndNoMainActorStoreRead`, CR-W13-141) | `app.typing` |
| ES-B6 | Send to echo visible | p95 16 ms (backbone) | The echo is published while the submission's commit is held, with zero syncs of the TestVFS ledger before it (`SendEchoMechanismTests/tenSendsShowTheirEchoesWhileTheirInboxCommitIsHeldAndNothingIsSyncedFirst`, BB-A23) | `app.sendEcho`; under attack X2's three parallel `dd` writers `app.sendEcho.diskLoad` (BB-A23's echo leg, `EchoUnderDiskLoadReportTests/echoStaysFastUnderParallelDiskLoad`, `gui`; its poster leg is PN 1.15's `notify.posterAdds.diskLoad`) |
| ES-B7 | HTML to `RichDocument` | p50 20 µs typical; 64 KiB worst case under 5 ms | *Report only*: one pass of the parser over the input, a constant cost per byte that no count of Fabric's bounds further | `richtext.parse` |
| ES-B8 | Measuring a typical message at 600 pt; the same with two typeset formulas (W12.6) | p50 60 µs | One Core Text typesetting per measurement and one per formula, and no font made after a thread's first (`LayoutWorkTests/measuringATypicalMessageTypesetsItOnceAndMakesNoFontAfterTheFirst`, CR-W14-57, CR-W13-141); the microseconds are Core Text's, a report; how often Fabric measures is ES-B4's count | `layout.measure`, `layout.measure.maths` |
| ES-B9 | 4000 × 3000 JPEG decoded to 400 px | under 15 ms | *Report only*: ImageIO's decode, a platform cost per image | `media.decode` |
| ES-B10 | Coordinator overhead per request (admission, classification; fake transport) | p99 under 50 µs | *Report only* for the time (a constant per request); what the coordinator holds is counted (`CoordinatorCensusTests`) | `net.coordinator` |
| ES-B11 | App idle CPU with 1,000 rooms, receipts and typing streaming into another room: window frontmost and static / occluded / minimised | under 2% / 0.5% / 0.5%; no Core Animation animation on a layer outside the visible bounds | A refresh with nothing waiting runs no frame and a source with nothing asked pauses (`FrameSchedulerTests/refreshWithNothingWaitingRunsNoFrame`, `FrameSchedulerTests/repeatedRequestsRunTheClientOnceThenTheSourcePauses`); the CPU share is a report | `app.idleCPU` |
| ES-B12 | Requests in 10 idle minutes (`MemoryHomeserver`'s exchanges and each member's request log, in a `HostRig`) | owner: exactly one long poll per 30 s period, none in flight beside another, and the scheduled token refreshes (one per half token lifetime: 4 per 10 minutes with 5-minute tokens), nothing else, also for an owner that caught up with an encrypted room and a peer's message (no member list, key query, receipt, to-device or room-key request); under tuwunel's presence re-send after a timed-out poll, exactly one immediate repoll per held poll; non-owner: none | Exact request counts on the manual clock: two idle hours against an answering server are exactly one long poll per 30 s (`RigTimeTests/twoIdleHoursAgainstAnAnsweringServerAreExactlyOneLongPollPerThirtySeconds`); 20 periods with the last poll still held, max in flight 1, non-owner 0 and exact refreshes (`IdleRequestsSystemTests/idleRequestsAreExactlyOneLongPollPerPeriod`, BB CR-W13-129, CR-W13-133) | none (the counts are the measurement) |
| ES-B13 | App memory, 1,000 rooms, 100,000 cached events, one room open, idle | physical footprint under 200 MB, decoded images extra within their cap | The idle list holds its first page and the timeline one page, equally for accounts of 62 and 186 rooms (`TimelineIdleHoldingTests/idleListAndTimelineHoldOnePageEachForAnAccountThreeTimesLarger`, CR-W13-85) | `app.memory` |
| ES-B14 | Scrolling 2,000 voice messages and 2,000 12 MP photos top to bottom and back | peak footprint under 400 MB; downloads only within visible ± 2 screens; footprint back within 10% of the start | Media interest follows the rows in the table while scrolling (`InlineImageTests/inlineImageInterestFollowsTheRowsInTheTableWhileScrolling`); cache entries and bytes at their caps (1.5.3); the footprint is a report | `app.mediaScroll` |
| ES-B15 | Upload and download of an encrypted file of any size | what the transfer pipeline holds does not follow the file's size (MEM-05) | As counts (CR-W13-85): the cipher's held bytes (`crypto.attachmentChunks`) peak at two 1 MiB chunks when a 4 MiB and a 64 MiB file are staged and opened; every read is the next chunk and every chunk is on disk before the next is read; the upload body is the staged file and a download goes to its file as it arrives, holding one delivery; the keystream at offsets past 2^31 and 2^32 is the counter block of that offset, and sparse files of 4,000,000,001 and 2^32 + 17 bytes are planned and read at their offsets; decrypted file equals the source (`TransferStreamingTests` (FabricMediaTests), `AttachmentStreamingAccountingTests`, `AttachmentKeystreamLargeOffsetTests` (FabricCryptoTests), `ResponseCollectorHoldingTests` (FabricNetTests)) | the footprint and time of a 4 GB transfer (`MediaTransferReportTests`) |
| ES-B16 | Catch-up of 300 updated rooms | one UI application per frame; no main-thread interval over 50 ms | The first frame shows exactly one page of rooms from one read (`CatchUpRoomListTests/firstFrameShowsExactlyOnePageOfRoomsFromOneRead`); a catch-up applies at most once per frame and never between frames, from reads none of which starts on the main thread (BB-A8 `CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame`, CR-W13-141) | none; the 50 ms interval is a signpost and report figure that fails no test (backbone 6.2) |
| ES-B17 | Call setup, Fabric to aiortc on loopback, no TURN | invite sent to first remote frame p95 under 1.5 s | No timer and no TURN request on the setup path (`CallSetupSignallingTests/callSetupSignallingHasNoTimerAndNoTurnRequest`, FabricVoIPTests, CR-W13-26) | `call.setup` in `CallSetupReportTests` (FabricCallMediaTests) |
| ES-B18 (reporting) | First sign-in to a large account: seeded tuwunel (`seeded(.largeAccount)`, 1.13.1: 3,000 rooms, 200 encrypted rooms of 300 members), loopback | first 60 rooms rendered p95 under 10 s after the token arrives; store `initialized` under 120 s; no main-thread interval over 50 ms | The main-thread clause is ES-B16's count; no other clause gates (the owner's sliding-sync evidence) | `app.firstSyncLargeAccount` (gui: `AppGuiReportTests/appFirstSyncLargeAccountReport`, the bench bundle's sign-in form on an empty root, the rooms counted in the room list's rows on screen); headless companion `host.firstSyncLargeAccount.*` (`FirstSyncLargeAccountReportTests`: an app-role host, rooms read as listed in `room_list_entry`, a weaker oracle that needs no bundle) |
| ES-B19 (reporting) | Wake to live on the same account after 48 h asleep (20,000 events in 1,500 rooms arrived meanwhile), agent role owning | a message nio sends 30 s after wake is notified p95 within 30 s of being sent; a call invite sent then rings with at least 20 s of its 60 s lifetime left | none (the owner's sliding-sync evidence, never gated) | `system.wakeToLiveLargeAccount.*` in `WakeToLiveReportTests` (FabricSystemTests) |
| ES-B20 | Thread card open (DESIGN.md C54), from the open as the replies bar opens it to the refresh that shows a reply: cold (caches empty) / warm (shown before) | p95 60 ms / p95 16 ms | Opened as the window opens it, through the card (`ThreadCardController.show`) with the conversation's root item, which shows alone while the thread's window is read. Cold: from the root shown alone, two reads before the replies show and the same layout work for threads of 120 and 1,200 replies, each reply of the window measured once off the main actor and only the first screen of the card the replies fill typeset before they show, so no reply shows without its lines; no read on the main thread; warm: the replies at the first refresh with every read held and no Core Text work (`ThreadCardWorkTests/coldThreadOpenMakesTheSameReadsAndLayoutWorkWhateverTheThreadsSize`, `ThreadCardWorkTests/warmThreadReopenShowsItsRepliesAtTheFirstRefreshWithNoReadAndNoLayout`, FabricUITests; DESIGN.md R3-8 revising CR-W14-12; CR-W13-175) | `app.threadOpen` (`.cold`, `.warm`) |

Harness:

- Library scenarios (`richtext.*`, `layout.*`, `media.*`, `net.*`) live in
  `Sources/FabricBench/EdgeAndSurface/` (FabricBench is DC's framework, one
  folder per owner): 3 warm-ups, N measured runs on `ContinuousClock`, median,
  p95, p99 to JSON.
- App scenarios (`app.*`) launch the bundled app with `--perf-scenario <name>
  --perf-root <seeded root>` (a debug-only argument set compiled into release
  bench builds through `BuildIdentity.benchmarks`); the app loads a store seeded
  by DC's `SyntheticTimeline`, drives the UI in code (selects rooms, scrolls by
  moving the clip view each display-link tick at a fixed speed, types through
  `NSTextInputClient`), records frame timestamps from the display link and the
  signpost intervals of interest, writes JSON and exits. Cold launch is measured
  between the launcher's and the app's reads of
  `clock_gettime_nsec_np(CLOCK_UPTIME_RAW)`. The footprint is the app's own
  `phys_footprint` and its lifetime maximum (`proc_pid_rusage` on its own pid,
  read in the app role's BB 1.6 island `OwnFootprintIsland.swift`, CR-W12-10),
  so no tool inspects the app from outside; CPU comes from `ps -o time=` deltas.
- `scripts/bench.sh --report` runs each scenario five times and prints the
  median of the runs' median, p95 and p99 beside the row's target and the
  previous milestone's figure (`.build/benchmarks/reports/<host>/<milestone>.json`, the
  one with the latest `recordedAt`), marking a figure over its target or more
  than 10% worse as a work item. It exits 0 whatever the figures, 70 only when a
  scenario's functional check fails (its run exits non-zero), and 64 on bad
  arguments; `--commit-milestone NAME` writes the report as
  `.build/benchmarks/reports/<host>/NAME.json` in ignored local storage, and `--include
  DIR` joins the figures the `*ReportTests` suites wrote (`ReportRun`, figure
  format 3) (CR-W13-26). `app.*` scenarios need the logged-in GUI session and
  run in `AppGuiReportTests` (`gui --opt-in`).
- Always-on guards: the fault proxy's and `MemoryHomeserver`'s request
  counters in system tests and SQLite step counters in store tests. The main
  thread is protected by counts, not timing (backbone 6.2): the main-actor
  call counts fail a test when a store, crypto, network, decode or Keychain
  call runs on the main actor, and the per-frame counts of the hand-driven
  frame source fail it when catch-up reaches the interface as more than one
  application per frame. The main-actor probe is the counting reader in front
  of a model's snapshot reads (a read started on the main thread is counted,
  `CountingReader`, `GatedReader`), the composer's typing counts and the
  timeline's `LayoutWorkMeter` (CR-W13-141); crypto, network and Keychain calls
  stay fenced structurally (G5, actor and `@concurrent` APIs). A main-thread interval over 16 ms or 100 ms is a signpost and
  release-report figure only (backbone 6.2, 7.5, 9.1) and fails no test.

The bundle's `app.*` scenarios (W12.1, CR-W12-6) run on roots the `gui`
suite seeds through DC's writers (`SeedPlan`: rooms in list order, their
messages, a 10,000-member room for ES-B5), drive the window after the runtime
started, and write their samples: room switches end at the refresh that shows
the room's rows; ES-B4 times the display link itself (`FrameMeter`: each
refresh's start and duration while the clip view moves at 2,400 pt/s; the
scroll moves with the meter's refresh dates, each refresh's start in the
bundle and a fixed period apart for hand-driven test frames, so a run of
`pacing.run` lasts a fixed number of refreshes in tests, CR-W12-44); ES-B5
counts a keystroke's insertion plus the refreshes until the next key, with the
"50 events/s elsewhere" load made of 50 sends a second recorded in the second
room (store commits, echo and list updates the window applies; an offline
bench root receives no sync traffic), and its signpost clause is a report
only (backbone 6.2: a main-thread interval fails no test); the per-keystroke
counts of `ComposerVolumeTests` gate (CR-W13-141); ES-B11 reads the kernel's process
CPU clock per phase (frontmost and static, covered by an opaque window,
minimised), cross-checked against `ps -o time=` around the run, without the
receipt and typing stream (no sync traffic offline) and without the Core
Animation clause, which the in-process audits keep; ES-B13 reads the app's own
footprint once one room is shown and the app is idle. ES-B14
`app.mediaScroll` (CR-W12-10) runs on a root whose first room holds 2,000 12 MP
photos and 2,000 voice messages from another member, in turn, with the photos'
server thumbnails (every bucket a row may ask for) seeded into the account's
media cache, since the offline root has no server; the window scrolls that
room at 20,000 pt/s to its oldest row (the clip view at the top with nothing
more stored before the timeline's window) and back to the live end, each end
held for half a second of refreshes, and
reports the footprint before, its lifetime maximum and the footprint after
settling, with the most media interest the timeline held at one refresh
beside the rows one screen shows; the budget's "downloads only within visible
± 2 screens" is checked as that interest staying at most five screens of
rows. ES-B20 `app.threadOpen` runs on a root whose first room's newest
messages root 30 threads of 200 replies each (the replies placed before their
roots, as over federation, so the conversation's window holds every root, and
appended to each thread's order as the sync merge appends them): each thread's
card opens once as its replies bar opens it, cold, then the last four again in
turn, warm, each timed to the refresh that shows a reply, the card closed
after each open. ES-B18 `app.firstSyncLargeAccount` runs on an empty root
whose `app.firstSyncLargeAccount.sign-in.json` names the seeded large
account's server (a tuwunel of the run's own on loopback), user and password:
the window's sign-in form is given them as the user types them, signs in as a
new device, and the scenario times, from the refresh at which the server has
issued the token, the refresh that shows the room list's first 60 rooms and
the store's `initialized`, read at each commit of the account's change feed.

ES-B18 and ES-B19 are the measurement the owner's sliding-sync decision depends on
(REQUIREMENTS, owner decisions: classic `/v3/sync` "is revisited only if
first-sync benchmarks on large accounts miss their budget"): both run against
real tuwunel compute on a seeded account, never a synthetic delay, and a miss is
reported to the owner as that decision's trigger rather than tuned away (attack
R2-PERFORMANCE-09). ES-B18 counts rooms as rendered when they are on screen. Its
time is dominated by what classic sync cannot shorten: tuwunel computes the
whole skeleton response before its first byte (backbone F21), and the two-pass
reader indexes the whole body before the first segment commits (DC 6.3 step 4),
so the first rooms appear only after compute and transfer of the entire
skeleton. Rendering each segment as it commits removes only the apply time of
the later segments; it is kept because it is free, not claimed as a fix. That
is exactly the cost sliding sync would remove, which is why ES-B18 reports to the
owner instead of gating the build (attack R3-PERFORMANCE-05).

#### 1.10.1 Optional Instruments and UI-automation layer

Xcode is installed (REQUIREMENTS, signing decision), which makes three tools
available. SwiftPM stays the build system and every suite above stays runnable
with `swift test` and the CLT; this layer adds evidence where the in-process
harness is weakest and is never required for a package's Done rule except
where a test below says so.

| Tool | Use | Command (owner `scripts/test.sh profile`, which dispatches to `scripts/profile.sh`, and `scripts/test.sh gui-automation`, which dispatches to `scripts/gui-automation.sh`) | What it strengthens |
|------|-----|--------------------------------------------------------------|---------------------|
| `xctrace` (Instruments) | Records a trace of any `app.*` scenario or of the agent role under load with the Time Profiler, Allocations, Leaks, VM Tracker and `os_signpost` instruments; `xctrace export` writes the trace's signpost intervals as XML (`<scenario>-signposts.xml`, the `os-signpost` table) beside the scenario's FabricBench JSON report, for the owner to read; nothing checks them against a budget | `scripts/test.sh profile <scenario> [--template <name>]`, traces under `.tools/traces/<run>/` | Figures attributed by Apple's tooling instead of self-reported timestamps; a figure the report-only `scripts/bench.sh --report` marks as a work item (1.10, CR-W13-26) can be traced to show where the time went, while the gate stays the row's counted test; the agent's growth over PN-S28b's report run (backbone 9.1) is attributed per allocation site |
| XCTest UI testing (`XCUIApplication`) | A small checked-in `Tests/XCUI/FabricXCUI.xcodeproj` with one UI-test bundle that launches the already assembled `build/Fabric.app` by URL, drives it through the accessibility layer out of process, and runs `performAccessibilityAudit()` | `scripts/test.sh gui-automation` (runs `xcodebuild test`; needs Accessibility permission for the runner once) | SwiftUI forms, whose accessibility tree is empty in process (E8), get a real audit instead of lint ES4 alone; end-to-end GUI flows run against the real bundle: room list ordering after a mouse selection (R2-PERFORMANCE-14), sign-in sheet, verification sheet, health banners |
| `xcodebuild -scheme Fabric-Package test` | Builds and runs the SwiftPM test targets with Xcode's toolchain, where Swift Testing needs no plugin flag | used by `scripts/test.sh` when `xcode-select -p` points into Xcode | Same tests, same results under either toolchain; the CLT path keeps the plugin flag (F16) |

The UI-test bundle imports no Fabric module (it sees only the app's
accessibility tree and the fault proxy's counters), so it cannot test Fabric
against itself; nio and tuwunel remain the counterparts behind the app.



### 1.11 Observability (ES side)

- Categories (backbone 7.1): `launch`, `network`, `media`, `voip`, `ui`.
  `notice` for state transitions worth reading later: connectivity changes,
  breaker open and close, rate-limit pauses, session presentation changes, call
  phase changes, cache budget evictions; `error` for classified failures after
  policy (a give-up, a terminal media failure); `fault` for impossible
  classifications, unsupported-item fallbacks, invariant breaks.
- Correlation: `RequestTrace` (the caller's `TraceID` plus attempt number) on
  every request line; a random public `CallTrace` on every `voip` line with the
  hash-masked call ID; media lines carry the hash-masked `mxc`.
- What is never logged: URLs and paths (they contain identifiers; lines carry
  the `OperationID`), headers, request and response bodies, SDP and ICE
  candidates (the SDP's `ice-pwd` is a credential), TURN passwords, composer
  text. `SignallingPayload` (SDP, candidates) and `IceCredential` (TURN
  username and password) are unloggable wrappers in FabricVoIP under backbone
  7.3 rules, added to `scripts/check-unloggable.sh` (6.4).
- Signposts used (backbone 7.5): `launch.firstFrame`, `ui.apply`,
  `timeline.window`, `timeline.layout`, `media.decode`, `net.request`,
  `net.transfer`; requested additions: `ui.roomSwitch`, `ui.keystroke`,
  `media.fetch`, `call.setup`, `richtext.parse`, and events `net.breakerOpened`,
  `ui.mainThreadStall` (6.4).
- Export Logs… (Help menu, and Settings → Advanced): a SwiftUI sheet states
  what is included and that private values are redacted; `NSSavePanel`; PN's
  exporter writes the file off-main from `OSLogStore.local()`, kept to the
  bundle's own processes, which includes earlier and crashed instances of the
  app and the agent for admin users, and
  falls back to the running processes' stores with a note otherwise (backbone
  7.6). ES tests: `exportLogsAfterAppCrashContainsCrashedInstanceEntries`
  (system suite: the app host logs a marker, is killed with SIGKILL, relaunches
  and exports; the marker must be in the file) and the audit run below.
- The secrets audit (BB-A17) can fail because it runs from an audit
  bundle whose `OSLogPreferences` persist debug entries and private values, and
  a canary logged at `debug` with `.private` must be found. ES adds to the run:
  distinctive access and refresh tokens through login, refresh and OAuth code
  exchange; a TURN password and an SDP `ice-pwd` through a call with aiortc;
  attachment keys through an encrypted image send; a marker body through the
  composer. None may appear in any entry, in the exported file, or in the text
  of any error banner rendered by the UI tests.

### 1.12 App bundle assembly

PN's `scripts/bundle.sh` (10-process-and-notifications 1.2) sources ES's
`scripts/bundle-app.sh` for the app-side steps marked ES below (6.1 O2). There
is one bundle and one executable; the agent is a launchd job that starts the
same executable in the headless role (EI K12), so there is no nested agent
bundle, no second `Info.plist`, no second signature and no second notification
permission.

1. ES: `scripts/fetch-webrtc.sh` (no-op when present).
2. `swift build -c <config> --product Fabric --cache-path .tools/swiftpm-cache`
   (one product; the agent role has no product of its own).
3. ES (app keys) and PN (launch-agent keys, build ID): render the one `Info.plist` (no
   `LSUIElement`) from `Packaging/Identity.plist` (bundle ID, display name,
   version) and the app template with `plutil -replace`, render the launch-agent plist from `Packaging/agent.plist.template`
   (backbone 1.4.1), then `plutil -lint` both.
4. ES: icon from the Icon Composer document `Packaging/AppIcon.icon`
   (DESIGN.md owner decision 14), compiled with Xcode's `xcrun actool
   AppIcon.icon --compile Contents/Resources --platform macosx
   --minimum-deployment-target <Package.swift's macOS version> --app-icon
   AppIcon --standalone-icon-behavior all --output-partial-info-plist ...`
   into `Contents/Resources/Assets.car` (the `AppIcon` image stacks of the
   default, dark and tinted appearances, which macOS 27 draws with its own
   rim and highlights) and the static `Contents/Resources/AppIcon.icns` with
   every size from 16 to 1024 pixels, the fallback for anything that reads
   only `CFBundleIconFile`; `CFBundleIconName` and `CFBundleIconFile` are
   both `AppIcon`, taken from actool's partial `Info.plist` (E15,
   CR-W14-32). An actool error or warning fails the step. The same icon
   labels the app, its notifications and its Login Items entry. The same
   actool run also compiles `Packaging/Assets.xcassets` (`AccentColor`, the
   four `accent` values of DESIGN.md 2.6.7, with `--accent-color
   AccentColor`, so `Info.plist` gains `NSAccentColorName`) and FabricUI's
   `Sources/FabricUI/Design/Symbols.xcassets` (2.8's custom symbols) into the
   same `Assets.car`; the step fails when the catalogue lacks the accent or a
   custom symbol. SwiftPM's resource bundle `Fabric_FabricUI.bundle` is not
   copied: FabricUI's `SymbolCatalogue` finds the symbols in the main bundle
   of the app and in that resource bundle only beside a runner in the build
   products folder, and answers nil, never a trap, when neither holds them
   (CR-W14-55).
5. Layout (backbone 1.4, PN 1.2.1): `Contents/MacOS/Fabric`,
   `Contents/Frameworks/WebRTC.framework` (ES, from the build products),
   `Contents/Resources/Assets.car` and `Contents/Resources/AppIcon.icns`,
   `Contents/Resources/<lang>.lproj/Localizable.strings` (ES, 1.8.13),
   `Contents/Resources/Sounds/fabric-ring.caf` (PN),
   `Contents/Library/LaunchAgents/<bundle id>.agent.plist` (PN: `BundleProgram`
   `Contents/MacOS/Fabric`, `ProgramArguments` as the literal array of the
   template `Packaging/agent.plist.template`, backbone 1.4.1, PN 1.2.1). There
   is no `Contents/Library/LoginItems` and no nested bundle. `bundle.sh` fails
   unless the rendered array equals the template's (backbone 1.4.1), and backbone
   BB-A32 `roleDispatchSelectsOnlyByTheCanonicalArgument` runs the parser on the
   template's `ProgramArguments`: they yield the agent role, every malformed
   role argument is refused (`EX_USAGE` at launch), and none yields the app
   role (attacks R3-NOTIFICATIONS-02, R3-INTEGRITY-05).
6. ES: verify linkage: `otool -L Contents/MacOS/Fabric` lists
   `@rpath/WebRTC.framework/...` and `otool -l` lists the
   `@executable_path/../Frameworks` rpath (WebRTC is listed for the one
   executable; there is no "the agent links no WebRTC" check, which PN's
   platform test PN-P7 replaces by BB-A28's class and thread censuses of the
   headless role, with its footprint and dirty memory as report figures, 1.1;
   docs/TESTING.md rule 3; BB CR-W13-94, CR-W13-136);
   the role dispatcher
   check (lint L15) and the agent-role closure check (backbone G3) have already
   run in the build.
7. Sign inside out: `WebRTC.framework`, then the app (`codesign --force --sign
   <sha1 from Identity.plist> --identifier <bundle id> --timestamp=none`), the app with `--options runtime
   --entitlements Packaging/Fabric.entitlements` (backbone 1.4, CR-W12-88). The
   identity is the owner's Apple Development certificate (Personal Team,
   issued through Xcode, private key in the login keychain), named by its SHA-1
   in `Packaging/Identity.plist` and checked against `security find-identity
   -v -p codesigning` (PN 1.2.2); the first signing may ask once
   for permission to use the private key, which the owner allows with "Always
   Allow". Ad-hoc signing (`--sign -`) is accepted only with `--test-bundle`,
   for unit-test bundles that use `EphemeralSecretStore`; a self-signed
   identity is refused (it breaks notifications and Keychain writes, EI K10).
8. ES: check `codesign --verify --deep --strict`; `codesign -dr -` must contain
   `identifier "<bundle id>"` and `anchor apple generic` and no `cdhash`
   (the stable designated requirement every Keychain ACL and the notification
   permission depend on, EI K11), otherwise the script fails; an identity-signed
   app carries the `runtime` flag and exactly the entitlements of
   `Packaging/Fabric.entitlements` (plus `get-task-allow` for a `gui`-suite
   bundle built `--debuggable` for BB-A28, the only bundle that may carry it),
   and an ad-hoc unit-test bundle's app carries no `runtime` flag (CR-W12-88);
   the production
   `Info.plist` contains no `OSLogPreferences`; `--audit` builds a separate
   `build/FabricAudit.app` with `OSLogPreferences` (debug and private data
   persisted) for the secrets audit only. The audit bundle has its own bundle
   identifier, so it never shares the real app's permission or Keychain items.

#### 1.12.1 WebRTC as a plug-in (contingency, not built)

If the figures PN-P7 reports (`AgentBundleGuiReportTests/headlessRoleFootprintReport`;
wave-0 check W0-11, and ES-S6 of 4.3) ever show the mapped-but-unused WebRTC and
UI frameworks costing the agent role more than 3 MB of dirty memory, FabricCallMedia
and WebRTC move out of the executable into `Contents/PlugIns/FabricCallMedia.bundle`,
a loadable bundle whose principal class conforms to an `@objc` engine-factory
protocol declared in FabricVoIP (Objective-C protocols are matched by name
across images, so the cast from `Bundle.principalClass` needs no `unsafe`); the
UI role loads it with `Bundle.load()` at the first call. Until a measurement
requires it, the linked form stays, because it is simpler and keeps the engine
statically typed.

App `Info.plist` keys:

| Key | Value | Why |
|-----|-------|-----|
| `CFBundleIdentifier`, `CFBundleName`, `CFBundleExecutable`, `CFBundleShortVersionString`, `CFBundleVersion`, `CFBundleIconFile`, `CFBundleIconName` | from `Identity.plist` | identity, logging subsystem (backbone 7.1) |
| `LSMinimumSystemVersion` | `26.0` | matches `platforms: [.macOS(.v26)]` (DESKTOP-11) |
| `NSPrincipalClass` | `NSApplication` | AppKit reads it only when it starts the app itself; Fabric's `main` names `FabricApplication.shared` first, so the shared application is Fabric's subclass (`AppRole.run()` above) |
| `LSUIElement` | absent (a gui test copy: true, `app_mark_suite_accessory`) | the UI role is a regular application; the agent role selects its role before anything else and never creates `NSApplication`, so LaunchServices does not know it and it never shows a Dock tile, menu bar or switcher entry (PN 1.2.4, row A14). A gui test copy declares it so that its launch never brings it forward (LaunchServices decides that at check-in, before `AppRole.run()`; beside another test copy in front, every launch took the front, row D12 2026-11-23); it becomes a regular application in `InstanceGate` as the real app does |
| `FabricBuildID` | 32 hex digits per assembly (PN 1.2.2) | the registration stamp; one value, because there is one bundle |
| `NSHighResolutionCapable` | true | |
| `NSSupportsAutomaticTermination`, `NSSupportsSuddenTermination` | false | the app owns sync while running; quitting yields ownership through `applicationShouldTerminate` (backbone 3.3) |
| `CFBundleURLTypes` | `matrix`, and the bundle identifier as OAuth and SSO callback scheme | external links (1.8.2); a backstop route for callbacks (1.4.6) |
| `NSServices` | one Service, "Open in" and the display name, taking plain text and URLs (`openLinkService`) | a selected link opened in Fabric from any app, and text or a link dropped on the Dock icon; read only when invoked; test copies carry none |
| `NSMicrophoneUsageDescription`, `NSCameraUsageDescription` | localised purpose strings | required before AVFoundation capture |
| `NSAppTransportSecurity` | `NSAllowsLocalNetworking = true` | `insecureLocal` homeservers only (1.2.4) |
| `LSApplicationCategoryType` | `public.app-category.social-networking` | |
| `CFBundleDevelopmentRegion`, `CFBundleLocalizations` | `en` plus shipped locales | localisation (1.8.13) |

### 1.13 Test infrastructure

The task assigns the harness to ES and 20-data-core also designs it; this
section uses DC's type names (`TuwunelInstance`, `NioPeer`, `FaultProxy`,
`ProxyProfile`) so one implementation serves both (6.1 O1). The backbone's
per-owner folders stay, so each subsystem adds its own peer commands and
suites.

#### 1.13.1 tuwunel harness

```swift
/// A running tuwunel process (FabricTestHarness; imports nothing above FabricCore).
package actor TuwunelInstance {
    /// Base URL, `http://127.0.0.1:<port>`.
    package nonisolated let baseURL: URL
    /// Server name of the instance.
    package nonisolated let serverName: String
    /// Starts an instance of the variant; waits until it answers `/versions`.
    package static func start(_ variant: InstanceVariant) async throws(HarnessFailure) -> TuwunelInstance
    /// Registers a user by raw two-step UIA with the instance's registration token (never through FabricAPI).
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount
    /// The operator account the template registered first (the admin of an admin-room variant).
    package func admin() async throws(HarnessFailure) -> TestAccount
    /// Raw admin request as the admin user.
    package func adminRequest(_ request: RawAdminRequest) async throws(HarnessFailure) -> RawJSONResponse
    /// Last lines of the server log, attached to failing tests.
    package func logTail(lines: Int) -> String
    /// SIGTERM, then SIGKILL after 5 s; returns once the server is gone, also when the task is cancelled;
    /// deletes the instance directory unless the test failed.
    package func stop() async
}

/// One tuwunel per `ServerConfiguration` per test process, started on first use (single flight), never stopped.
package actor ServerFarm {
    package static let shared: ServerFarm
    /// A new tenant on the configuration's server; `HarnessFailure.unshareable` for an exclusive configuration.
    package func tenant(_ configuration: ServerConfiguration = .standard, test: String = #function, file: String = #fileID)
        async throws(HarnessFailure) -> TestTenant
    /// How many times a server of `configuration` was launched (1 once it runs).
    package func launches(of configuration: ServerConfiguration) -> Int
}

/// One test's share of a farm server.
package actor TestTenant {
    package nonisolated var serverURL: URL { get }
    package nonisolated let naming: TenantNaming             // tag `<8 hex of FNV-1a(test ID)><ordinal>`
    package func registerUser(prefix: String) async throws(HarnessFailure) -> TestAccount   // `<prefix>-<tag>-<n>`
    package nonisolated func name(_ base: String) -> String  // `<base>-<tag>`
    package func request(_ request: RawAdminRequest, as account: TestAccount?) async throws(HarnessFailure) -> RawJSONResponse
    package func claim(_ room: RoomId)                        // also `claim(_ user: UserId)` for a guest
    package nonisolated func operatorAccount() throws(HarnessFailure) -> TestAccount
    package func operatorCommand(_ command: OperatorCommand) async throws(HarnessFailure)  // own users and rooms only
    package var requestsSent: Int { get }                     // 0 until the first registration
    package nonisolated func logTail(lines: Int) -> String
}
```

`InstanceVariant` is the run folder (`suite`) plus a `ServerConfiguration`, which holds every other field and is
`Hashable`; the variant forwards each field, so `InstanceVariant(guests: .allowed)` reads as before (CR-W13-56).

The harness opens a fresh connection for each write and admits up to 16 direct writes at a time per origin across all
client shapes. A shared farm can have hundreds of tenants, so a per-session limit alone can overrun the listener's
accept queue. A fault proxy applies its own sixteen-write limit per upstream origin, shared by its listeners. A write
takes a slot only during its upstream exchange, so a fault can hold its reply while other writes go through. Reads
keep their own sessions and long polls do not occupy write slots.

Base configuration (`<run folder>/<suite>/<n>/tuwunel.toml`; the run folder is `FABRIC_RUN_DIR`, under
`scripts/test.sh` `.tools/run/<run-id>`, and otherwise `harness/` in the test process's scratch folder, BB
CR-W0-11):

```toml
[global]
server_name = "fabric.test"
database_path = "{dir}/db"
address = ["127.0.0.1"]
port = {port}                       # 0 in ephemeral mode
allow_registration = true
registration_token = "{random}"
allow_federation = false
allow_encryption = true
allow_legacy_media = false          # every media test proves authenticated media (C92)
create_admin_room = {true|false}    # per template (admin status needs the admin room)
grant_admin_to_first_user = true
admin_room_notices = false
startup_netburst = false
media_startup_check = false
rocksdb_direct_io = false
client_sync_timeout_min = 0         # tuwunel clamps timeout=0 up to 5000 ms by default
argon2_m_cost = 8                   # cheap password hashing for tests
argon2_t_cost = 1
db_pool_workers = 4                 # about 36 threads instead of about 1,000
db_pool_max_workers = 8
rocksdb_parallelism_threads = 2
trusted_servers = []
log = "warn,tuwunel_router::serve=info"
log_colors = false
oidc_rc_per_second = 0              # the per-IP OAuth throttle off: every tenant comes from 127.0.0.1
oidc_rc_burst_count = 0
rendezvous_rc_per_second = 1000000  # out of reach for the tenants of one process
rendezvous_rc_burst_count = 1000000
presence_idle_timeout_s = 31536000  # presence and typing never change on their own within a process
presence_offline_timeout_s = 31536000
typing_client_timeout_min_s = 31536000
typing_client_timeout_max_s = 31536000
login_token_ttl = 31536000000       # milliseconds; login and OpenID tokens outlive any process
openid_token_ttl = 31536000
refresh_token_reuse_grace = 86400   # written explicitly (never tuwunel's 15 s); a token policy writes its own
```

These keys make one server safe to share (CR-W13-56): no tenant gets a 429 another tenant's traffic caused, and no
outcome depends on how long a run took. `media_rc_create_*` is per user and stays at tuwunel's default; the
`createRateLimited` variant that tightens it is exclusive.

| Variant field | Keys added | Used by |
|---------------|-----------|---------|
| `listening: .ephemeral` (default) | `port = 0`; the port is parsed from the line `Listening on ["tcp:127.0.0.1:PORT"]` only (the config dump also contains `127.0.0.1:0`) | everything else |
| `listening: .reserved` | Network.framework binds port 0, closes it, passes the port; up to 3 retries on a bind error in the log | variants that must know their URL before start (OAuth) |
| `oauth: .native` | `oidc_native_auth = true`, `[global.well_known] client = "{baseURL}"` (required by tuwunel's OAuth server) | OAuth suites |
| `sso: .upstream(server)` | `[[global.identity_provider]]` pointing at a second instance with `oidc_native_auth`: before start the harness registers the broker as a native public client of the upstream (RFC 7591, redirect `http://127.0.0.1/_fabric/sso/callback`, port-free per RFC 8252 7.3) and opens a listener of the shared proxy host as callback relay; `client_id` is the registered ID, `callback_url` the relay's `/_fabric/sso/callback`, which a `forward` rule routes to the broker's `/login/sso/callback/{client_id}` once it runs (tuwunel derives the client ID from a hash of the registration, so no callback URL can name its own client). `brand = "appleoidc"`, `name = "tuwunel"`: tuwunel 1.9.3's userinfo answers only tokens of devices an upstream provider authenticated, never a native account's, and for that brand the broker reads the identity from the signed ID token | legacy SSO (`LegacySSOIntegrationTests`) |
| `tokens: .shortLived(access:, refresh:, grace:)` | `access_token_ttl`, `refresh_token_ttl` (an expired refresh token yields `soft_logout: true`), `refresh_token_reuse_grace` (0 for the strict variant), `refresh_token_hard_logout` | refresh and soft-logout suites (E12) |
| `turn: .configured(ttl:)` | `turn_uris` (one valid, one `stun:host:3478?transport=udp`), `turn_secret`, `turn_ttl` | TURN suite (E11, V8) |
| `media: .uploadLimit(bytes)` | `max_request_size` | C91 size check |
| `media: .createRateLimited` | `media_rc_create_per_second = 1`, `media_rc_create_burst_count = 1` | real 429 with retry delay (E11) |
| `media: .legacyReadsAllowed` | `allow_legacy_media = true` in place of the base `false` | the token-less legacy reads: `GuestServerInteropTests/tuwunelServesTheLegacyTokenlessDownloadAndAcceptsAGuestsRedactionThroughSend` (tuwunel serves a member's upload through the legacy download without a token, the read a guest on a server advertising less than v1.12 uses, 1.2.7) and `ProviderPictureIntegrationTests` (identity provider pictures fetched without a token); the guest's history-bundle download itself runs in process on `MemoryHomeserver` (`GuestHistoryBundleTests`) |
| `previews: .localFixtures` | `ip_range_denylist = []`, `url_preview_domain_explicit_allowlist = ["127.0.0.1"]` | URL preview suite |
| `bundling: .editsAndReferences` | `bundle_edit_relations`, `bundle_reference_relations` | relations (DC) |
| `guests: .allowed` | `allow_guest_registration = true` | guest sign-in (`guestSignInBehavesAgainstTuwunel`) and the guest suites of PLAN W12.4 (EI 1.36) |
| `guests: .allowedWithOperator` | `allow_guest_registration = true`, `create_admin_room = true`, `grant_admin_to_first_user = true`; the operator is the account every template registers first (it is the server's administrator, `admin()`, `TestTenant.operatorAccount()`), and its token goes to the fault proxy | the in-place upgrade through the proxy's `upgrade_emulation` (1.13.3, 4.2); the room that stops allowing guests, whose compliant leave the operator writes with tuwunel's admin command `users force-leave-room` (EI T6) |
| `tokenlessReads: .allowed` | `allow_public_room_directory_without_auth = true` (tuwunel refuses a token-less `GET /publicRooms` by default, EI T6) | the guest suites that join from the directory list (none since run-17 I-GUEST: the offered actions run in process, `GuestOfferedActionsTests`) |
| `tokenlessReads: .profilesNeedAToken` | `require_auth_for_profile_requests = true` | the token-less profile refusal `GuestServerInteropTests/tuwunelThatNeedsATokenForProfilesRefusesATokenlessProfileRead` reads in plain HTTP, a real refusal; its directory case (`tuwunelRefusesATokenlessPublicRoomsReadThatAGuestsTokenGets`) runs on the default (`tokenlessReads: .serverDefaults`), which refuses the directory |
| `appservice: .registered(registration)` | `appservice_dir = "<instance>/appservices"`; the launcher writes the registration YAML there (`id`, `url` of a `FixtureHTTP` started before the instance, `as_token`, `hs_token`, `sender_localpart`, `protocols`, empty alias and room namespaces, and a user namespace that is empty unless the registration shares one: `users: .shared(regex:)` writes one non-exclusive entry), which tuwunel loads at startup as an operator-installed bridge | `third_party_lookup.yaml` (`thirdPartyLookupBehavesAgainstTuwunel`); the relations interop variant's service acts as the room's users with `user_id` and `ts` (`RelationsInteropTests`, `AppserviceRegistrationTests`) |
| `seeded(.largeAccount)` | none; the template database is built once per machine by `Tests/Peers/seed/seed_large_account.py` (raw client API with the server's registration token: 300 users, 3,000 rooms, 200 encrypted rooms of 300 members, 2,780 small rooms of the account and two others, 20 direct rooms of the account and the counterpart (private chats marked direct, so a call there rings; the other rooms are public so members join without invites), a recent message per room; its manifest lists users, tokens and rooms) and cached as `.tools/templates/large-account-<seed script SHA-256>/` (`db/`, `manifest.json`), then cloned per run like every template (`LargeAccount.prepare`, `Sources/FabricTestHarness/Seeded/`); ES-B19's 48 h backlog is sent by the scenario: nio's encrypted share (100 encrypted rooms, 1,400 messages through `ext_soak_send`) and the small rooms' members over the raw API (1,400 rooms, 18,600 messages), BB CR-W13-3 | ES-B18, ES-B19 (1.10) |
| `seeded(.paginationHistory)` (`PaginationHistory`) | none; the database is built once per machine by `Tests/Peers/seed/seed_pagination_history.py` (raw client API with the server's registration token: Alice, Bob and Carol; four rooms Alice creates one after another, each with its name in its creation content so no two creations share a room version 12 ID: Bob's 80 messages, the C23 room of 100 rounds of superseded state (400 state events) and its live end, Bob's 51 threads under one later message, and Bob's 10 messages with his 10 replies), cached by `SeedCache` as `.tools/templates/pagination-history-<SHA-256 of the script>/` with the manifest of every user's token and every event ID. One server per test process starts from a clone on first use (single flight, no `HarnessPool` slot, ended by its lifeline at process exit) and every contract test shares it as the same Alice, which is sound because they only read; each test keeps its own store and proxy listener (`ScenarioServer.seeded`, `NetFixture.with(seeded:as:)`), CR-W13-114 | `PaginationContractTests`: C23 back-pagination to the room's start, `/context` centring and folding, the `/threads` page of 50 and its `next_batch`, `/event` for known and unknown IDs |

Lifecycle: `HarnessPool` caps concurrent exclusive instances (`TuwunelInstance.start`) at
`HarnessPool.exclusiveCapacity` (4, a constant of the harness: no runner variable sizes it and no test reserves slots,
CR-W13-86); farm servers take no slot. `untilWaiting(atLeast:)` returns once that many callers wait for a slot, so the
cap's own test races it against an `acquire()` returning instead of polling the count (CR-W13-149). Per (server name, admin room) a template database is created once
per machine and tuwunel binary and each server starts from an APFS clone (`clonefile(2)`, one call
for the whole folder, no process spawned; CR-W13-22). Templates live in the machine's cache
(`HarnessEnvironment.cacheDirectory`: `.tools/cache`, or `FABRIC_CACHE_DIR`) as
`server-templates/<key>-<digest>/`, the digest naming the tuwunel binary (device, inode, size and modification
time) and the template's recipe (the building server's configuration, the operator's credentials, the manifest's
fields), so a new binary or recipe builds new templates and no run pays a build another run already paid
(CR-W13-67). The template server registers the operator account first
(`@operator:<server>`), so it is the admin and, with the admin room, a member of it, and no test's user is ever a
server's first user; after its stop the builder starts and stops it once more, which flushes what tuwunel's stop left
in RocksDB's write-ahead log into tables, so a clone does not replay that log at every start (CR-W13-67); its credentials go to `operator.json` in the template's folder, written last and atomically, so
the manifest marks a finished template. `TemplateStore` lets one caller per key build in a process and holds an
exclusive `flock` on `server-templates/<key>-<digest>.lock` while it checks and builds, so every process on the
machine builds a template once; a folder without a manifest (a killed builder's) is removed and built again, and a
finished one is never written again. `admin()` and `TestTenant.operatorAccount()`
return the manifest's account; a prebuilt database names none (CR-W13-56). The operator is the only account a test holds
that is an administrator and a member of the admin room, so a test of what needs an administrator (the `admin.yaml` lock, suspend and
whois, `AccountOperationHarness.with(owner: .serverOperator)`) acts as the operator, and a test that reads what
tuwunel posts to the admin room (the reports of `report_content.yaml`) reads it as the operator (`adminRoomID()`);
no test's own user is an administrator.

Shared servers (`ServerFarm`, CR-W13-56). A test that needs tuwunel only to answer gets a tenant:
`ServerFarm.shared.tenant(configuration)` starts the configuration's server on first use from its template in
`<run>/farm/<n>`, in a task of the farm, and every caller arriving meanwhile awaits that one start; a failed start
is forgotten, so the next caller starts it again. The server runs until the test process exits (its lifeline ends
it), so there is no stop and no slot. A tenant sends nothing until it registers: what a test pays for its server is
its registrations (two requests each). Isolation rests on the spec's delivery rules: a user sees only its own rooms,
account data, devices and to-device messages, so tenants with their own users and rooms never see each other in a
sync, a timeline, state or a key query. Global surfaces (aliases, the public room directory, user directory
searches, appservice namespaces, server-wide admin listings) are separated by `tenant.name(_:)`, and tests assert on
their own entries only, never on totals or stream token values. Operator commands are typed (`OperatorCommand`) and
refused with `HarnessFailure.outsideTenant` when they name a user or room the tenant neither registered nor claimed.
Two configurations are exclusive and refused with `HarnessFailure.unshareable` (`ServerConfiguration.sharing`): the
real media rate limit (`media: .createRateLimited`, a bucket other uploads would drain) and a prebuilt database (its
accounts are fixed). Tests that stop, damage or reconfigure a server keep `TuwunelInstance.start`.

Long-poll probe (one-off, 2026-10-29, tuwunel 1.9.3, the base configuration above; not a test): tenant A held an
idle `/sync?since=<current>&timeout=4000` in plain HTTP while tenant B, sharing no room with A, did one of: send a
message in its own room, create a private room, create a public room with an alias, set presence, start typing, send
a read receipt, write global account data, send to-device to another of its users, upload one-time keys, change its
display name, register a user; plus a control with no action. In 24 polls (each case twice) tuwunel answered A only
at its timeout (4.0 s) with nothing for A and `next_batch == since`. With B's write made before A's poll (A's
`since` behind the stream, 12 more polls) A was again answered only at the timeout, with nothing for A, and
`next_batch` moved to the current stream position. So another tenant's activity does not end a tenant's long poll
early on this server; it can change the token a timed-out poll returns, which tests never assert. Request-count
tests still run with the listener's `virtualLongPoll` on by default (F-PROXY-TIMERS), so no count depends on
tuwunel's wake rules (1.13.3). Every process
the harness starts is tied to the test process by a lifeline: the write end of
its standard-input pipe, which only the test process holds (close-on-exec, so
no other child inherits it), so the kernel closes it however the test process
ends. A peer reads its commands from that pipe and exits at end of file; every
other process (tuwunel, a crash-test host) runs under the lifeline wrapper

```sh
/bin/sh -c 'exec 3<&0 </dev/null
  { cat <&3; kill -CONT $$; kill -TERM $$ || exit 0
    # poll kill -0 $$ every 100 ms, LifelineGrace.polls times (50: 5 s)
    kill -KILL $$; } >/dev/null &
  exec "$BIN" "$@" 3<&-'
```

which replaces itself with the program, so the pid, the signals a test sends and
the exit are the program's own. Its background reader of the lifeline sends
SIGTERM, not SIGINT: a non-interactive shell starts its background jobs with
SIGINT ignored, and a program keeps it ignored until it installs its own
handler, so a lifeline that closed while tuwunel was starting went unheard and
the server ran on for good. SIGKILL follows after the spec's grace
(`ProcessSpec.lifelineGrace`: `.standard`, 5 s, for every server and tool;
`.immediate`, no wait, only for the self-test of the escalation) for a program
that ignores SIGTERM or hangs while shutting down; the write end is also closed
when the program exits, which ends the reader at once. Stopping a server
(`stop`, and a start that fails or is cancelled while the server starts) closes
the lifeline and awaits the exit, whatever the task's cancellation, before the
slot goes back to the pool, so a server never outlives its slot; the wrapper's
SIGKILL makes that exit certain, so the wait has no deadline. A start reports
its steps to a `StartPhaseObserver` (slot taken, database cloned, launched,
listening, answered, and slot returned after a failed start) and ends a
cancelled start at the next step with `HarnessFailure.cancelled`, never handing
out an instance; a configuration tuwunel refuses (a request limit below 10 MiB)
is refused before any slot is taken. The lifeline self-tests stop a start at
each step through the observer, on a stand-in server and a pool of their own,
and close the lifeline of a process in each state they reach as an event: a
wrapper held before its `exec` (`ProcessSpec.execGate`: the wrapper prints
`ExecGate.announcement` and blocks reading a named pipe nobody writes, so the
program never runs), a program blocked before it installs its handlers, a
stopped program, a peer at its input's end (CR-W13-67). Python
counterparts run with `TMPDIR` set to their run folder, so a killed one leaves
its scratch files (nio's stores) there and nowhere else, and with
`PYTHONPYCACHEPREFIX` set to the machine cache's `pycache`, so every run's
interpreters share one bytecode cache (aiohttp and the proxy compile once per
machine, not once per run) and none writes `__pycache__` into the repository
(CR-W13-61, CR-W13-67).

Process I/O is event-driven and has no deadline (CR-W13-22). A process's
output arrives in its `LineBuffer` as lines the moment it is written: a pipe's
readability handler for `ProcessOutput.lines`, and for `ProcessOutput.watchedLog`
(tuwunel) a file-system event source on the log file the program keeps
writing, read once more at the exit. Waits register a watcher and resume on the
line (`firstLine(from:where:)`, the `lines` stream), at the end of the stream,
or when their task is cancelled (`HarnessFailure.cancelled`); a wait from an
index the output has not reached yet skips every line below it, the ones still
to come included; `exited()`
resumes on the kernel's exit report whatever the task's cancellation (a
cleanup whose exit is certain), `waitForExit()` also ends on cancellation (a
test step that expects an exit). Stopping a peer lets a frozen one run, closes
its input and awaits its exit; peers whose shutdowns wait for each other (an
agent host standing by on `app.lock` quits only once the app host has) are
stopped together, every input closed before any exit is awaited
(`JSONLinePeer.stop(together:)`, which `SystemScenario` uses for its hosts),
so launch order cannot deadlock a teardown; a fault proxy listener is closed
with a command that cancels every request it still handles, and the proxy
process, shared by the test process, exits by itself at the end of its input
after cancelling what its listeners hold (1.13.3; CR-W13-60), so neither waits
for a shutdown grace nor needs a kill. Readiness is tuwunel's listening line or
its exit, whichever comes first (the exit fails the start with its status and
log tail), then exactly one `GET /_matrix/client/versions`, which must answer
200; there is no polling and no retry, since the socket listens once the line
is logged. `ProcessController.stop` and `resume` await the kernel's stop and
continue reports (`waitid` with `WNOWAIT` on a thread of its own, so nothing is
reaped), `ProcessStatus` reads the process table with `proc_pidinfo`, and the
lifeline's real-kill test watches the dead child's processes with
`ProcessExitWatch` (`kqueue` `NOTE_EXIT`); that test's child starts a stand-in
server through `TuwunelLauncher` and two scripted peers through `PythonPeer`,
the harness's own launch paths, so it runs well under a second, while
tuwunel's own end at a closed lifeline is the launch-time lifeline test's. It
is the lifeline's only real kill (lint L25, tag `harness:`). The lifeline
self-tests count what a wrapper started only once its reader has forked `cat`:
`ProcessForkWatch` registers a `kqueue` `NOTE_FORK` on the reader, then lists
its children (`proc_listchildpids`), so a fork before the registration shows
in the list and one after it wakes the wait. A command to a
peer whose input refuses the write (it died, or its input was closed) fails
with the peer's exit, awaited, never with the failed write, so a kill and the
next command fail the same way in either order. These calls live in the BB 1.6
island `KernelCallsIsland.swift`. Short tools (`check_spec.py`, `shasum`) run
through the asynchronous `CommandRunner`, which holds no thread while they run;
only `DiskImage` and `OpenVolumeFiles`, called where nothing can be awaited (an
exit hook, initialisers), spawn `diskutil`, `hdiutil` and `lsof` synchronously
(`BlockingCommand`). A hang is caught by the runner's no-progress watchdog
(1.13.6 step 4c), which names what the wait was for: every harness wait
without a deadline (a peer's answer or event, tuwunel's listening line, a
process's exit) is held in the pending-wait registry `PendingWaits` against the
test whose task began it (the `.scratchDirectory` trait names the case by its
event-stream ID through `RunningTest`) and journalled to the file the runner
names in `FABRIC_PENDING_WAITS` (CR-W13-62). No new test has a `.timeLimit`
(lint L21); the ones left are migration debt in `scripts/debt/L21.txt`, which
their packages remove. No test reserves server slots ahead of its limit any
more (`ReservedServerSlots`, `SlotReservation`, `HarnessPool.withEverySlot`
and `FABRIC_MAX_SERVERS` are gone, CR-W13-86): the integration scenario
fixtures run on tenants of the farm's servers (`ScenarioServer`, below), so a
test's server costs its registrations and never a wait for another test's
server. No scenario waits for another test either: the integration suite's
engine gate is gone (`EngineTestGate`, the `.engineGate(mode)` trait and
`EngineGateFailure`, CR-W13-111). Crash tests arm their points only for
the tasks of their own scope (`CrashPoints.withRules`, DC 20.3), so no other
test's engine reaches them, and every sync-engine scenario (`EngineFixture`
with its ledger and media variants, `RuntimeScenario`) runs beside every other
test of the process.

Integration scenarios on tenants (`ScenarioServer`, CR-W13-86). Every scenario
fixture of the integration suite but the guest suites' `GuestScenario`
(`NetFixture` and the fixtures built on it, `RuntimeScenario`,
`SessionFixture`, `E2EEScenario`, `EncryptionScenario`, `VerificationScenario`,
`IdentityScenario`, `GateScenario`, `AccountOperationHarness`, `LogoutScenario`,
`BackupScenario`, `HistoryScenario`, `DirectoryScenario`, `AppSurfaceScenario`,
`LoginEnvironment`, the endpoint-behaviour and server-search tests) asks
`ScenarioServer.open(configuration, use:)` for its server: a `TestTenant` of
the farm's server of the configuration, or a server of its own for a
configuration no tenant may share and for `ServerUse.own(reason:)`: Fabric
signed in as the operator (whose one device every tenant would share), an
appservice registration of the test's own, a browser on tuwunel's native OAuth
form (tuwunel 1.9.3 answers `POST /_tuwunel/oidc/native` 429 when a few
sign-ins from one address come together, whatever `oidc_rc_*` says, and every
tenant signs in from 127.0.0.1), and an outsider's reads of a world-readable
room (tuwunel 1.9.3 leaves the newest events out of room `initialSync` and
`/events` while other tenants write; both seen 2026-11-03 in repeated runs).
Fabric reaches the server through the scenario's own listener (`tenant.proxy`,
virtual long polls); peers and raw requests go to the server's own address.
At its end the scenario reads the listener's `foreign_token` counter and fails
with `ScenarioServerFailure.foreignTokens(n)` when its body passed but a request
carried another tenant's token. Users and global names come from the tenant
(`registerUser` localparts, `ScenarioServer.name(_:)`): the alias,
public-room-directory, user-directory and admin-room tests search for and
assert on their tenant's own names only. The coordinators, custodians and
runtime environments of `NetFixture`, `RuntimeScenario`, `SessionFixture`,
`E2EEScenario`, `LogoutScenario` (its journal too), `AccountOperationHarness`
and `EngineOperationRunner` (their intent engines, importer and stores too) and
`LoginEnvironment` (its sign-in executor and estimate too), and the E2EE core's
intent engine, run on a `TestTimeSource` the test advances (the encryption, identity, gate, backup, history and send
fixtures keep the clocks their own packages convert); the coordinator follows
network observations through a `NetworkFeed`, whose `apply` returns once the
follow loop asked for its next observation (the loop asks only after applying
the last). A token's expiry is the listener's (`SessionFixture.expire`,
`FaultProxy.expireAccessToken`), never a lifetime waited for, and its rejection
reaching the coordinator is an event (`SessionFixture.rejections` counts each
`tokenRejected` the coordinator reports, CR-W13-150). An intent those harnesses
drive is followed with `CommitWait.until(feed:idle:)`, which fails at once when
the work on the test clocks went idle without it. A wait of these
fixtures with no event of its own is a pending wait with no deadline
(`NamedWait.until`, `PendingWaits`).

Footprint figures of in-process workloads, which only report suites record
(docs/TESTING.md rule 3; `MediaTransferReportTests`,
`ProcessFootprintReportTests`), read the test process's own `phys_footprint`
and lifetime maximum in-process (`ProcessFootprint`, `proc_pid_rusage` on its
own pid, BB 1.6), never with a tool that inspects the process from outside.
`ProcessFootprint.read()` hands its kernel call to
`ProcessFootprintHighWater.fold(kernel:)`, whose plausibility check and fold
`ProcessFootprintHighWaterTests` checks on literal kernel figures in a fresh
mark. The real reading around a peak the process gave back (anonymous pages
mapped, written and unmapped by `TransientPages`) is a report:
`ProcessFootprintReportTests` records the lifetime maximum before and after the
release and the current footprint after it as figures, and fails only on what
its exit-test child does functionally (every reading passes the plausibility
check, the process's mark holds the maximum the last reading answered, the
mapping was written), never on a figure (CR-W0-16, CR-W13-151).

#### 1.13.2 Peers over JSON lines

One protocol for every peer process (stdin requests, stdout responses and
events, stderr logs), events buffered from launch so no test misses an early
one. `JSONLinePeer` parses each line as it arrives and resumes the command
waiting for that id or the event waiter for that name; nothing is polled and no
wait has a deadline. When the peer's output ends, every waiter fails with
`HarnessFailure.processExited`, the exit and the log tail; cancelling the
waiting task ends its wait (CR-W13-22). Each command and event wait is a
pending wait of its test (`PendingWaits`, "1:@alice:fabric.test to answer
sync_once (command 3)"), so a counterpart that never answers is reported by the
runner's watchdog with the wait named (CR-W13-62). A wait names its peer: a
peer with a process of its own by the process's name, a peer on a `PeerHost` by
its name on the host, since every hosted peer shares the host's process and
counts its command ids on its own:

```
→ {"id": 7, "cmd": "send_text", "args": {"room": "!r:fabric.test", "body": "hi"}}
← {"id": 7, "ok": true, "result": {"event_id": "$e"}}
← {"id": 8, "ok": false, "error": {"kind": "matrix", "errcode": "M_FORBIDDEN", "status": 403}}
← {"event": "room_message", "data": {...}}
```

The nio peers of a test process share one Python process, the peer host
(`peer_host.py`, `PeerHost`; CR-W13-61): `NioPeer.start` opens its peer on the
process-wide host, launched by the first peer and ended by its lifeline when
the test process exits. Each peer has its own nio client and its own store
folder (deleted when it closes); the host loads each extension folder's
`ext_*.py` modules once and registers them on every peer that names the
folder. Every line to and from the host names its peer (`"peer"`), and the host
answers `open_peer` with its process identifier, the store folder, the modules
that open loaded and the bytecode cache; `close_peer` cancels the peer's
commands in flight, closes its client and deletes its store, after which a wait
on that peer fails with `HarnessFailure.peerClosed` while the host serves the
others. `PeerHost` reads the host's output once and hands each line to the
inbox of the peer it names; when the host's output ends, every peer's waits
fail with the host's exit and log tail. A test that ends a peer's process
opens it on a host of its own (`PeerHost.launch()`), never on the shared one.
The aiortc call peer's Matrix transport is the one other home of a
nio `Peer`: `call_peer.py --transport matrix` builds its single peer in its
own process with its own output (`MatrixCallPeer`), so the base peer's
commands and events reach the call test unchanged. Nothing in a nio peer waits on real time: nio is configured with no
request deadline and no retries (a refused connection raises, a 429 is
returned as the error), a store whose SQLite commits do not flush (the store
is scratch), and a background sync (`start_sync`) that fails is reported as a
`sync_failed` event, after which the loop rests until the next command for
that peer (any but `status`) starts the next sync. A sync meant to return at
once asks the server for 1 ms: nio sends no `timeout` at all for 0, and tuwunel
then holds the sync for its 30 s default whenever nothing is new (CR-W13-78).

| Peer | Process | Built from | Commands (ES-owned modules; other owners add `ext_<owner>_*.py`) |
|------|---------|-----------|------------------------------------------------------------------|
| nio | `Tests/Peers/nio/peer.py`, hosted by `Tests/Peers/nio/peer_host.py` | matrix-nio 0.26 (vodozemac crypto) | login (users registered by the harness with raw UIA, because nio's `register_with_token` fails on tuwunel), `sync_once` followed by key upload, query and claim (nio's plain sync does none of them), create and join rooms, send text, HTML, encrypted and plain media (with info fields, including the malformed corpus of C93), reactions, edits, redactions, replies with and without legacy fallbacks, display-name changes, `m.call.*` events with arbitrary content (version variants), raw events from a corpus file |
| aiortc call peer | `Tests/Peers/calls/call_peer.py` | aiortc 1.15 + matrix-nio | a complete independent 1:1 caller and callee: signalling through nio (`m.call.invite`, `answer`, `candidates`, `select_answer`, `reject`, `hangup`, `negotiate`), media through aiortc (440 Hz tone, video frames carrying a frame counter), `expect_video_frames(n)` decoding the counter (answered once n readable frames arrived, failed when the call ends; no deadline, CR-W13-122), `stats`, `glare_invite(at:)`; renegotiation (CR-W14-50): received negotiate offers answered unless expired, `negotiate` sending its own offer (hold `direction`, `add_video`, ICE restart) only in calls it placed (aiortc's later offers keep its own first offer's RTP header extension IDs, so in a call it answered they would reassign Fabric's, which WebRTC refuses), `state` reporting `negotiations_answered` and `remote_directions`, and `configure(describe_streams:)` adding `sdp_stream_metadata` for its `a=msid` streams; an `audio_heard` event once a call received 50 audio frames (CR-W12-88) |
| vodozemac oracle | `Tests/Peers/vodozemac/oracle.py` | vodozemac 0.10, pycryptodome | EI-owned; ES uses `attachment_encrypt` and `attachment_decrypt` (AES-CTR plus SHA-256 per spec) for the encrypted-media checks |

#### 1.13.3 Fault proxy

`FaultProxy` (FabricTestHarness, the type DC's tests use, 20-data-core 20.3)
is one test's **listener** on a `ProxyHost`, which controls
`Tests/Peers/proxy/fault_proxy.py`, an aiohttp reverse proxy between Fabric and
tuwunel, over JSON lines (CR-W13-60). One proxy process serves every test of a
test process (`ProxyHost.shared()`, launched by its first caller, single
flight; a test that must see the proxy process end launches its own,
`ProxyHosting.own`). Each test opens a listener (`open_listener`: its own port,
upstream, rules, profiles, counters, request log, guest rules and real or
virtual clock) and closes it at its end, so a test's proxy costs a command, not
a Python launch; the spec index and the guest list are parsed once per process.
Commands run concurrently in the process, so one test's waits never delay
another's commands.

Every wait of the proxy is on its listener's clock: delays, a held response
polling the server between asks (`hold` until a condition), the throttle's
steps (step k is due at the body's start plus k × 100 ms, so one advance
releases every step that came due during it) and the delivery grace of
`drop_after_bytes` (after the writer's buffer drained). `clock.py` is the only
proxy file that reads real time (lint L28). A listener counts its **open**
requests (received and not yet fully written back; every answer is written
before the handler returns) and, among them, its **parked** ones: waiting on
what only the test ends (a sleep on the virtual clock until its deadline comes,
a hold until it is released, a frozen request until the thaw, a black hole), so
right after an advance or a release the requests it woke count as open and not
parked. A virtual long poll's timer is a sleeper from the request's start (its
deadline is among the clock's) but counts as parked only while the server's last
empty answer to the poll was built after every write the server had answered so
far (`longpoll.Park` and `longpoll.Writes`, CR-W13-165; see "Long polls"
below), so right after such a write the polls it may have news for count as
open and not parked too. An open request whose client closed its connection is **abandoned**:
the handler is never cancelled (a forwarded request still reaches the server),
so it stays open, and parked while what parks it lasts, until that ends it.
`pending()` reports the three with the virtual clock's next deadline and
the count of requests received since the listener opened (its log's next
index, `received`: a request that arrived and finished between two readings
leaves `open` as it was but moves it), and
the test waits on the proxy's own answers, never by polling:
`awaitPending(measure, count)` (holds, holds of a name, sleepers, black holes,
open, parked, abandoned, finishing; at least or exactly n), `awaitParked` (every open
request parked, optionally exactly n of them: the proxy's half of ProcessRig's
settle, docs/TESTING.md 2) and `finishedLog` (`await_finished` on the picked
entries' indices; while it waits for entries in flight it counts as finishing,
so a test lets an entry finish only once that wait is registered). Closing a listener, or the process, cancels every request it still
handles and closes its connection without an answer, and reports how many
(`close()`, `ProxyHost.stop()`); nothing waits for a shutdown grace.
A listener serves only the test's own requests: those whose `Host` is its own
address, `127.0.0.1:<port>`, the only one its clients are given, and that carry
no Fetch-metadata header (`Sec-Fetch-*`). Any local process can reach a loopback
port and some probe each new one (Node's `fetch` of `GET /` for
`localhost:<port>`). The `Host` rule refuses every probe naming another address.
The header rule adds the probes naming `127.0.0.1:<port>` from browsers and
Node's `fetch` (Electron's included), which send `Sec-Fetch-Mode` on every
request, but not those from Deno's or Bun's `fetch` or curl, which send no such
header; no client of a test sends one (URLSession, aiohttp, tuwunel's reqwest,
Python's `http.client`). A stray is answered 421 at once and never logged,
counted, matched, parked or forwarded; `FaultProxy.strays()` counts them apart
per `METHOD path`, outside the counters, so a reset leaves them and a listener
whose counters are refused (`.realLongPoll`) still answers them. A per-listener
secret would also stop a client naming `127.0.0.1` without those headers, but
every client would have to carry it, FabricHost's transport included, which
would put a test secret on a production path; a path prefix cannot cover
discovery, which asks for the root of a server name. FixtureHTTP, the readiness
stand-in (`fake_tuwunel.py`) and `CannedUpstream` (below) apply the same rule;
`StrayRequest` sends a stray with the headers of the sender's choosing.

A listener opened for a tenant (`TestTenant.proxy(clock:)`) knows the tokens of
the users the tenant registered and registers later, and learns those a login,
registration or refresh through it issues; a request through it carrying a
token another tenant claimed is answered 500 without being forwarded and
counted in `foreign_token` (`ProxyCounters.foreignToken`), so a test that leaks
another test's credentials fails itself. `freeze()` parks every request of the
listener before it is forwarded and before its answer is written until
`thaw()`, the listener's stand-in for a stopped server. A connection the server
refuses or resets at its connect (a live shared server whose queue of
connections not yet accepted filled on a loaded Mac) is never answered 500: the
request never left the listener, so it sends it again once another exchange with
that server ends, and lets the refusal stand only when no other exchange with it
is underway (a server that is down); a virtual long poll's long ask does not
count as underway (`upstream.py`).

The server's timers run on the listener's clock too (CR-W13-66), so no test
waits for one of tuwunel's. **Long polls**: a listener's `LongPollMode` is
`.upstream` (forwarded and ended by the server, and counted: for an upstream
no other test reaches, an exclusive `TuwunelInstance` or a `CannedUpstream`;
the default of `FaultProxy.start` and `ProxyHost.open`), `.virtual` (every
tenant's listener unless it opts out, `TestTenant.proxy(clock:longPoll:)`) or
`.realLongPoll(reason:)` (a tenant's opt-out, allowlisted by lint L24). A
virtual long poll (a `GET /sync` with `timeout` above zero, `longpoll.py`) first asks
the server with the client's query and `timeout=0`: an answer with news, or an
error, goes to the client at once (news the server had when the request came).
After an empty one it asks the server with the client's query and a 90 s
timeout; an answer with news (an
`events` list with an item anywhere in a room, presence, account data or
to-device events, changed or left device lists, or any other member the
listener does not know) to the client's own `since` goes to the client at
once; an empty one (only `next_batch` and the key counts) is swallowed and the
server asked again from its `next_batch` (an initial sync asks again as one), at
most four times, after which the listener only waits; news from such a later
token, or the listener's clock moving the request's `timeout` past the moment it
began the long poll, makes it ask once more from the client's `since` with
`timeout=0` and pass that answer on, an empty one with `next_batch` set to the
client's `since`. The client never gets an answer built from a token the
listener chose: a swallowed answer's `next_batch` can count an event tuwunel had
not finished writing when it built the answer, and only the answer from the
client's own token is sure to hold it (CR-W13-86). Every `/sync` answer of
every listener (virtual or forwarded long polls, catch-ups and initial syncs
alike) is also checked for a *torn* answer before it goes on: tuwunel 1.9.3 wakes the long polls of a
new event in `append_pdu` and sets the room's current state only afterwards, so
an answer built in between lists the new state event in its timeline while its
`state_after` still ends at the room's state from before it (the event it
replaced, or no change at all), and a client that follows MSC4222 keeps that
state for good (seen 2026-11-03 for an unban, a ban and a kick under the load of
many tenants, and for a guest's join on a server of the test's own). An answer is torn when a room's `state_after` lists, under the
type and state key of the last state event of its timeline, another event, or
none where the request's filter keeps that key: for an `m.room.member` event
under every filter (a changed member is always in the delta), for any other type
only when the request's inline filter keeps every state type (no `types`,
`not_types`, `senders`, `not_senders`, `contains_url` or `limit` in its
`room.state`, as Fabric's live filter), since a filter that restricts them, or
an uploaded one the listener cannot read, may leave the key out (tuwunel writes
an empty `state_after` as `{}`, as it did for an unban the held-room scenario
then waited on for good; a raised power level or a new canonical alias left out
of it would hold the room's older state the same way in a client that did not read
the room's state again; Fabric does for every key, DC 6.10, and
`RoomSettingsPowerCapabilityTests` tears the answers itself with a rewrite rule to
prove it). Every ask the listener
makes carries the presence the client's token chose last instead of the
`set_presence` of the request it serves: tuwunel applies `set_presence` at
every `/sync` it answers, a client's request only once, when it starts, so a
re-ask of a long poll issued before the user chose away would make the user
online again (`longpoll.PresenceChoices`). The listeners of one tenant (or of
one upstream) share the choices, as they share the write count: the app and the
agent sync one account with one token through listeners of their own, and the
asks of a poll the agent abandoned at a yield, which stays parked at its
listener, carry the app's `online`; with its listener's own `offline` each of
them would change the user's presence, news for the app's next poll, whose
answer is a write that makes the parked poll ask again, without end (CR-W13-173).
Such an answer is asked again with the
client's own query and `timeout=0`, at most eight times, and the first answer
that is not torn is passed on (CR-W13-86). A `rewrite` rule the test removes
(`removeRule`, `clearRules`) rewrites no answer from then on, also not one of a
request it matched while it was there and that is still in flight.

While it waits for the timeout the request is parked only while the server's
last empty `timeout=0` answer to it was built after every write the server had
answered so far (CR-W13-165). tuwunel answers a long poll when a write gives
its user news, and that answer leaves for the listener a while after the write,
which tuwunel answered first (it writes before it answers): Alice's own key
uploads and account data during her sign-in answered her parked polls so
(CR-W13-161, and the probe of CR-W13-165's review: three or four of the agent's
polls per sign-in). So the listeners of one tenant (or of one upstream, for
listeners without a tenant) share a count of the server's answers to requests
that may write (`longpoll.Writes`): every client request of a method other than
GET, HEAD and OPTIONS, every client `/sync` (tuwunel applies its `set_presence`
before it builds the answer; a long poll's first ask counts as its own), the
listener's own operator calls (the guest upgrade and password reset
emulations) and `noteWrite()` (`note_write`), which counts a write the test made
straight at the server. An empty `timeout=0` answer parks the poll only when no
write was counted while its ask was out, other than the first ask's own;
otherwise the listener asks again. A write counted while the poll is parked
ends the park at once and makes the listener ask the server again from the
client's `since` with `timeout=0`, the long ask staying out meanwhile: an
answer with news goes to the client as it is, an empty one parks the poll
again. Any news counts, presence included, although tuwunel 1.9.3 wakes no long
poll for presence alone: the listener answers as a server that wakes a long
poll for every kind of news the spec lists, so a presence change another host's
`/sync` makes reaches a parked poll at that write. So once `await_parked` reads
every open request parked, no answer with news is on its way to a parked poll
for a write any listener of the tenant carried or the test noted. Two writes
are not counted: a counterpart that writes at the server on its own (outside
every listener) while a test settles, and a presence refresh tuwunel makes at a
`/sync` of the listener's own once the user's presence is 30 s old in real time
(`maybe_ping_presence`'s refresh window; counting the listener's own asks would
make two parked polls ask again for each other without end, and a long poll is
not woken for it, but a long ask sent after it returns it at once). A client
whose filter asks for no presence (`"presence": {"types": []}`: Fabric's agent,
skeleton and snapshot filters) never sees that refresh: a virtual listener
passes every `/sync` answer on to it without `presence`, and presence alone is
no news for it (`longpoll.excludes_presence`; tuwunel 1.9.3 reads only a
presence filter's `senders` and `not_senders`, so it sends such a client
presence anyway). So a
client's `/sync` count depends only on its own events and the test's advances,
whatever other tenants of the server do (tuwunel 1.9.3 ended no long poll early
for them in the probe of 1.13.1, but nothing holds it to that). A
`.realLongPoll` listener refuses `counters()` (`CounterpartFailure.Kind
.syncCountsRefused`), so no count is read from a long poll another tenant could
end. **Tokens**: `expireAccessToken(_:after:logout:)` answers every later
request carrying the token 401 `M_UNKNOWN_TOKEN` with `soft_logout` per
`LogoutKind` once the clock passed the instant, without forwarding it (`POST
/refresh` is exempt: the spec does not authenticate it);
`expireRefreshToken(_:after:logout:)` does the same for a `POST /refresh`
naming the refresh token. tuwunel keeps both valid, so the refresh a soft
logout calls for reaches it and it issues new tokens (`tokens.py`). **Server
time**: `setServerTime(age:date:)` with `ServerTimeSource.fromVirtualClock`
rewrites every `unsigned.age` of an event with `origin_server_ts` to the
virtual time since it was sent and sets the `Date` of every answer, forwarded
or made up, to the second the listener opened at plus the virtual seconds
since; profiles apply on top. With `.asServed` a forwarded answer keeps the
server's own `Date`, found whatever the case of its name (tuwunel sends
`date`; aiohttp's C parser hands it on as `Date`, its pure-Python parser as
sent), and a `skewed-age` date shift starts from it and replaces it, so the
client gets one `Date` (`profiles.rewrite_answer_date`). The virtual clock keeps a checkpoint table: every
advance waits for the wall clock to enter its next millisecond (at most one
millisecond) and records that millisecond with the virtual time it reached, so
an event the server stamped before the advance began counts the advance and
one stamped after it was answered does not, and real time between advances
counts as zero. **Rate limits**: the `rate_limit` fault is a token bucket on the
clock (`ProxyFault.rateLimit(interval:burst:)`). The proxy's Python unit checks
(`Tests/Peers/proxy/test_*.py`: the checkpoint table, news, expiry, the bucket,
virtual ages and the virtual long poll against a scripted server) run from
FabricToolingTests (`ProxyUnitCheckTests`); `ProxyTimerTests` proves the
Swift API, the acceptance on a farm server among them.

The proxy's own tests run against `CannedUpstream` (FabricTestHarness): an
in-process HTTP/1.1 server on loopback (Network framework) answering canned
routes by method, path and query with a fixed `Date` (or the one a route
names, in the letter case it names it), closing each connection
after its answer, 404 `M_UNRECOGNIZED` for anything else, and logging every
request it got for its own address (any other `Host` is answered 421 and not
logged; `StrayRequest` sends one), so "the server never saw it" is an exact
count and no tuwunel starts (`ProxyListenerTests`, and `ProxyFixture` for the
fault, log, counter and profile tests: a listener of the shared host on the
virtual clock in front of a `CannedUpstream`, so "not answered yet" is read
from the listener's sleepers, holds and log entry, and a throttle's rate from
the bytes written per advance). A listener reports the clock it opened, which
`FaultProxy.clock` carries, and a real-clock listener refuses an advance. The catalogue
is DC's (delay, black hole, drop after forwarding, status and body
replacement including 200 HTML, throttle, duplicate responses, JSON rewrites,
counters; profiles `spec-minimum`, `lazy-everywhere`, `hostile` as
`ProxyProfile`) plus these ES faults:

| Fault | Behaviour |
|-------|-----------|
| `rate_limit(interval, burst)` | a token bucket on the listener's clock holding `burst` requests and gaining one every `interval`: a matching request it has no room for is answered 429 `M_LIMIT_EXCEEDED` with `retry_after_ms` and `Retry-After` (whole seconds, rounded up) without reaching the server and takes nothing from the bucket. Other 429 shapes (an HTTP-date `Retry-After`, an HTML body) are `replace` faults |
| `server_error(path, status, body: json|html|empty)` | 500, 502, 503, 504 |
| `drop_response(path)` | forwards the request, then closes the connection without answering (outcome unknown) |
| `black_hole(path)` | accepts and never answers, never resets (stale connection after sleep) |
| `refuse()` | closes the listening socket (connectivity before send: a new connection is refused, `-1004`) and keeps the port taken by a socket bound to it and connected to one of the proxy's own, which listens on nothing, so no ephemeral bind of another listener gets the port; `accept()` listens again on that port, then lets the holder go (CR-W13-108) |
| `freeze()`, `thaw()` | parks every request of the listener, arriving or in flight, before forwarding and before writing its answer, until the thaw (a stopped server without touching a shared one) |
| `delay(path, seconds)`, `throttle(bytes_per_second)` | slow servers and links (C82, C91) |
| `truncate(path, at_byte)` | cut a response body |
| `inject(path, corpus)` | splice malformed events into `/sync` bodies (C47, C97) |
| `rewrite(path, jq_like_rules)` | strip `unsigned.age`, shift the `Date` header, remove `failures`, flip `limited`, remove capabilities |
| `profile("spec-minimum")` | remove every optional field, turn empty arrays into absent keys, omit `end` at the room start and one-time key counts (C46) |
| `serve_ranges(path)` | answer `Range` requests from its own buffered copy (resume oracle; weaker, 4.2) |
| `forward(path, url)` | send the request to another absolute URL (method, query, headers, body kept), as a reverse proxy's path route; the legacy SSO variant's callback relay (1.13.1) |
| `count()`, `concurrency()` | request counts per operation and in-flight `/sync` per access token (C19, C55, C75, ES-B12); refused on a `.realLongPoll` listener |
| `expire_access_token(token, after, soft_logout)`, `expire_refresh_token(token, after, soft_logout)`, `set_server_time(age, date)` | token expiry and server time on the listener's clock (above) |
| `log(since)`, `finishedLog(since, where)`, `logMark()` | the request log, holding the last `logLimit` requests (20,000 unless the listener is opened with another); an entry the proxy is still handling has no status yet, so a test that inspects answers waits for the entries it picks to be finished (the proxy answers `await_finished` once they are); `logMark()` is the index the next request gets, the mark later reads start from (the number of entries held stops growing at the limit while indices go on, so it is no mark; CR-W10-12) |
| `record(path)` | keeps the status and body of matching answers for `recordedResponses()`, so a test learns what the server handed the client (the tokens of every refresh, which the secrets audit searches the logs for, BB-A17) |
| `set_profiles(profiles, user_agent_prefix)` | profiles applied only to requests whose `User-Agent` starts with the prefix (Fabric's transport sends `Fabric/<version> ...`), so Fabric sees a profiled server while nio and the harness's oracle requests see tuwunel as it is |
| `guest_strict(tokens)` | a request carrying one of `tokens` whose operation (found through the spec index from method and path) is not on `guest_access.md`'s list is answered 403 `M_GUEST_ACCESS_FORBIDDEN` without being forwarded and counted in `guest_forbidden`; listed operations and token-less requests pass. The list is read from the spec copy's module text (its endpoint links, resolved to operations), and then narrowed by the module's prose, which the links alone do not carry: `PUT` and `DELETE /profile/{userId}/{keyName}` pass only when `keyName` is `displayname` ("Guest users may only modify their display name"), and `GET /events` passes only with a `room_id` query parameter, the peeking form the module allows for previews (the deprecated `getEvents` on the same path has none). It also follows the module's `added-in` markers against the newest version the server's `/versions` answer advertises as the client receives it (after the proxy's own rewrites): an entry added later than that version is refused like an unlisted one, so `DELETE /profile/{userId}/displayname` passes only when v1.16 or later is advertised and the authenticated media reads only from v1.12. The rule's own test (`guestStrictRefusesWhatTheModuleForbids`, PLAN W12.4) sends an avatar, an `m.tz` field and a `GET /events` without `room_id` on a guest token and expects three refusals, a display-name set and delete and a peek with `room_id` and expects them forwarded, and, with `/versions` rewritten to advertise up to v1.15, expects the display-name delete refused. The guest suites assert the counter is zero and read the log per token |
| `upgrade_emulation(operator_token, old_token: .kept \| .revokedAtAnswer \| .revokedBeforeAnswer)`, `upgrade_answer(.anotherDevice \| .anotherUser \| .stillGuest \| .refused(errcode))` | a `POST /register` with `guest_access_token` is answered by the proxy: it checks the token with tuwunel's `whoami` (`is_guest: true`) and that `username` is its localpart, plays one UIA stage (`m.login.dummy`, or `m.login.registration_token` when the instance has a token) with a session, sets the password with tuwunel's `POST /_synapse/admin/v1/reset_password/{userId}` (`logout_devices: false`) under `operator_token`, signs in with `m.login.password` and the request's `device_id` (EI T8), and answers `user_id`, `access_token` and `device_id`. tuwunel keeps the guest's token valid (EI T8), so `old_token` chooses what the proxy does with it: `.kept` forwards it; `.revokedAtAnswer` answers every later request carrying it with 401 `M_UNKNOWN_TOKEN` (`soft_logout: false`) from the moment the answer is sent; `.revokedBeforeAnswer` does so from the moment the password is set, and holds the `/register` answer until a request carrying the old token has been answered 401 once, so the guest's own long poll meets the rejection during the exchange. For the outcome tests `upgrade_answer(.anotherDevice)` signs in without the request's `device_id`, so tuwunel makes a new device; `.anotherUser` registers a separate user and answers with it; `.stillGuest` answers the guest's own user, device and current token without changing anything, so `whoami` still says `is_guest: true`; `.refused(errcode)` answers 403 with `errcode` (`M_GUEST_ACCESS_FORBIDDEN`, `M_FORBIDDEN`) before any stage |

Server quirks are cases, not runs (docs/TESTING.md rule 7). A test whose
Fabric path decodes or reasons over what a profile changes on purpose (state
completeness and legacy `state`, lazy members, duplicated and misplaced rooms
and events, timestamps and age, optional key counts and `/messages` `end`, the
guest version gate) is written `@Test(.tags(.serverQuirks), arguments:
ServerFace.allCases)`. `ServerFace` (FabricTestHarness) is `asIs`,
`specMinimum`, `lazyEverywhere`, `hostile` or `skewedAge` (PN-S17's +70 s age
and −300 s timestamps, the `Date` left as the homeserver's); the scenario
fixtures take it (`ScenarioServer.with(_:proxyClock:face:use:_:)`,
`NetFixture`, `EngineFixture`, `HistoryFixture`) and apply it to their own
listener with `set_profiles` scoped to the `Fabric/` user agent, so nio and
the harness's oracle requests see tuwunel as it is. An oracle whose expectation
depends on the face reads it with `switch face`; `ServerFace.splicedEventIDs`
names the malformed items `hostile` splices in. The tag is declared in each test
target that has such cases (FabricTestHarness does not import Testing, BB G4).
The cases run in the normal suite; no environment variable puts a whole run
behind a profile, and field optionality per operation is proven at unit level.
The starting set is FabricIntegrationTests' `StreamServerQuirkTests` (placement
once in send order; a silent joiner behind a limited batch listed, or the list
marked partial under `lazyEverywhere`) and `ProxyProfileTests`, which proves
each face's rewrite on a canned upstream and the skewed age on the virtual clock.

#### 1.13.4 Browser stand-in for OAuth and SSO

`HeadlessBrowser` (harness) follows redirects with a cookie jar, parses and
submits tuwunel's native OAuth login, registration and approval forms, and
captures the redirect to `app.fabric.mac:/oauth/callback`; `TestBrowser`
(FabricTestDoubles) adapts it to `WebAuthenticator`. The legacy SSO suite runs
two instances (one as the identity provider): the browser follows each redirect
itself, posts a form to the origin of the page showing it, follows an `http`
Continue link to the broker's callback and captures its redirect to
`app.fabric.mac:/sso/callback`. Its jar matches host and path, never port, and
sends `Secure` cookies over loopback HTTP as browsers do for a potentially
trustworthy origin (tuwunel's grant cookie is `Secure`). It judges a cookie's
lifetime from the raw `Set-Cookie` attributes against the answer's own `Date`,
never a clock of the machine: `Max-Age` wins over `Expires`, a `Max-Age` of zero
or less drops the cookie, an `Expires` not after the `Date` drops it, and one it
cannot judge is kept (`HeadlessBrowserCookieTests`, CR-W13-150). The fault proxy passes
every answer through unfollowed, redirects and `Set-Cookie` included. The production
`SystemWebAuthenticator` is exercised by bundle acceptance test ES-S1 (4.3).

#### 1.13.5 Other helpers

The test VFS (`SQLiteTestVFS` in FabricSQLite, reached through FabricTestStore's
`TestStorage`; CR-W13-31): debug builds of every test process register it as
SQLite's default VFS before their first connection, and FabricStore refuses a
test-process connection on any other VFS. It forwards every call to the unix VFS
(real files, WAL index and POSIX locks) except `xSync`, which it never flushes, so
no test waits on the disk's flushes and the pragmas stay production. A test
registers a world (the files opened under a root) before opening its store; the
world's sync ledger records every write, truncate, sync (file role, `FULL` or
`NORMAL`) and delete with its I/O ordinal, so durability is asserted by exact
counts: a power-safe commit makes one full sync of the WAL, a crash-safe commit
none, a checkpoint one full sync of the main file. Faults by ordinal: `kill` (the
world dies at that call; its handler clones the root under the world's lock and
every later call is dropped), `full` (one write refused with `SQLITE_FULL`),
`fullUntilReleased` and `ioError`; a refused or dropped call leaves `errno` as
the failed system call would (`ENOSPC` for a full disk, `EIO` otherwise), since
SQLite reads it for an I/O error (CR-W13-74). Power cuts build an image of the root with all
unsynced writes lost, a seeded subset lost or one write torn inside a sector;
`TestVFSTests` proves pass-through by digest against the plain unix VFS.
Crash worlds (FabricTestStore, DC 20.3, CR-W13-32) build on it: `CrashWorld`
runs a composition in process, one incarnation at a time, and a `halt` crash
rule kills the incarnation by cloning its root under the world lock and dropping
everything it does afterwards; the successor opens the clone on the same path.
`CrashMatrix` kills a scenario at every boundary it reaches, once and during
recovery, and judges each recovered state with the scenario's oracle; a scenario
whose surviving state all lies under the root is imaged instead (an `observe`
rule copies the root at each boundary of one run as a `halt` would, and
boundaries with nothing written between them share one image and one successor;
CR-W13-65), so its operation runs twice in all.
`PowerCutMatrix` (CR-W13-44) cuts the power at every durable instant of an
operation instead: one run lists its calls, a second images the world before and
after each sync, truncate and delete, between steps and after the last call
(`SQLiteTestWorld.observe` and `snapshot`, which do not kill it), one image per
distinct power-loss outcome, and a successor reads each distinct image.
Real-kill parity (CR-W13-46, docs/TESTING.md rule 5): `RealKillParityTests`
(FabricIntegrationTests) is the one `SIGKILL` of the inbox, `registry.sqlite`
and `agent.sqlite`. One clock-free workload per kind runs from one seed twice:
in a child (the test bundle started again with a filter) whose crash scope's
`halt` handler reports the boundary on standard output and blocks on standard
input until the test kills it, and in a crash world halted at the same
boundary. The two roots' logical digests (every table's rows in a canonical
order, sealed columns through the store's decoder, `PRAGMA integrity_check`)
must be equal, and the killed store's successor must find what it expects. The
child is awaited through its termination handler; nothing polls a marker or a
deadline.
`DiskImage` (an APFS image, 64 MB unless the caller names a size, no root)
for the two real disk-full tests and the design harness:
`DiskFullParityTests` (a 16 MB image; it checks that a full APFS volume fails
a store write as the test VFS's `fullUntilReleased` fault does, and every
other store disk-full test injects that fault, CR-W13-74) and
`MediaIntegrationTests/mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact`
(a 64 MB image holding the media cache, which writes plain files the SQLite
test VFS cannot fault; C79). Each size is
formatted once per machine with `diskutil image create blank`
(`DiskImageTemplates`; about half a second, where `hdiutil create` never
returns in under a second) into the machine cache's `disk-images`, named by a
digest of the format's options and the macOS version and published by a rename
(CR-W13-67), and every image is a `clonefile(2)` copy of that
template, attached and detached with `hdiutil` (a few tenths of a second each,
more while other processes use the system's disk daemons);
`FixtureHTTP` (Python) serving a folder on 127.0.0.1: OpenGraph pages for URL
previews, and the answers of an application service under
`/_matrix/app/v1/thirdparty/...` for a registered bridge (1.13.1); it reports
every request it answers (path with query, `Authorization`) on its output, so a
test checks what tuwunel forwarded, and answers a stray (the proxy listener's
rule, 1.13.3) 421, reporting it apart; its first output line names its port, which
`serve` awaits as an event (the line, the end of its output or a cancellation,
never a time; CR-W13-149); a `Process`
controller in the harness for SIGKILL, SIGSTOP and SIGCONT of hosts at named
crash points (backbone `CrashPoint`).

Work counts (docs/TESTING.md rule 4, CR-W13-30): every `SQLiteConnection`
counts its own work and `work` returns it as a `WorkReading` (statements
executed, statements prepared, virtual-machine steps, full-scan steps, sorts,
automatic-index steps, commits its WAL hook saw, pager page requests);
`after - before` isolates one operation. Statements add their counts
themselves when a run ends, so no caller can leave work uncounted; `execute`
runs each statement of its script as such a statement (prepared, stepped to
its end, finalised), so pragmas, transaction control, schema steps and scripts
count like any other statement.
`ReadTransaction.statementSteps` and `WriteTransaction.statementSteps` count a
snapshot's and a transaction's own steps. `WorkScaling.expectIndependent` and
`expectAtMostLinear` (FabricTestStore) run one operation at several sizes and
return a verdict whose `violations` name each size that broke the bound; a
test asserts `verdict.violations == []`.

Interface tests (backbone 3.7, CR-W13-41): panels and sheets take
`SurfacePresentation.offscreen(SurfaceRecorder)`, which records each show, hide
and sheet instead of ordering it; a test asserts `isVisible(_:)` and `events`,
never a panel's `isVisible` or `NSApp.windows`, and answers a pending sheet with
`answerSheet(with:)`, after filling its accessory field when it has one. Forms,
lists, attention and the composer run on one `ManualTimeSource`: a deadline is a
tracked sleep, so the timed-out state is read when `advance` returns, and
`sleepers(atLeast:)` replaces waiting for a sleeper by polling. A test that
acts on a model awaits its settle hook (`StateModel.settled()`,
`AttemptRunner.operationSettled()`, `ModelTasks.settled()` or
`untilRunning(atMost:)`, the composer's `sendsSettled()` and
`autocompleteSettled()`) before it asserts; a waiter started as a tracked task
of the source is read after `settle()`, which returns only once it has run.
A scripted call the test holds at a `Gate` is awaited on the gate's own arrival
count, raced against the model's `settled()` (`awaitHeld(at:)`, `awaitAsking(_:)`
for the stage sheet, CR-W13-64): a model that settles without making the call
fails the test at once, so no wait ends at a time limit and no UI test has one
(the timeline budget suite that had one became `TimelineWorkTests`' work counts,
CR-W13-141). The store fixtures `ListsStore` and `GalleryStore` clone the account
store template and run on the global executor; `UIStateFiles` builds its raw
SQLite files in one unsynced transaction on the global executor. None of them
runs on the main actor that every UI test shares.

The memory homeserver (`MemoryHomeserver` in FabricTestServer, docs/TESTING.md
2 "Servers", CR-W13-43) is the in-process server: it runs on a manual clock of
its own and parks every request until the test, a scripted answer, a stateful
route or the long-poll rule answers it, so a parked request is a tracked wait
and nothing resolves without a stimulus. A `/sync` with `since` is answered
empty (`next_batch` kept at `since`) when the server clock passes its
`timeout`. Its request log counts exactly and wakes `awaitRequest` on arrival;
calls from a dead crash-world incarnation are dropped.
`MemoryHomeserver.closeConnections(of:)` records every parked request of a
crash world that died as ended, as a server sees a killed process's
connections close: the log records it `callerDied` and it leaves the in-flight
count (`peakInFlight(matching:)`) at once. Nothing is delivered and the entry
stays parked, so the dead caller's task stays where it was, and whatever ends
the entry later (an answer, which goes undelivered, a withdrawal or the
shutdown) leaves the log as it is; a `HostRig` calls it at a member's death
(`RigHost.sever()`, CR-W13-130). `hold(_:where:)` parks every later request a
pattern (and, when given, a predicate) names ahead of scripted answers and
routes, with no long-poll timer and out of sight of routes, `answer` and
`answerAlways`, until `release(_:)` lets each go on as if it arrived then
(CR-W13-157): a test waits for the held request with `awaitRequest`, as it
waits for a proxy hold. Answers carry the server clock's `Date` and
the shaping a quirk case asks for (`unsigned.age`, omitted fields, lazy
members). Components that take a `RequestSender` use
`sender(time:)` with their own time source, which stamps their receipts (the
server clock only dates the answers); runtime and app compositions reach it
through FabricNet's real coordinator over `MemoryTransport` (FabricTestDoubles),
which in a `HostRig` collects every answer as URL loading does
(`MemoryCollection.urlLoading`, FabricNet's `AnswerCollection`): bodies arrive
in deliveries of at most 64 KiB, a `/sync` body above 4 MiB spills to the
account's file, and the member's census counts `files.open` and
`net.responseBody` (CR-W13-133).
It tells an observer (`observeStimuli`) of every stimulus the test gives it, an
answer, a failure, a standing answer, an update, the shutdown or the request of
an in-process peer, before the stimulus acts; a request through `MemoryTransport`
and what the server does on its own are not stimuli. A `HostRig`'s self-check is
that observer (CR-W13-107). A test paces chosen answers (`pace(_:_:times:)`,
`BodyPacing`): the caller gets the head after a first-byte delay of the server
clock and then the body a chunk per second of it, the answer completing once the
body is whole, so a slow but flowing response (BB-A24) or a gap-fill page held
in flight (PN-S48) runs on the rig's timeline; `MemoryTransport` reports the
head and each chunk to FabricNet as they come, and `pacedBodies` records each
body's size, delivered bytes, server-clock start and end and whether it
completed or its caller cut it (CR-W13-131).

Its stateful routes are the server model (`ServerModel`, CR-W13-59): accounts,
guests and the guest upgrade, rooms and membership, sends idempotent per
device, to-device queues acknowledged by a later `since`, keys with one-time
and fallback keys claimed in key-ID order, cross-signing keys and signatures
published as tuwunel publishes them (`/keys/device_signing/upload`,
`/keys/signatures/upload`, both answered in `/keys/query`; CR-W13-129), account data and a `/sync` built
from one stream, answered on arrival so a write answers the parked `/sync` it
concerns. Where tuwunel and the spec differ the model follows tuwunel (room
version 12, `transaction_id` to every device of the sender until the event
is redacted, a room joined
since the last `/sync` given only the events since, every `/sync` window
at most a room's last ten events (a left room's ending at the leave),
`limited` with the state a skipped gap changed, state read by a member and
by whom the room's history visibility admits (anyone in a `world_readable`
room, an invitee in an `invited` one, a former member in a `shared` one,
nobody else in a `joined` one), by anyone else 404 for a piece of state and
403 for the whole, an invite's stripped state tuwunel's list (create, join rules, canonical
alias, name, avatar, the inviter's membership, encryption and topic, as far as
the room has them, and the invite), a join of a room the server does not hold
500 `M_UNKNOWN` as tuwunel answers when it has no server to join through, a
send or a state write for such a room 500 `M_UNKNOWN` too, a leave 200
whatever the caller's membership (one from neither a join nor an invite writes
no event but marks the room left, so the next incremental `/sync` lists it
under `rooms.leave` once; when the room wrote nothing between `since` and the
leave, with an empty timeline and in `state` the room's state at the leave,
or, when it wrote events after the leave, only what they changed; a room the
server does not hold with an empty timeline and a stand-in leave), the user's own
and room mates' key uploads in the `device_lists.changed` of an initial
`/sync` as of an incremental one, guests not restricted, a guest upgrade
ignored as T7 says, a kick by a joined user of a joined or invited one and a
repeated kick 403 `M_FORBIDDEN`, `/joined_rooms`, `/members` with the current
member events and state reads with `format=event`, each event with its
`room_id`, and a joined room's `summary` counts whenever they changed since
`since`, CR-W13-113; `/messages` backwards and forwards from a stream-position
token with an `end` on every page that holds an event, the one that reaches
the room's creation included, read receipts of every type answered whoever
sends them and whatever event they name and given to every member's next
`/sync` as the room's `m.receipt` (a private one to its own user only), and an
inline filter's `room.rooms` limiting a `/sync`'s rooms, CR-W13-131; typing
with its 15 to 45 s clamp, given as the room's `m.typing` to every member's
next `/sync` and dropped once the server's wall clock passes its deadline when
a `/sync` reads the room; redactions by tuwunel's `user_can_redact` (the
`redact` level for another's event, the `m.room.redaction` level for one's
own, never `m.room.create` or `m.room.server_acl`), applying the room
version's redaction algorithm with `unsigned.redacted_because`, which is then
all of the redacted event's `unsigned` (no `transaction_id` for its sender any
more, as tuwunel replaces the stored `unsigned` and the spec's algorithm keeps
none), with `redacts` at the top level and in the content, whether through `/redact`
(as tuwunel, no transaction idempotency and no `transaction_id`) or as an
`m.room.redaction` sent through `/send` with `redacts` in its content (a
guest's way, EI S13; idempotent per device with its `transaction_id`, as any
send); room tags as the room's `m.tag` account data on the caller's own
account whatever user the path names; knocks on a room of version 7 or later
with the `knock` join rule (`knock_restricted` from 10), listed once under
`rooms.knock` with the stripped state from before the knock, a repeat
answered without an event, a knock ended by an invite, a kick or the
knocker's own leave (a leave event), a room or alias the server does not
hold 404; an invite's stripped state taken from the room's state just before
the invite, as tuwunel stores it with the invite, so a later change of the
room does not show in it; room upgrades by a user reaching
the tombstone's level, tombstoning the old room, setting its `events_default`
and `invite` to the greater of 50 and its `users_default` + 1 (tuwunel's
lockdown) and making a successor whose create names its predecessor
(the latest event too before version 12), with the old room's transferable
state, space links and the creator's power moved as tuwunel moves them; and
`createRoom`'s `room_version` among tuwunel's served versions 3 to 12, room
IDs naming the server and power levels listing the creator before version 12,
CR-W13-167). Three differences from tuwunel are deliberate and no
fact compares them: a device's creation is no device-list change in the
model; its room-mate test for `device_lists.changed` uses the rooms the users
share at the `/sync`, not those the uploader was in at the upload; and a left
room's window that begins at the room's `m.room.create` (a room created after
`since` that wrote at most ten events up to the leave) has no `state` in the
model, the spec's answer, as `state` runs up to the start of the timeline,
where tuwunel adds the room's whole state at the leave, which only repeats
the timeline (CR-W13-59). The strict
guest list
(`GuestAccessOracle`, read from the spec copy's `guest_access.md`) and the
upgrading server are opt-in emulations ported from the proxy's
`guest_rules.py`. `FakeServerModelInteropTests` checks every modelled rule
once against a `ServerFarm` tenant in plain HTTP. The counterpart device is
`InProcessPeer`, on FabricCrypto: it uploads signed keys, shares one Megolm
session per room (rotated on demand) over Olm with every joined device whose
keys are self-signed, or holds a session's key back until the test shares it
(`.held`, `shareHeldRoomKeys(in:)`), sends relations in the cleartext of an
encrypted event, publishes and replaces a cross-signing identity, runs SAS
verification by to-device message with the v2 MAC over its device and master
keys as requester or responder, starter or accepter (CR-W13-166), decrypts with
exact counts and runs through the model or, in that interop suite, through
tuwunel; a fork of it (`fork(over:)`, its state copied, its counts at zero)
talks to another connection, so a crash matrix judges every case with the peer
its seed made (CR-W13-80). Worlds fork
the same way (CR-W13-167): `MemoryHomeserver.fork(time:)` copies a server's
scripts and rules onto a new clock whose wall clock continues from the
parent's (also when that clock has already moved), without its log, parked requests or routes (a route's closure holds
its owner's state), and `ServerModel.fork(onto:)` copies the model's whole
state and rules (every value, so nothing written to one shows in the other)
and adds its routes to that server, so a suite builds one world per process,
DESIGN.md 5.2's `DesignCorpusTemplate`, and each test forks it.

The app role's scene (`AppScene`, FabricAppRoleTests' support, CR-W13-91)
composes the production app in process over a scratch root cloned from a
per-process signed-in template, a Keychain in memory, hand-driven frames and
off-screen windows. One `ManualTimeSource` drives `AppSystem`, the custodian,
`InterfaceParts` and the scene's own commits, and the composition's run is a
tracked root, so its tasks and model tasks are the activity the scene watches; a
pane the composition builds lazily (sessions, login token, security actions,
notification settings, shared conversations, the account security backend) and
the timeline's layout jobs count their tasks in the account's or the window's
census, so their work is the composition's wherever the pane was first asked for.
The wire holds every request until the test answers it: the held wire
(`HeldTransport`) answers what the test scripts per method and path (an answer
scripted later answering the held requests it applies to) and fails nothing by itself. A standing `/sync`
answer that carries data is served once per position: a poll from the `next_batch` it leads to is held, as a
server holds a long poll with nothing new, so a script never keeps sync applying one batch in a loop that never
parks and keeps the scene from resting (an answer that names the poll's own position and nothing else still
answers, spaced by sync's non-advancing guard). Its server keeps the owner's
rollback marker as account data, as a server with nothing stored for the device
does: absent until the identity gate writes it, then a read answers what the
last write stored, so the gate's read-back shows its write and the gate confirms
(EI 1.7). It takes the key upload that the confirmed gate lets out and
answers `503` to the other background requests a test is not about. A
`MemoryHomeserver` (`AppScene(wire: .homeserver)`) parks every request likewise.
`settle(until:)` wakes on frames asked for, launch milestones, requests leaving
and answered, observed model changes and the composition coming to rest (the
activity idle but for waits only the test ends: held requests, a lock a foreign
holder keeps, a task a test double parks). At rest it lets the composition's
short timers run (deadlines within a second of the wait on the scene's own clock,
half a second on a clock the test passes in, such as the commit signal's 100 ms
window) and otherwise fails there with the clock's report and
the held requests; a backoff, a timeout or a schedule is the test's to advance.
A rest also needs the rest rule (CR-W13-168): the exchanges the process has on
the wire (`net.inFlight` of its census) equal the requests the wire holds (the
held wire's held requests, or those the scene's `MemoryHomeserver` received and
has not answered back), read once the main queue drained; a rest that finds
them differ ends the wait `exchangesUnmatched` with both counts, without moving
the clock, since a request is on its way that no tracked task waits for. A test
of the rule puts its own gate between the process and the wire
(`AppScene(handOff:)`).
A client that asks for a frame at every frame while the rest of the composition
rests fails a wait after 1,000 such frames (a perf run's `run(until:)` after
100,000), never running frames until the runner's watchdog.
`settleEnding(until:)` is the same wait recording nothing: it returns how the
wait ended (`SceneSettleEnd`: held, cancelled, at rest, framing at rest, past
its deadlines, exchanges unmatched), and `failure(of:)` the issue `settle` records for that end, so
the scene's own tests check a wait that fails at rest without a recorded known
issue, which would end a `--repeat-until fail` run after its first repetition.
Every wait a test makes goes through the scene: `settled(_:)` for an awaited
composition call, `committed(feed:_:)` for a store value, `waitForSleeper(ahead:)`
before an advance (or `waitForSleeper(labelled:)`, which returns the lead of a
deadline the code set from an instant the test does not see, such as a loop's
next probe, so the test advances to it rather than by a delay from where the
clock stands after the short timers its waits let run), `begin(_:_:)` and `result(of:)` for a composition call the
test lets run while it acts (a plain `Task` is untracked, so the scene could rest
and fail before it ran), which the test may cancel (`SceneOperation.cancel()`) as
a user leaving the call's wait, and the wire's and milestones' own waits. A
scene that rests before a `settled(_:)` operation returned records the failure,
cancels the operation and awaits its end, so an operation run there ends on
cancellation: the composer's `sendsSettled()` and `autocompleteSettled()` and
`ComposingCommands.recorded()` wait through
`TrackedContinuation.wait(endingOnCancelWith:_:)` (CR-W13-152). A
composition call that returns its own outcome is awaited directly only when the
script answers every request it makes beforehand, since a request it did not
script stays held until the watchdog (docs/TESTING.md 2 "Waiting"). The few
window waits that still read the store through a plain
`CommitWait.until(feed:_:)`, with no rest end of their own, are named there
too. A form
sheet's model counts its tasks in the activity of the task that built it, so a
test presses the button that opens a form inside `settled(_:)`: a form opened
from the test's own task does its work untracked, and the scene could rest before
an invitation or a report it sent was even queued. The search pane's model is
built the same way, so Edit › Search All Rooms runs inside `settled(_:)` too, and
its query and server-search tasks keep the scene busy until their answer is
applied. The hand frame source has no wait of its own: a panel whose rows need
frames is awaited through `settle(until:)`, which runs the window's frames while
the scheduler asks for them and fails at rest. A double that
holds the writer's queue (a migration chunk held in its transaction) starts only
after `rest()`, which settles to rest and returns how it ended: a task that awaits
the writer behind the held chunk is neither parked nor running, so the scene
could never rest while it waits. A test expects that end to be `.resting`
rather than discard it, so a rest the rest rule ends `exchangesUnmatched`
(CR-W13-168) fails the test there. A test's sheet that waits for the test's answer
parks at the sheet's own external wait (`ui.uiaStage`) and answers what the test
chose for the user (`ParkedSheet`), a cancel or a password, when the test answers
it or the moment the operation asking it is cancelled (a password typed just as
the device was removed, which the operation must not apply). A window's wiring
test runs on a bench whose account another process keeps (`WindowBench`, the
account's lease held by a foreign holder from before the launch): the window,
its session and the account's inbox are the production ones, nothing imports
what the window recorded, and the test reads the inbox's commands once the
scene rests, so their number is exact (none after a cancelled question, one
after a confirmed one); what the owner does with a command is the owner's
tests' and one production-composition test per chain. Owner work a test drives
waits for the acquisition first (`waitUntilOwned()`); behaviour before it runs
behind a held acquisition, released by the test or ended by advancing exactly
`OwnerAccess.ownerWait`. The standing bar's Accept and Decline run on a task
root of their own (`AccountSession.standingActionsSettled()`), so a test waits
for each answer to end however it ended (CR-W13-139). A quit settles
until the run ends, passing the teardown's deadlines. The perf scenarios'
readings are the scene's clock, so a scenario's counts and the figures its
pauses decide are exact.

#### 1.13.6 The runner

`scripts/test.sh <suite> [--coverage] [-- extra swift test arguments]`, suites
`unit` (each unit test bundle its own test process, at most `FABRIC_UNIT_BUNDLE_WIDTH`, default 4, at once; step 4;
CR-W13-153), `integration`, `interop`, `calls`, `system`, `ui` (FabricUITests and
FabricAppRoleTests, which `unit` skips; CR-W13-23), `locale`,
`keychain` (opt-in, deletes what it creates; its writes run in the signed
bundle launched through LaunchServices, EI 4.2), `platform` (opt-in,
unattended: the wave-0 probes of PLAN W0.7 and PN's platform tests, on a scratch
bundle identifier, with macOS's interface driven by `FabricTestDriver`, 1.13.7;
refused before any test, with the owner's one-time step, while the driver lacks
the Accessibility grant), `gui` (bundled app and app benchmarks, needs the logged-in
session), `profile` (optional, needs Xcode: `xctrace` recordings of BB 1.5; 1.10.1;
dispatches to `scripts/profile.sh`),
`gui-automation` (optional, needs Xcode: the XCUITest bundle of BB 1.5; 1.10.1;
dispatches to `scripts/gui-automation.sh`, which PN's `gui-notify` subcommand also runs),
`lint` (`scripts/lint.sh` alone; the runner builds nothing, lint's L6 runs the incremental debug build it reads the
symbol graphs of; CR-W13-77), `report [--opt-in]` (the release report, never part of `all` and never failing on a
number, docs/TESTING.md rule 4: the `*ReportTests` suites that carry `.reportRun`, found in their files, from a
release build with testing enabled in the build folder's `report-release` subfolder, serially, with
`FABRIC_REPORT=1` and `FABRIC_REPORT_DIR=<run>/report-figures`, then `scripts/bench.sh --report --include` that
folder with the extra arguments that are no `--filter`; `--opt-in` adds the `gui` suite's report suites; it runs
outside the hang guard of step 4c, records no outcomes and fails only on a report suite's functional check or a
FabricBench scenario that failed; CR-W13-153), `design` (wave 14's verification
harness and renders, `FabricDesignTests`, in process over the corpus's
`MemoryHomeserver` worlds and in-process peers on one manual clock, with no
tuwunel, nio or other process; offscreen windows only, no screen capture, no
permission and no session beyond the one every AppKit test uses; sharded by
surface, one `swift test` call per line of `scripts/design-shards.txt` or the one
`--shard NAME` names, so the machine queue runs shards side by side, and
`cost design` measures one shard; DESIGN.md 4.4
and 5; CR-W14-14, CR-W14-58), `all` (everything except `keychain`,
`platform`, `gui`, `profile`, `gui-automation`, `report`, `design`, whose renders
take minutes), `cost [suite]` (never part of `all`: the named suite, or every suite
of `all`, run serially with `--no-parallel` so each test's own duration is measured;
CR-W13-25). There is
no `long` suite (CR-W13-23) and no `bench` suite (CR-W13-153): no suite selects or skips a test by the word
`Budget`, since no test is named for a wall-clock budget (lint L20) and each budget's counted test runs in its
target's suite. A run whose environment sets
`FABRIC_PROXY_PROFILE` is refused before anything starts: no whole suite runs under
one fault-proxy profile.

1. Preflight: `.tools/bin/tuwunel` runs; the venv imports `nio`, `vodozemac`,
   `aiortc`, `av`, `aiohttp`, `jsonschema`; WebRTC fetched; for `all` and
   `lint` only, `scripts/lint.sh` passes over the whole tree (a suite
   run, a one-test `--filter` run above all, does not lint; CR-W13-23). A run that lints and builds lints every rule but L6 here (`--skip-rules L6`) and L6
   right after the build of step 3, on the symbol graphs it wrote (`--rules L6 --symbol-graphs`; BB 1.7, CR-W13-77). A missing tool fails the run with its
   name; suites are never skipped silently.
2. Exports `FABRIC_REPO_ROOT`, `FABRIC_TUWUNEL`, `FABRIC_PYTHON`,
   `FABRIC_RUN_DIR=.tools/run/<timestamp>`, `FABRIC_HOST_BIN`.
3. `swift build --build-tests --cache-path .tools/swiftpm-cache`, adding
   `-Xswiftc -load-plugin-library -Xswiftc
   /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib`
   (F16) only when `xcode-select -p` points at the Command Line Tools (Xcode's
   toolchain finds the macros itself), ignoring the known linker search-path
   warning (E16).
4. `swift test --skip-build --filter <suite regex>` with the same flags; the
   `locale` suite reruns the wire-bytes tests with `LANG`, `LC_ALL` and
   `FABRIC_LOCALE` set to `tr_TR`, `ar_EG`, `fa_IR` (C105). Foundation on macOS
   reads none of them (its locale and languages come from `AppleLocale` and
   `AppleLanguages`), so those passes check the encoding in the Mac's own
   locale; BB-A18's gate starts each host in its locale itself (`--locale`,
   W13.2, in `system`). A `--filter PATTERN` among the extra arguments
   narrows the suite to its tests that PATTERN also matches
   (`scripts/test.sh integration -- --filter TuwunelInstanceTests` runs that
   one suite): `swift test` ORs its `--filter` options, so the runner takes the
   caller's out of the extra arguments and ANDs each with each of the suite's
   own patterns into one lookahead pattern `^(?=.*(?:SUITE))(?=.*(?:PATTERN))`
   matched against a test's ID, which holds its suites' IDs; a suite selected
   by skips alone (`unit`) takes them as they are, and `report` narrows its
   report suites and hands its other extra arguments to `bench.sh` (CR-W13-153).
   `unit` runs each unit test bundle (the bundle of every test target of
   Package.swift, read by `scripts/test-targets.py`, but those of
   the targets another suite runs whole, and the opt-in platform checks) as its
   own test process; a bundle the build folder still holds for a removed or
   renamed target, or from another branch's build, is left out and named, and a
   unit target without a bundle fails the run. Each is launched as `swift test`
   launches it: SwiftPM's
   `swiftpm-testing-helper --test-bundle-path <bundle executable> <arguments>
   <bundle executable> --testing-library swift-testing`, with the platform's
   testing frameworks and the build's products on the loader's paths. At most
   `FABRIC_UNIT_BUNDLE_WIDTH` (4) run at once, the run-17 baseline's longest
   bundles first: parallel `swift test` calls would wait on the build folder's
   lock, and one call runs its bundles one after another, so `unit` took the sum
   of their times (698 s in the baseline, 84% of it in six bundles). Each
   bundle runs in a numbered place (0 to the width less one), whose number a
   FIFO holds while the place is free: the runner reads a number and prints
   `<Bundle> takes place N` before it starts the bundle, and the bundle prints
   `<Bundle> gives back place N` when its call ended and only then writes the
   number back, so the runner waits on the bundles and never on a clock, the
   lines come out in the order the places changed hands, and a stuck run shows
   which bundles hold the places. Only the running bundles hold the FIFO's
   write end, so a run whose running bundles all ended without giving their
   places back fails, naming the bundles it never started, instead of waiting
   for good. Each
   bundle's call gets the suite's one selection and the extra arguments in the
   helper's spelling (`--repeat-until` and `--skip` as they are,
   `--maximum-repetitions` as `--repetitions`: the helper ignores an argument
   it does not know, so `--maximum-repetitions N` repeated a bundle without
   end; any other extra argument keeps `unit` one `swift test` call, which
   checks it), its own log, stream and xUnit
   report (label `unit-<Bundle>`) and its own watchdog (4c); the logs are merged
   into `swift-test-unit.log`. A bundle whose selection matched none of its
   tests exits 69 (Swift Testing's `EXIT_NO_TESTS_FOUND`, which `swift test`
   does not pass on) and passes when its stream started no test. `cost`,
   `--coverage` and `FABRIC_UNIT_BUNDLE_WIDTH=1` keep one
   `swift test` call for `unit` (CR-W13-153).
   The dispatch-only subcommands (`profile`, `gui-automation`, `gui-notify`)
   run no `swift test` of the runner's, so they refuse a `--filter` instead of
   dropping it and running everything (CR-W0-15). Every `swift test` call also
   gets `--event-stream-output-path <run>/events-<label>.jsonl` and
   `--xunit-output <run>/xunit-<label>.xml`, runs with
   `SWT_EXPERIMENTAL_EVENT_STREAM_FIELDS_ENABLED=1` (each parameterized case's
   events then carry the case's ID) and is listed in `<run>/streams.tsv` with its
   exit status, seconds and start in the run (CR-W13-25, CR-W13-153).
4a. Judgement (CR-W13-25): `scripts/test-report.py` reads every stream of the
   run, never the console. It pairs each test's started and ended events by test
   ID and iteration, and each case's by case ID, and derives passed, failed (an
   issue that counts as a failure), skipped or unfinished (started and never
   ended, or discovered and never started). The run fails on a failed test; on a
   missing stream (SwiftPM writes none when a test process crashes), a stream
   without a run, an unreadable line, or fewer ended than started events of a
   test, case, suite or run; on an issue
   recorded outside any test (with no test ID, or against a suite); on a call
   that exited non-zero or whose xUnit report names more failed tests than its
   stream. Durations of ordinary runs are queue-inclusive (the tests run in
   parallel) and never fail a run; `build/test-report.md` lists the longest and
   each suite's total beside `scripts/test-budgets.txt`: the time its calls took
   together, so unit bundles that ran at once count once (CR-W13-153). A `cost` run checks each
   test's own duration (each case's, for a parameterized test) against its class
   in `scripts/test-classes.txt` (unit: target 1 s, ceiling 10 s; process,
   integration, interop, calls, system, ui, design and platform: 10 s and 60 s;
   the longest module or `Module.Suite` prefix decides, and every test target
   has a row): over the target it is a slow work item, over the ceiling it also
   fails the run, and an unclassified test fails it. A slow test is never marked
   flaky or deleted for time. Outputs: `build/test-report.md`, `build/test-work-items.json`
   (`slow` with its breach, `unfinished`) and `<run>/test-report.json`. The
   stream format is pinned by streams recorded with the toolchain in use
   (`Tests/FabricToolingTests/Fixtures/events`, with their recorder package).
4c. Hang guard (CR-W13-62): no new test carries a
   `.timeLimit` (lint L21; the ones left are debt their packages remove). Every
   `swift test` call, and each unit bundle's test process, runs under a no-progress watchdog, a perl parent of
   the call, except the `report` suite's call: a report suite idles for minutes inside one test, it runs outside
   `all` and records no outcomes (CR-W13-153). Once a
   second the watchdog reads what the test processes appended to their own
   streams (SwiftPM's `swiftpm-test-output-*/event-stream-<n>-<bundle>.jsonl`
   in TMPDIR; the call's own stream is written only when every test process
   ended), and when no `testEnded` or `testCaseEnded` event came for
   `FABRIC_WATCHDOG_SECONDS` (300; 900 for `design`, whose renders take
   minutes inside one test: about twice its longest test, and half the
   machine queue's 1800 s limit for a `test`-class job, so a hung filtered
   design run still gets its report) it fires. It copies those streams into
   the call's stream, sends SIGTERM to
   `swift test` and every process under it (the tree from `ps`: SwiftPM puts
   each test process in a process group of its own), SIGKILL to what is left
   after `FABRIC_WATCHDOG_GRACE_SECONDS` (10), writes `<run>/hang-<label>.json`
   (interval, last signal, process count, journal) and exits 124; SIGUSR1 to
   the watchdog fires it at once. It never misses a signal: it keeps SIGALRM,
   SIGUSR1, SIGTERM, SIGINT, SIGHUP and SIGCHLD blocked while it works and
   sleeps only in `sigsuspend`, which unblocks them and sleeps in one step, so
   a signal that comes after it last read its flags is held until that sleep
   and wakes it (perl runs handlers only between statements, so a sleep in
   `waitpid` could begin just after a signal and never see it); its handlers
   only set flags, SIGCHLD wakes it to reap `swift test`, and `swift test`
   starts with the mask the watchdog inherited. The runner's own tests replace the
   one-second alarm with ticks they send (`FABRIC_WATCHDOG_TICKS`, a FIFO on
   which the watchdog acknowledges every tick it does not fire on with the
   number of ticks no test ended in; on the tick it fires on it writes nothing
   and stops the tree, so a test sees only what was written before the
   watchdog decided), so they check that progress restarts the count, that it
   fires on exactly the interval's tick, that only a complete end line in
   a stream folder that appeared after the start counts, and that a run
   started with SIGALRM blocked still wakes the watchdog for every tick and
   hands `swift test` that mask, without waiting on a clock. The harness journals every wait to
   `<run>/waits-<label>.jsonl` (`FABRIC_PENDING_WAITS`; one line when a wait
   begins, with its process, test and words, one when it ends; every test
   process of the call appends to that one file with `O_APPEND`, so no
   process overwrites another's line). The report
   lists the stop as a `HANG` failure of the call and every unfinished test of
   it as an `unfinished` work item with `stoppedBy: watchdog` and the waits
   still pending for it; waits of no unfinished test are listed with the call.
   A total run time is never limited and a hang is never an outcome. The one
   retry is a starved call's: when the stall watch's verdict file
   (`<run>/stall-<label>.txt`, named in `FABRIC_STALL_VERDICT`: the verdict's
   word, its line, the line of tests not ended and their IDs) says the process
   starved, the runner says "STARVED, NOT A TEST FAILURE", waits until at least
   10% of the processor time is idle over a 5 s reading of the host's tick
   counters (not the load average, which on this Mac counts background-tier
   threads that never compete), at most `FABRIC_STARVED_WAIT_SECONDS` (180), runs
   the call's unfinished tests once more as `<label>-rerun`
   (`scripts/lib/starved-rerun.py`), and the report judges them by that rerun
   and says STARVED on its first line; a rerun that starves too fails the run,
   and a busy, parked or slow verdict stays a hang. The
   watchdog passes SIGTERM, SIGINT and SIGHUP it receives on to the tree.
5. Afterwards: restore every setting `FabricTestDriver` changed and quit it,
   killing it if it does not answer (platform suite; a setting that stays
   changed is named and fails the run); kill any process still holding a
   lifeline of this run; unregister from LaunchServices (`lsregister -u`) and
   delete every scratch bundle of the run that a check's teardown left (each
   teardown already does so for its own bundle; platform suite); prune run
   directories older than a day unless `FABRIC_KEEP_RUN_DIRS=1`. Before
   anything is assembled, a platform run unregisters every copy of a scratch
   bundle that LaunchServices still lists (left by any earlier run, worktree or
   clone) and deletes those left in `.tools/run`, refusing the run while one
   stays registered, so LaunchServices never launches a stale copy in place of
   the one the run assembled. The platform suite also merges every recorded
   fact, each check's pass, fail or skip (from `--xunit-output`) and whether
   the final restore was complete into `<run>/platform-facts/summary.json`
   and copies it to `build/platform-facts-summary.json`.

The platform suite's lock, LaunchServices sweep and driver exchange live in
`scripts/lib/platform-driver.sh`, which the runner sources. Every wait on the
driver is counted in ticks (`driver_tick`, a tenth of a second through
`runner_sleep`, so a deadline of S seconds is S*10 ticks), and every process
operation goes through a seam (`driver_launch`, `driver_alive`,
`driver_processes`, `driver_signal`). The runner's own tests (FabricToolingTests,
run-17 U-TOOLING, CR-W13-79) name a file in `FABRIC_DRIVER_TEST_OVERRIDES` that
replaces those five functions with a scripted driver answering inside
`driver_tick`, its state in files, so every platform run of theirs is
synchronous and asserts the exact ticks each exchange took. Their stand-ins
also replace every pause of the runner (`FABRIC_SLEEP`), the volume tools of
the run-folder sweep (`FABRIC_MOUNT`, `FABRIC_HDIUTIL`) and `lsof`, so none
waits on a clock, attaches a disk image or scans the Mac's open files.
`--print-calls` prints a suite's `swift test` calls (label and selection
arguments, tab-separated) and exits before anything is written, locked or
started; the selection tests read it instead of running the runner. A
subcommand that runs more than `swift test` (report, platform, lint and the
dispatch-only profile, gui-automation and gui-notify) refuses it before it locks, builds or starts anything, so the dry
run never starts a real one.

Conventions: no polling and no real time (`docs/TESTING.md` 2): tests wait
on events and drive time through a `ManualTimeSource`; lint L17, L19 and L28
(BB 1.7, CR-W13-36) refuse sleeps, real clocks, `eventually`,
`eventuallyFinds`, `withinDeadline` and `Task.yield()` loops; the former
polling helpers (`eventually(timeout:)`, CR-W0-13; `withinDeadline`, CR-W4-8)
are deleted, and only the allowlisted report and opt-in files
(`scripts/allow/L19.txt`) poll, each through a private helper of its own that
no gating test can call; the report suites run outside the runner's hang guard,
so each one that awaits an event with no end of its own bounds that wait with a
private deadline helper (`soakWithin`, `bundledWithin`); the harness's process
and peer I/O
(`Sources/FabricTestHarness/Process`, `Peers`, the tuwunel launcher) uses
neither: lines, answers, events and exits resume their waiters as they arrive,
with no deadline (1.13.1, 1.13.2; CR-W13-22);
`// Arrange`, `// Act`, `// Assert`; failing tests attach the last 200 lines of
every server and peer log.

#### 1.13.7 Interface driver (`FabricTestDriver`)

No platform check needs the owner's hands (owner rule: every check runs
unattended; the only human step allowed is a one-time approval that survives
rebuilds). Where a check needs macOS's own interface, `FabricTestDriver` (a
test-only executable target, backbone 1.1, owned by PLAN W0.7) drives it
through the Accessibility API:

| Part | Design |
|------|--------|
| Bundle | `scripts/bundle-test-driver.sh` assembles `build/Fabric Test Driver.app`: an `LSUIElement` application under `Bundles.testdriver` of `Packaging/Identity.plist` (`app.fabric.mac.testdriver`), signed by `scripts/bundle.sh sign` with the owner's Apple Development identity and its designated-requirement check (identifier, `anchor apple generic`, the identity's leaf, the developer intermediate, no cdhash; never ad hoc). It is never copied into `Fabric.app`. |
| One-time grant | macOS keys the Accessibility and Screen Recording grants to that designated requirement, so the owner grants each once and every rebuild keeps it. On macOS 27 Accessibility is System Settings > Privacy & Security > Device Control and Data Access and Screen Recording is Privacy & Security > Screen & System Audio Recording; the owner's first step is `open "build/Fabric Test Driver.app" --args --request-accessibility` (or `--request-screen-recording`), which makes macOS list the driver and open the page (CR-W14-52). The driver is started through LaunchServices (`open -g -n … --args --channel <folder>`), which makes it its own responsible process: the grant of a terminal or of `swift test` never leaks into it. |
| Trust check | `AXIsProcessTrustedWithOptions` without a prompt, at start and before every command that needs it; without the grant such a command answers `accessibilityNotGranted(instruction:)` naming the exact one-time step, never a hang. `--request-accessibility` (the owner's optional first step) only asks macOS to list the driver. |
| Channel | JSON lines in one folder: the suite appends `DriverRequest` lines (`id`, `timeoutMilliseconds`, a typed `DriverCommand`) to `requests.jsonl`; the driver polls every 100 ms and appends one `DriverResponse` (`id`, typed `DriverResult`) per request to `responses.jsonl`, plus a `hello` status line at start. Files keep the channel readable from the shell (the runner's preflight uses `jq`), leave a transcript of every interface step in the run folder and need no pointer-based socket API. The suite keeps a field-for-field copy of the wire types (`Tests/Platform/Support/DriverProtocol.swift`); `DriverProtocolCopyTests` (FabricToolingTests, part of `unit`) fails when the two files differ below their header comments. `status` also reports the settings journal. |
| Commands | Find, click, press an action of (Mark as Read, Options items) or reply to a banner or Notification Center entry by its text; wait for a banner to go; answer the permission prompt of a named app (Allow, Don't Allow); read and switch an "Allow in the Background" row of Login Items & Extensions; switch "Allow notifications", "Show in Notification Center", sound and alert style of an app in System Settings > Notifications; remove an app's entry from System Settings > Notifications (only on that app's confirmed page: its removal button, then the confirming button of the sheet or dialog that follows, answering `removed` only once the entry is verified gone, `notOffered` when the page has no such button; not journaled, used only by PN-M8 for its own scratch identifier, PN 4.2); switch Do Not Disturb in Control Center (refused while another Focus is active); switch the display settings of DESIGN.md 2.9.11 and 4.2 R15 in System Settings, journaled like the others (`setDisplaySetting`: Accessibility > Display's "Increase contrast" and "Reduce transparency" switches by their identifiers `AX_INCREASE_CONTRAST` and `AX_REDUCE_TRANSPARENCY`, Appearance's "Liquid Glass Tint Amount" slider at either end or a journaled value between, and its "Sidebar icon size" pop-up button `SidebarIconSizePicker`; CR-W14-56); report a bundle's processes, activation policies (`NSRunningApplication`; a `.regular` process is an app-switcher entry), LaunchServices types (`lsappinfo`), windows and status items (`CGWindowListCopyWindowInfo`), menu-bar ownership and frontmost application (`NSWorkspace`) and Dock tiles (Accessibility on the Dock's items), once or sampled every 25 ms; open a bundle as Finder does; list Keychain and authentication dialog windows (`SecurityAgent`, `coreautha`, `UserNotificationCenter`) with their window numbers and texts, so a check counts only dialogs that appeared while it ran (`UserNotificationCenter` also draws other applications' privacy prompts, which stay until answered) and proves the census with a notice it shows itself; restore every changed setting. Every command has a deadline. |
| Interface access | Elements are found by role, subrole and visible text, never by position; actions are custom Accessibility actions (`Name:Reply`), buttons inside the element or items of its Options menu, in that order; the Return key is posted only when a reply field offers nothing else. Every read is bounded by a two-second messaging timeout. A tree walk is lazy (`TreeWalk`): it reads an element's children only when a search needs the next level and checks the command's deadline before every read of children and before handing out every element, and searches run over the walk itself (never over an array copied out of it), keeping from each element in the same pass whatever a later step needs; a search over a list read earlier (a walk's candidates, a process's windows) checks the deadline before every element too. So a search stops at the deadline and runs its predicate at most once after it, and a slow application keeps the driver past the deadline by at most that predicate's reads, each bounded by the timeout, and cannot delay the next request (the final `restoreAll` included); `TreeWalkTests` (FabricTestDriverTests, part of `unit`) prove it on a fake tree whose reads are slow. Controls are found by `AXIdentifier` where macOS gives one (macOS 27: `background-switch-<name>` in Login Items, `allow-notifications`, `notification-presence-notificationCenter`, `notification-presence-dektop` and `play-sounds-toggle` on an app's Notifications page), because both panes lay several rows out as siblings of one group; the label fallback accepts only an ancestor holding exactly one switch, so a label never picks a neighbour's switch. macOS 27 no longer lists menu-bar extras under `AXExtrasMenuBar` (the attribute is named but has no value) and draws each extra in a window no list reaches, so the clock, Control Center and Focus extras are found by hit-testing the right end of each screen's menu bar (`MenuExtras`) and matched by identifier (`com.apple.menuextra.clock`, `com.apple.menuextra.controlcenter`). Banners and the Notification Center history are drawn in the same `Notification Center` window on macOS 27: the history is that window while it shows the widgets' "Edit Widgets" button or the widget grid, banner lookups find nothing while it is shown (so a history that stayed open never passes for a banner) and history lookups search the window only then, and the clock is pressed again to close the history only while it is still shown, so a history something else closed is never reopened. The banner's Reply action answers an Accessibility error on macOS 27 although it opens the reply field, so a Reply counts as refused only when no field appears. Do Not Disturb is switched in Control Center's Focus list (the Focus module's "show details" action lists every Focus as a toggle named after it). `dumpTree` prints an application's tree (or the tree around a screen point) after opening a pane or pressing an extra, for finding the controls of an interface macOS changed. A missing row or page is reported `notFound` only when the pane shows its landmark texts; otherwise the command fails or times out. |
| Restoring | Each setting is read and journaled with its previous value in the machine-wide `~/Library/Application Support/Fabric Test Driver/settings-journal.jsonl` (the settings belong to the Mac, so every worktree and clone shares it and deleting `build/` cannot lose it; `status` reports its path, which the runner checks) before it is pressed, Focus included (the journal holds `off` or `doNotDisturb`; `setFocus` refuses while any other Focus is active, which is the owner's and never switched, and `readFocus` reports which Focus is active so a check can record that instead of failing), and nothing is pressed when the journal cannot be written; a journal line that does not decode is an error, never skipped. `restoreAll` puts the entries back newest first and reports each one: restored, dropped (its target is gone: no such background item or Notifications page in a loaded pane, logged) or remaining (stays journaled, with the reason). Every platform check runs inside `SettingsGuard`, which refuses to start the check while an entry cannot be restored and, after the check whatever its outcome, restores and fails the check for every entry that remains; suites that change settings also restore in `deinit`, before their teardown unregisters the job. The runner restores before the suite (refusing the run, with every remaining entry named, when it cannot) and after it, and a remaining entry then fails the run with a non-zero exit status, so a crashed run is repaired by the next and a failed restore is never silent; a run refused for a missing grant still names every journaled setting as a failure. The runner holds a machine-wide run lock (beside the journal) from before it assembles the driver until the driver has quit, so two platform runs never change settings at once. The exceptions are the two permission decisions macOS cannot forget: the scratch identifier's Allow, answered once per Mac, and PN-M8's own identifier (PN 4.2). System Settings and Control Center are closed after every command that opened them. |
| Screen Recording and the screen | `status` (and `hello`) reports `screenRecording` (`CGPreflightScreenCaptureAccess`, never a prompt) with its one-time step beside `accessibility`, and `screen` (`locked` while the session dictionary's `CGSSessionScreenIsLocked` is true or the session is not on the console). Every interface step and `capture` answers `screenLocked(instruction:)` at once on a locked screen, so nothing times out behind a lock screen; the runner refuses a platform run with a screen-locked reason and holds `caffeinate -d -i -w <runner>` for the run (CR-W14-52). |
| Capture | `capture(windowNumber:path:)` captures one window, alone (`SCContentFilter(desktopIndependentWindow:)`), at the display's scale with ScreenCaptureKit and writes a PNG, answering `captured` with the pixel size, scale and window frame; without the grant it answers `screenRecordingNotGranted(instruction:)`. Waits are on ScreenCaptureKit's answers within the request's deadline. Used by `GlassScreenCheck` (DESIGN.md 2.9.11) on W14.16's probe shell, W14.3's production window and W14.15. |
| Unsafe | `AXUIElementCopyAttributeValue`, `AXUIElementCopyActionNames`, `AXUIElementCopyAttributeNames` and `AXUIElementCopyElementAtPosition` return through out-pointers, so their calls and the narrowing of a `CFTypeRef` to `AXUIElement` live in one island file, `Sources/FabricTestDriver/Accessibility/AccessibilityCalls.swift` (backbone 1.6, CR-W0-10). |


#### 1.13.8 Rigs: `HostRig`, `ProcessRig` and the timeline

The system suites run hosts in process on `HostRig` (docs/TESTING.md 2
"Processes") and, only for what a process boundary shows, as real `FabricHost`
processes on `ProcessRig` (`Tests/FabricSystemTests/Rig/Support`).

`HostRig` (CR-W13-97, CR-W13-104, CR-W13-107) composes several production hosts
(`launch(.app)`, `launch(.agent)`) on one root in the test process. Its server
is a `MemoryHomeserver` on a manual clock of its own with `ServerModel`'s
stateful routes, and its counterparts are `InProcessPeer`s; it starts no
tuwunel and no proxy and opens no socket, so every member's request goes
through the one `RigWire` and is a tracked wait of the member that sent it.
Each member has a stand-in pid, the rig's signal bus, the rig's holder probe
(the app's), manual clocks of its own (`--clock manual`) and a crash scope
bound to the rig's root; members share the root's files and their role locks
exclude each other as processes' do. A member can be paused at a crash point
and abandoned (`RigHost.abandon()`: a simulated kill, every later point fails
and its locks are released at that instant, and the server closes the requests
it had parked). `RigTime` moves the members'
clocks and the server's as one discrete-event timeline: `advance(by:)` moves
every clock to the earliest deadline among them, wakes that one sleeper,
settles everything and repeats (the server first on a tie, then members in
launch order; `.reverse` the other way); `sleepMachine(for:)` moves the
members' continuous clocks while the server runs on; a paused member's
wakeups are held until it resumes. `settle()` returns once every member and
the server are quiescent at one moment and the rest rule holds (CR-W13-168): a
member is settled while its requests are on the wire, so each member's
exchanges on the wire (`net.inFlight`) must be exactly the requests the server
holds of it, counted by the member's `MemoryTransport` from the server's
receipt of a request to its reply (`heldByServers`, `RigHost.exchanges`).
Both sides act on the task that hands a request over or answers it, so nothing
is in transit at rest; a difference is a request FabricNet started that never
reached the server, or an answer that never reached FabricNet, and the settle
(or the advance it belongs to) throws `RigFailure.exchangesUnmatched` naming
each such member. A member's own settle (`RigHost.settle()`, which `abandon()`
and `bringToEnd(.leave)` use, and `HostPair`'s `present(on:)` before it moves
the member's clock and its settle around a cut) holds the rule for that member
alone, once the member and the server's activity are quiet and while the
member's activity reading stays the same: other members and the server's clock
may act beside it, and an answer handed back on their task leaves FabricNet's
count before the wire's (`MemoryTransport` lets a request go only once
FabricNet heard its reply), so only more on the member's wire than the server
holds is a breach. The rig checks itself: once a settle
or an advance returned, nothing may happen until the next stimulus the rig
sees (its own entry points, and every answer, update or peer request the
server reports through `observeStimuli` before it acts); a request on the
wire, a crash point reached or a task that ran before one is a
`RigSettleViolation`, and from then on every settle, advance and the teardown
fail with `RigFailure.activityAfterSettle`, since it shows a wait the
activity does not track, never a reason to settle again (`HostRigTests`,
`RigTimeTests`).

The line tests of one host (FabricHostTests) hold the same rest rule: a
composed host (`ComposedHost`) and a rig member (`MemberRig`) keep the
`MemoryTransport` their coordinator sends through, and these rests compare the
host's `net.inFlight` with that transport's `heldByServers`: a `settle` or
`advanceClock` line that answered `ok` (`RunningHost.send`,
`StartedMember.send`), a settle or advance through `ComposedHost.quiescence`,
a quit (`RunningHost.quit()`) and the settle after a quit a test drives itself
(`ComposedHost.settleAfterQuit`, `StartedMember.settleAfterQuit`); a
difference records an issue at the test's call, or throws
`ComposedHostFailure.exchangesUnmatched` from `ComposedQuiescence`
(`HostRestRule`, `HostRestRuleTests`; CR-W13-168). The crash matrices' Mac
holds it at every round of a process's settle and of its quit, over every
process of the incarnation (`LifecycleProcess.settle(until:)`, `quit()`,
`LifecycleFailure.exchangesUnmatched`). These, HostRig's rests above and the
app scene's waits (1.13.5) are the rests the rule covers (CR-W13-168's closed
list); a clock a test moves straight on `ManualTimeSource`, or an activity it
awaits straight on `Activity.quiescent()`, is checked only at the next of
them, and the fixtures over tuwunel or nio rest beside a real socket, which
only the process rig's timeline compares.

A
`ProcessRig` takes a `ServerFarm` tenant of the test's configuration (for a
configuration the farm refuses to share, the large account's prebuilt database
of the ES-B18/B19 and BB-A22 report suites, `OwnedServerProcessRig` runs the
same rig over a server of its own, whose listeners forward every token) and
runs at most three hosts at once (one that quit or was killed no longer
counts), each with `--clock manual --signals relay`, the rig's
shared epoch (`--clock-epoch`: the epoch plus the rig's time at the host's
launch, so every host's receipts compare as one machine's) and a listener of
its own on the tenant (virtual clock, virtual long polls) that every request of
the host goes through (`--homeserver`). One `Timeline`
(`Sources/FabricTestHarness/Time`) holds the hosts and their listeners:

- `settle()` repeats rounds until one shows every running host settled with
  exactly as many exchanges in flight as its listener holds open and not
  abandoned, every open one parked (`await_parked`), the listener's `open`,
  `parked`, `abandoned` and `received` unchanged across the round, and no signal a host posted (its `signal`
  events) left to deliver to the other hosts of its root (`signal` lines). A
  request on its way to the listener or an answer on its way to the host makes
  the two sides disagree; either ends without a clock moving, so the next round
  reads both again, and an answer tuwunel gives a parked long poll between two
  advances is consumed before any clock moves. A listener counts a virtual long
  poll as parked only while tuwunel's last empty answer to it was built after
  every write the tenant's listeners carried or the test noted (1.13.3,
  CR-W13-165), and `settle()` begins by noting a write at every running host's
  listener (`noteWrite`), so every parked poll asks tuwunel again for what the
  test wrote straight at it (a message bob sends) before the first round reads
  it. So once a settle returns, the news of every write made before it was
  consumed, and a poll parked then is answered only by a later act: a write the
  test makes, whose answer a test may wait for at the listener (`finishedLog`)
  and the next settle consumes, or the next advance. An advance notes once, at
  its start; its steps' settles do not, as the test does nothing meanwhile. Not
  seen: a counterpart that writes on its own while a settle runs, and a presence
  refresh tuwunel makes at a `/sync` of the listener's own once the user's
  presence is 30 s old in real time (1.13.3), which reaches only a host whose
  filter keeps presence (the app; never the agent). A parked request its host
  cancelled (a yield cancels a byte-less long poll) counts on
  neither side: the host no longer has it on the wire and the listener counts
  it abandoned until its own timer ends it, so the handover settles at once.
- `advance(by:)` steps to each earliest deadline among the running hosts and
  their listeners: the hosts move to one millisecond before the step's instant,
  the listeners to it (the server's timers there run first, and their answers
  are consumed), then the hosts the last millisecond, with a settle after each
  move. `sleepMachine(for:)` steps the same way on the hosts' continuous clocks
  only, bounded by continuous deadlines, while the listeners move as the
  server's time passes.
- A host whose next deadline comes before every other host's and listener's
  advances alone (`advanceClock` with `untilOutside`, PN 4.4) with its
  listener frozen, up to one millisecond before the next other deadline or the
  end; it stops after the first wake that changed its exchanges on the wire or
  posted a signal, every other clock moves to the instant it reached, and only
  then does its listener thaw, so the request it started meets a listener at
  its own instant. A host that polls a lock every second through two hours
  costs two lines instead of 7,200 steps.
- A host the test stops (`SIGSTOP`) is neither settled nor advanced until it is
  resumed: its clocks stand still, the signals posted to it wait, and its
  listener moves with the others. A host whose process ended is left out; its
  listener keeps moving, so the requests it left parked end on its clock.

Each rig writes a non-gating launch-phase report,
`<run folder>/reports/process-rig/<tenant tag>.json`: each host's real time
from spawn to `ready` and from `ready` to the first `owning` event a wait
returned (`Stopwatch`), and the timeline's settles, rounds, transits, steps,
lone advances and relayed signals, never gating. The system suite takes no
`.reservedServerSlots` trait (CR-W13-109).

The settle protocol in one line: a `ProcessRig` is settled when each host's
`exchangesInFlight` equals the requests its listener holds open and parked on
the virtual clock (a virtual long poll only while tuwunel's last empty answer
to it was built after every write counted so far, the writes the test made
straight at tuwunel noted at the settle's start) and nothing moved across a
round. A response tuwunel
delivers is a stimulus like a test's action: the timeline consumes it before
any clock moves, so no deadline fires while a real answer is on its way. This
is the rest rule of the in-process rigs (CR-W13-168) on a wire with a socket in
it: a host's coordinator hands each request to URL loading on the calling task
before the caller parks (BB 3.7), so a host that answered `settle` has started
every exchange it counts, and a difference from its listener is a request or an
answer in the socket, which ends on its own. The timeline therefore does not
fail on a difference: it reads both sides again, round after round, because a
bound on a real socket would need real time, which no test waits on. A
difference that never closes (a request that never reaches the socket) leaves
the settle reading again until the runner's no-progress watchdog stops the run,
and the watchdog's report names the waits still pending then (1.13.6 step 4c).
The in-process rigs, with nothing in between, fail at once instead.

#### 1.13.9 Interface tests

Interface tests (FabricUITests, FabricAppRoleTests; docs/TESTING.md 2 "UI",
CR-W13-41) run in process with no run loop of their own and no WindowServer
dependence:

- Windows are created with `defer: true` and never ordered front. Panels,
  popups and sheets take `SurfacePresentation.offscreen(SurfaceRecorder)`,
  which records each show, hide and sheet; a test reads the recorder, never a
  window's `isVisible`, `NSApp.windows` or `NSPasteboard.general` (1.13.5).
- Layout is explicit (`layoutSubtreeIfNeeded`), and frames come from a
  hand-driven `FrameSource`, so frames are counted rather than timed
  (`FrameSchedulerTests`).
- Time is one `ManualTimeSource`; the wire is a held transport or
  `MemoryHomeserver`, whose requests park until the test answers; models
  expose settle hooks (1.13.5), so a test asserts once the model settled.
- Renders use an explicit pixel size, scale 2 and sRGB, independent of the
  attached displays (`GalleryRenderer`), and write files only when
  `FABRIC_DESIGN_RENDERS` is set.
- Each test meets docs/TESTING.md rule 6's target for its class, measured
  only by `scripts/test.sh cost`. Lint L26 (backbone 1.7, CR-W13-119) refuses
  window-server calls in all test code outside the opt-in suites
  (`Tests/Platform/`, `Tests/XCUI/` and the GUI driver
  `Sources/FabricTestDriver/`), not only in UI and app-role tests.

---

## 2. Failure-mode defenses

### 2.1 Critical modes in scope

Tests named here are Swift Testing functions in the target shown (I
integration, X interop, S system, U unit or UI); counterparts in section 4. An
ES-B row named as a test here or in 2.2 and 2.3 stands for its gating count in
1.10 ("Protected by"); its scenario's figure goes to the release report and
fails no test (CR-W13-26).

| Mode | Failure | Fabric mechanism (impossible by construction because ...) | Why Element's fix did not hold, and why this does | Regression test |
|------|---------|-----------------------------------------------------------|---------------------------------------------------|-----------------|
| C51 | Must-succeed work not retried; never-succeed work loops | Side effects are reachable only from intent steps (backbone 4.1); `RequestSender.read` accepts only `ReadEndpoint`, so dedup and coordinator retries cannot apply to side effects; per-server breakers and the negative cache sit in front of every request, and EI asks the breaker before batching a server's users. | Element chose retry behaviour per feature and fixed storms one by one (persistent to-device queue on web only, loop suppression in rust-sdk). Here no request path exists outside the coordinator and the intent engine, and the breaker is in the admission path, not in a feature. | X `deadRemoteServerYieldsAtMostTwoKeyQueriesPerTenMinutes` (proxy fails one server in `failures`); I `thumbnailAnswering500IsRequestedAtMostFiveTimesPerHour`; DC/EI's `sendToDeviceRetriesWithSameTransactionId` |
| C52 | Sync loop stalls silently | Every long poll has a first-byte deadline of timeout + 15 s and every computed request one that covers server compute (`TimeoutProfile.longPoll`, `.computed`, E10); wake and real path transitions bump the network epoch, which cancels every request that has received no byte, whatever its profile, and flushes connections, but never a response that is arriving; a long poll that missed its first byte is repeated as a long poll with a longer deadline, never relabelled as server work, so a black-holed request is recovered at the next interface change (1.2.1, 1.3.7); received bytes are reported as liveness; every outcome is a typed `NetworkFailure` handed back to the supervised loop (backbone 6.4); connectivity UI is driven only by connectivity failures and the path. | Element added keep-alives and restart-on-foreground, but had no deadline and no epoch, and a misclassified error could end the loop. Here no request can wait longer than its profile, no failure type ends a loop, and nothing cuts a flowing response. | S BB-A21, A24; I `wakeCancelsBlackHoledLongPollAndReissuesWithinOneSecond`; I `errorSequence503HtmlRateLimitMalformedJsonKeepsSyncing`; I `epochChangeDuringAFlowingBodyNeverRestartsIt`; I `interfaceChangeReissuesByteLessComputedRequestAtOnce`; I `wakeCancelsComputedRequestIssuedBeforeSleep`; DC `blackHoledLongPollThenInterfaceChangeReissuesWithinTwoSeconds` (DC 18.3) |
| C53 | Catch-up after sleep loses or garbles history | ES side: catch-up commits are applied once per frame (BB-A8); gap items are explicit timeline rows with fill state; view freshness shows `catchingUp`; reads re-arm on the wake epoch. DC owns gaps and positions. | Element's accumulator concatenated across gaps and UIs replayed per event. Here the UI renders DC's persisted gaps and cannot concatenate, and catch-up is one coalesced application. | I `catchUpOf500MessagesShowsLatestWithGapThenFillsInOrder` (with DC) |
| C54 | Offline queue loses, duplicates, reorders | ES side: echoes render from the in-memory submission, then the inbox row, then the outgoing projection under one transaction-ID identity; the composer's document is retained in memory until the inbox commit returns and restored on failure; a parked head renders Retry and Cancel. DC owns lanes, txn IDs and the import tombstone. | Element kept pending events in view memory and cleared the composer at submit without a durable row behind it. Here the text exists in the composer, in the submission awaiting its commit, or in a power-safe row at every instant. | S BB-A11; I A15; U `composerKeepsTextWhenInboxReportsDiskFull` |
| C55 | Probes and parallel connections consume the device stream | Capability detection uses only `getVersions`, `getCapabilities`, `getAuthMetadata`, `getConfigAuthed` (reads with no stream effect); the sync rate class admits one request per account and only the owner's `SyncEngine` (constructible only from a writer) issues `/sync`. | Element's feature probe started a proxy sync; locks were added per platform. Here there is no code path that sends `/sync` without ownership. | S BB-A6; S `nonOwnerProcessIssuesNoSyncRequests` (a relay attributes every `/sync` of the token, with or without `since`, to the process holding its connection; CR-W10-8) |
| C56 | Secure storage unreadable treated as logged out | `CredentialRead.unavailable` makes requests wait and the UI shows `credentialsUnavailable` with no sign-in action; only EI's definitive states reach `softLoggedOut` or `deviceRevoked`. | Element mapped a locked keyring to "no session". Here "unavailable" is a distinct case all the way to the view model. | U `unreadableSealingKeyOnManualCustodyShowsWaitingStateWithoutSignIn` (an in-memory Keychain refusing interaction, then answering; its deadlines on a manual clock); EI's tests |
| C57 | Refresh races reuse a consumed refresh token | Requests carry the credential generation; only the owner refreshes; a 401 for an older generation retries with the current token without refreshing; `inFlight` committed before the refresh and replayed first by the next owner; the new pair is persisted in the account store before first use; refresh requests wait for a stable path (1.3.7, 1.4.4). | rust-sdk added a cross-process lock and token hash after the fact; idle processes still missed rotations. Here a reader cannot refresh at all, the coordinator cannot reuse a stale token because the generation travels with the request, and a refresh interrupted by a kill is replayed inside the grace window. | S `concurrentTokenRejectionsInAppAndAgentCauseOneRefresh` (OAuth, short TTL, 20 cycles, injected 503 and dropped refresh response); S `killBetweenTokenResponseAndPersistNeverDeletesData` (grace 15 s and 0); EI's `proactiveRefreshFiresInTheAgentMemberAfterTheHandoverAtHalfLife` |
| C58 | Transient failures end the session; startup needs auth metadata | The classifier maps transport, timeout, 5xx and HTML failures of the token endpoint to transient classes and `retryLater`; only `invalid_grant` or `M_UNKNOWN_TOKEN` after a re-read, a refresh attempt and EI's `whoami` confirmation ends a session; `HomeserverProfile` and auth metadata are persisted; launch makes no request before the first frame. | Element patched each path (lazy refresher, offline startup) with no classification layer, so each new path regressed. Here classification is one pure function every request passes through. | S `offlineLaunchPastTokenLifetimeKeepsSessionAndDevice`; I `tokenEndpoint503Html502AndResetNeverEndSession`; I `softLogoutTrueShowsReauthenticationWithDataKept` |
| C59 | Destructive auto-recovery | `SessionPresentation` has no state that deletes; removal and "Clear Media Cache" are separate confirmed actions, the only constructors of `DestructiveConsent` in ES (lint L5); dismissing a sheet constructs nothing. | Element wiped by default because it had no per-component repair. Here deletion cannot be reached without the type. | S BB-A10; U `dismissingTheRevokedDeviceSheetOnManualCustodyDeletesNothing` (store and secret bytes identical) |
| C74 | Decryption storms on the wrong thread | ES never decrypts: view models read decrypted rows persisted by the owner (backbone 3.4); pages are one query per view update; the first frame performs no decryption; bulk re-decryption reaches the UI as coalesced change records. EI owns decryption order and the session index. | Element decrypted in UI-adjacent code at launch to build previews. Here decryption APIs take `inout WriteTransaction`, which no UI type can obtain (backbone 3.4), and previews are persisted summaries. | U `LaunchPathTests/firstFrameMakesZeroRequestsAndZeroDecryptCalls` (zero requests and zero decryption results before the first frame); ES-B5's counts, with `app.typing` (10,000 members, 50 sends/s in another room) as its report |
| C75 | Request storms and feedback loops | Single flight, negative cache, breakers, per-operation rate-limit pauses and the connectivity gate are admission steps every request passes; observable models publish only on change; offline pagination waits at the gate; media retries are budgeted per resource. | Element fixed each storm locally (no-op emits, server-side restoration of `failures`). Here the defenses are properties of the only request path. | S `IdleRequestsSystemTests/idleRequestsAreExactlyOneLongPollPerPeriod` (ES-B12); I `offlineScrollIssuesNoPaginationRequests`; I thumbnail and key-query tests of C51 |
| C76 | Stop-the-world snapshot saves | The main actor never persists; ES's only writes are drafts and scroll anchors (small rows, debounced, off-main, `ui.sqlite`); DC persists each batch in one transaction. | Element serialised whole-account blobs on the main thread. Here no ES type can reach SQLite from the main actor (G5, actor APIs). | ES-B4, ES-B5; backbone 6.2's main-actor read counts and the composer's draft-store counts (`ComposerVolumeTests/keystrokeMakesAtMostOneLayoutPassAndNoMainActorStoreRead`, CR-W13-141); BB-A8 |
| C77 | Memory proportional to the account | View models hold pages (room summaries of about 1 KB each, timeline windows of at most 400 items); caches are byte-capped LRUs; no per-room model objects exist. | Element kept a replica of the account in memory; lazy loading never bounded the working set. Here the database is the model (BB ES-B1) and every in-memory structure has a cap. | ES-B13; U `closingTwelveTimelinesReleasesEveryModelAndKeepsEachCacheAtItsRoomBound`, `idleListAndTimelineHoldOnePageEachForAnAccountThreeTimesLarger` (CR-W13-85); `ClosedTimelineReleaseCompositionTests` (a quit window frees its timeline controller, the timeline it showed and the session's media sources with no tracked task alive; another room opened frees the closed room's timeline and runs as many model tasks as before), `TimelineRowOwnershipTests`, `MediaSourceLifetimeTests` and `RoomAvatarLifetimeTests` (CR-W13-170) |
| C78 | Timeline and media work proportional to history | Rows are O(visible) with cell reuse; media interest is released beyond 4 screens; images decode at display size; waveforms come only from event data. | Element decoded every voice tile and kept loaded timelines. Here a row that is not near the viewport has no media interest at all. | ES-B14's count (`InlineImageTests/inlineImageInterestFollowsTheRowsInTheTableWhileScrolling`); `app.mediaScroll` (2,000 voice messages and 2,000 photos) is its report (ES-S4); no interest or media read outlives its window or session: `MediaSourceLifetimeTests`, `RoomAvatarLifetimeTests` and `ClosedTimelineReleaseCompositionTests/quittingAWindowThatShowedARoomFreesItsTimelineAndLeavesNoTaskAlive` (CR-W13-170) |
| C79 | Disk full fatal, silent or destructive | ES side: an inbox write failure keeps composer text; media-cache write failures are `MediaFailure.storage` placeholders isolated from the store; the storage banner renders `StorageHealth`. | Element's write failures were swallowed or wiped data. Here the cache is separate from the store and its failures are typed. | S BB-A10; I `mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact` (64 MB image) |
| C80 | Notification process leaks until killed | The agent role is the same executable, so the subset is enforced in three layers (1.1): its entry point's closure excludes every ES UI, layout, media and WebRTC target (G3, manifest-checked) and `main.swift` only dispatches (lint L15); nothing constructs ES components outside a composition root, which the agent role never runs; the real bundle's class and thread censuses gate it, and its footprint and dirty memory are report figures from it (docs/TESTING.md rule 3; BB CR-W13-94, CR-W13-136), which decide the plug-in fallback only if they exceed their targets (1.12.1). In the agent role FabricNet holds no URL cache, creates no transfer session unless it resumes an upload, and its maps are bounded (4,096-entry negative cache; single-flight entries die with their requests). | Element's extensions shared app SDK code and leaked per push. Here the agent role's code is a strict subset chosen by the manifest and the dispatcher, and the shared binary is measured, not assumed. | BB-A20, BB-A28; PN-P7 `AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp` (class and thread censuses; also ES-S6 of 4.3), with the footprint and dirty memory as the report `AgentBundleGuiReportTests/headlessRoleFootprintReport`; the resource census over handovers, `HandoverResidueSystemTests/handoversLeaveNoResidue` (PN-S28), and over simulated hours, `IdleResidueSystemTests/idleHoursLeaveNoResidue` (PN-S28c), with the agent's footprint over hours as PN-S28b's report (`AgentSoakGuiReportTests`) |
| C81 | Startup hangs with no escape | The UI never waits on the network or on ownership; launch states are rendered with actions; a store that cannot open is an error state; no host other than the account's homeserver, identity server and issuer is contacted. | Element's linear startup waited on default servers and swallowed errors. Here the first frame depends on a local query only. | S PN's launch fault matrix; ES asserts the rendered surface in each case |
| C82 | Initial sync killed by total-duration timeouts | `TimeoutProfile` has no total deadline of its own: long polls bound the first byte by the server timeout, computed requests by a deadline that covers server compute (120 s doubling to 15 minutes), transfers bound idle time; the watchdog counts received bytes; DC commits initial sync in chunks and segments. The one total bound (`ResponseBounds`, against a server that trickles an answer for ever, hostile-input audit A11) is the first-byte deadline plus the time the largest answer the request accepts takes at 20 KiB/s, so it never cuts an answer that flows at 20 KB/s or faster. | Element's SDK aborted responses mid-download, and its deadlines assumed the server answers fast. Here no deadline cuts a response that is computing or flowing at the slowest supported rate; only a network epoch or a yield cancels a request that has no byte yet, and the request is reissued at once (1.3.7). | I `virtualThrottleInitialSyncCompletesWithNoAbortedRequest` (every chunk `/sync` throttled to 2,000 B/s on the proxy's virtual clock, kilobytes of bulk state under a lowered `SegmentBudget` and `SpillThreshold`, the coordinator's clock moving 20 s per step received, so a chunk flows past its first-byte and idle deadlines together); BB-A24 (first byte after 90 s); I `interfaceChangeReissuesByteLessComputedRequestAtOnce`; ES-B18 on a seeded large account |
| C83 | Cold launch does O(account) work | The first frame is one reader query of 200 summary rows plus the selected room's cached window; no request, decryption, Keychain prompt, WebRTC factory or SwiftUI view precedes it. | Element replayed whole-account state. Here the launch path is fixed by 1.9 and gated by ES-B1's counts. | U `LaunchPathTests/firstFrameMakesZeroRequestsAndZeroDecryptCalls` and ES-B1's other counts; `app.coldLaunch` reports the time (ES-S4) |
| C84 | Blocking migrations at launch | ES renders DC's deferred-job progress in Settings and a non-blocking banner; the app stays interactive. DC owns the schema steps. | Element ran migrations before UI. Here migrations are jobs after the first frame. | I `uiStaysInteractiveDuringDeferredMigrationJob` |
| C91 | Uploads outside the durable queue | `MediaPreparer` stages files, as ciphertext only, before the command; upload stages are DC intent steps using `TransferSender` with known `Content-Length`, idle-only timeouts, size preflight and progress; cancellation at every stage; thumbnail failure never changes the kind. | Element's uploads were owned by views and timed out by duration; the Content-Length bug recurred in 2026. Here the upload path has one implementation and it streams from a file. | I `killDuringEncryptedVideoUploadSendsExactlyOnce` (2 MB; the proxy forwards the first upload and holds its answer, and the owner is killed once the hold is there; the upload goes up exactly twice and the event once); I `cancelMidUploadSendsNoEventAndEmptiesQueue`; I `fileAboveUploadLimitFailsBeforeAnyTransfer` (with sync off, the first terminal phase is `blocked(fileTooLarge)` and the proxy logs no media or send request); I `stagedMediaIsNeverPlaintextOnDisk` (encrypted and unencrypted room sends with a marker byte pattern in the file: no file under the account directory or the cache ever contains it; nio decrypts the encrypted one, downloads the plain one byte-identical) |
| C92 | Several media URL builders | `MediaLocator` is the only builder (lint ES1); it chooses authenticated endpoints when the server advertises v1.11 or later; tokens go only into the header; cross-origin redirects drop the header; other processes receive local files. | Element migrated each surface separately and relied on a service worker. Here there is one file to migrate. | I `everyMediaSurfaceUsesAuthenticatedEndpoints` (tuwunel with legacy media disabled; proxy sees no `/_matrix/media/v3` or `r0` read; timeline, gallery, avatars, Quick Look, drag-out, previews) |
| C93 | Untrusted metadata crashes or breaks layout | `DeclaredSize`, `DeclaredByteCount`, `DeclaredDuration` keep invalid apart from valid; layout reserves clamped space; thumbnail sizes are enum buckets; height corrections use the anchored update. | Element validated per crash and its space reservation regressed. Here no numeric field reaches layout or the API unvalidated, by type. | I `malformedMediaInfoCorpusRendersWithoutCrashAndKeepsAnchor` (nio corpus: string size, 100000 width, negative, float, missing, zero, swapped, contradicting thumbnail) |
| C94 | Media path decides encryption separately | The preparer never decides encryption; DC's single send kind asks EI's `EncryptionService`, which waits on unknown state. | Element's image path read the algorithm before it was stored. Here there is one decision for every content type. | I `imageSentWhileEncryptionTurnsOnMidPreparationIsEncrypted` (proxy sees only `m.room.encrypted`) |
| C97 | Poison events crash the room | Decoding (DC) and every ES stage are total; failures become unsupported rows; ranges are grapheme-snapped on one string instance; fuzzing runs on every test run. | Element shipped a hotfix per crash. Here the row pipeline has no partial function. | U fuzz targets (1.7.9); U `everyEventOfATwoHundredEventPoisonCorpusBuildsTheOneRowItsFamilyCallsFor` (the seeded corpus through the row builder); UI `everyEventOfAThreeHundredEventPoisonCorpusRendersAsOneLabelledRowOfItsKindScrollingToTheStart` (the corpus stored directly, the production timeline view scrolled end to end) |
| C98 | User text re-scanned by templates or Markdown | `L10nFormatter` is single-pass; no backtracking regex on user text; Markdown applies visibly as shortcuts; a send-time check falls back to the literal text when the produced HTML's visible text differs. | Element patched each engine. Here no engine re-scans user text, and what is sent is what is shown. | U `adversarialComposerCorpusSendsVisibleText` (nio verifies `body`: `%(message)s`, `[a]:[b]`, `<client>`, `$5 and $10`, `$$x$$`, 100 KB of `((((`); the one exception to "what is sent is what is shown" is a spoiler, whose `body` is the spec's `[Spoiler]` fallback (1.7.6; `spoilerBodyIsTheFallbackForAnIndependentClient`) |
| C99 | OS secret-store failures read as no secret | Same mechanism as C56; the agent backs off on `denied`. | As C56. | U `keychainDeniedInAgentBacksOffWithoutPrompting` |
| C100 | Single-instance and ownership locks hang or race | ES renders `OwnershipState`; a duplicate UI-role instance hands activation to the running UI, adopts `.accessory`, posts `activationRequested` and exits without a window, forwarding no URL (backbone 3.3, PN 1.8.7). | Element used wall-clock leases. Here the kernel lock and fence are the backbone's. | S BB-A2, A3; S `secondAutomatedLaunchSignalsFirstAndExitsWithoutWindow`, `userOpenKeepsTheForegroundAfterTheFirstFrame` |
| C101 | Credentials and crypto split | EI binds them; ES's sign-in flow offers a new login without reusing the old device ID when EI reports an orphan. | As EI. | EI's tests; U `orphanedStoreOffersFreshSignIn` |
| C102 | Screen readers cannot use the timeline | AppKit row elements with labels, link children, custom actions and rotors; summarised receipts; rate-limited announcements; list reorders frozen while the list has keyboard focus (reached only by the keyboard, since a click never focuses the list) or accessibility focus; accessibility focus re-posted to the same item after window shifts; SwiftUI limited to standard controls with labels (lint ES4); in-process audit (E8) that also mutates data while focus is set. | Element fixed views after reports and regressed on refactors. Here the audit runs on every test run over real views, including under live updates. | U `accessibilityAuditFindsLabelsAndActionsOnEveryRow`; U `messageFloodStaysWithinAnnouncementLimit`; U `focusedRowSurvivesReorderAndWindowShift`; U `keyboardFocusedRoomRowHoldsItsPlaceUntilTheListIsUpdated`; U `mouseSelectedRoomKeepsListUnfrozenAndReorders`; optional gui-automation `swiftUIFormsPassAccessibilityAudit` |
| C103 | IME composition broken | Composer rule 1: while text is marked, no command is interpreted and no text mutated; reactions run after commit. | Every Element composer rewrite reintroduced IME bugs because the editor owned the document. Here `NSTextStorage` is the document. | U `imeCompositionIsNeverSentOrTransformed` (Japanese, Korean jamo ending with Return, pinyin candidates, dead-key acute plus e, accent-picker replacement range) |
| C104 | Broken translations crash features | Typed `L10n` per key, base fallback, a formatter that cannot throw, placeholder checks for every locale, the same strings in the agent through `FabricStrings`. | Element accepted translations without validation. Here a bad translation degrades to the base string, never to a missing notification. | U `everyLocaleFormatsEveryKeyWithMatchingPlaceholders`; U `notificationStringsAreNonEmptyInEveryLocale` |
| C105 | Locale-sensitive operations on protocol data | Endpoint paths and queries are built by FabricAPI with FabricJSON number formatting; locale APIs are forbidden outside Presentation and UI (L4). | Element fixed per bug. Here wire bytes cannot depend on the locale. | X BB-A18 under `tr_TR`, `ar_EG`, `fa_IR` |
| C106 | Incoming call ring missed or late | The call projection reduces the whole batch after decryption; to-device keys apply before room events; a late key re-runs the projection in its transaction; the records carry server age so PN's ring decider measures the lifetime in server time; per-item decoding and per-room savepoints keep other events' failures away from the call; PN posts the ring with Answer and Decline from whichever process owns sync. | Element rang from per-event handlers, missed context, dropped whole batches on one bad event, and depended on push timing. Here the ring is a projection of committed state, so it cannot be missed or ghosted by event order. | PN-S16 to PN-S20 (with PN, as PN's C106 row names them; run-17 S-CALLS), exact on the manual clock: U `RingLedgerTests/keyInsideTheGraceRingsBeforeTheBatchsMessages` (a held key, the ring before the batch's messages); I `RingMatrixTests/endedOrExpiredInvitesAddNoRing`; S `CallSystemTests/ringEndsAtOnceOnAnAnswerElsewhereOrAHangup`; S `CallSystemTests/callVersionVariantsAndUnstableNotifyTypes` |

### 2.2 Laws in scope

| Law | ES mechanism | Test |
|-----|--------------|------|
| 8 Explicit uncertainty, never destructive | `Knowledge` in `ServerFacts`; `Declared*` media metadata; `MediaEndpointGeneration.unknown`; connectivity `unknown` until an answer; `CallRecord.ageAtReceipt` as `Knowledge` (a missing age is never zero); `SessionPresentation` without destructive states | U `failedFactsRefreshNeverOverwritesKnownValues`; C59 tests |
| 9 Lenient, isolated parsing | Spec-optional response fields; error bodies parsed only when JSON; total rich-text pipeline; unsupported rows | U classification table tests; C97 tests |
| 11 Cost scales with the visible | O(visible) rows, bounded windows, page queries, display-size decoding, per-frame application | ES-B4, ES-B13, ES-B14 |
| 12 Main thread only draws | Builders, decoding, layout, parsing and network are `@concurrent` or actor-isolated; WebRTC work runs on its own threads; the structural fences of backbone 6.2 (actor and `@concurrent` APIs, G5, lint L7); the main-actor call counts and per-frame counts of backbone 6.2 fail tests | backbone 6.2's main-actor read counts (`CountingReader`, `GatedReader`) and the per-frame counts of the hand-driven frame source (`CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame`, `TimelineWorkTests`, CR-W13-141); G5, lint L7; ES-B4, ES-B5 |
| 13 One request coordinator | `URLSession` only in FabricNet (G5); all requests through `RequestSender` | lint L1, L4; C51 and C75 tests |
| 14 Monotonic time, server freshness | Breakers, pauses, deadlines, media retries on `ContinuousClock`; `Retry-After` dates against the response's `Date`; `Received.serverDate` is the source of `ServerInstant`; call records carry clamped age as evidence only; no `Date()` outside Presentation and UI (L4) | S `CallSystemTests/skewedLiveRingEndsAtItsLifetimeLessItsBoundedAge` (with PN, PN-S18); U `ClassifierTests/retryAfterHttpDateUsesServerDate` |
| 15 Surface every failure | `SessionPresentation`, health banners, typed media failures, call end reasons, `UIANextStep.unsupported` | U banner tests per health case |
| 18 Platform, one path per concern | `NSTextView`, `NSAccessibility`, `ASWebAuthenticationSession`, ImageIO, AVFoundation; one renderer, one locator, one coordinator, one preview policy | lint ES1 to ES4 |
| 19 Cancel stale work | Media interest cancellation; search sequence numbers; view-model jobs discarded when a newer `StoreVersion` arrived | U `staleQueryResultIsDiscarded` |
| 20 Every resource has an owner | View models own subscriptions (isolated `deinit`); media interest reference counts; call sessions own capture, power activity and track wrappers | U `endedCallReleasesCaptureAndPowerActivity` (fake engine and capture) |
| 21 Coalesce | `FrameScheduler`; fixed-size receipt and typing elements; progress at 10 Hz; badge at 1 Hz | BB-A8; U `receiptStreamDoesNotRelayoutRows` |
| 22 Budgets protected by counts | 1.10 | the counted test of each ES-B row; release report `scripts/bench.sh --report` |
| 23 Observability without secrets | 1.11 | BB-A17 with ES additions |
| 24 Safe strings and locales | `FabricStrings`, positional formatting, bidi isolation, L4 | C104, C105 tests |

### 2.3 Major modes of the ES domains

| Mode | Fabric mechanism | Test |
|------|------------------|------|
| N2 error misclassification | Classifier (1.3.4); connectivity model fed only by connectivity failures and the path; 3 s banner hysteresis | I `storageFaultDuringSyncKeepsConnectivityOnline`; I `html502ShowsServerErrorNotOffline` |
| N4 rate limits per call site | Rate-limit gate for every request, paused per operation as servers limit them; HTML 429 classified by status | I BB-A16; I `mediaCreateRateLimitedByTuwunelHonoursRetryAfter`; I `joinRateLimitDoesNotDelayMessageSends` (proxy answers 429 with `Retry-After: 30` to joins: messages and receipts in other rooms go out at once) |
| N6 slow or captive links | Idle and first-byte deadlines, and a total bound that a 20 KB/s flow of the largest accepted answer stays inside (`ResponseBounds`); 504 and 524 are `serverUnavailable`, retried | C82 test |
| N7 busy loops, wakeups | No sub-minute timers; one long poll per owner; backoff floor 1 s (backbone) | ES-B11, ES-B12 |
| N10 startup blocked on network | 1.9 | C83 tests |
| N11 network environment | System proxy settings, default TLS, `insecureLocal` only for local hosts, URLError codes preserved in `ConnectivityFailure` | I `integrationSuiteRunsThroughLocalHttpProxy`; U `publicHttpHomeserverIsRefused` |
| N12 server delivery failures | Missing optional fields tolerated (spec-minimum profile); `failures` absence handled by breakers; every request logged with status and timing | I spec-minimum profile run; C51 test |
| A5 soft logout broken | `softLoggedOut` offers every method for the same user and device; store and crypto reused | I `reauthenticationAfterSoftLogoutKeepsDeviceAndDecryptsHistory` (nio checks keys unchanged) |
| A6 OAuth fragility | Spec OAuth only; issuer opaque; no `openid`, no local-clock checks; `~Copyable` attempt; typed errors per stage | I `oauthLoginWithSkewedClockSucceeds`; I `duplicateCallbackExchangesCodeOnce`; I `authMetadata404FallsBackToPasswordFlow` |
| A7 post-login setup not retried | ES renders EI's persisted bootstrap checklist and agent registration state in Settings and banners | EI's tests; U banner tests |
| A8 logout incomplete | ES renders EI's journal progress; local completion without network; after logout no view model references the account (weak-reference check) | S `logoutWhileServerUnreachableCompletesLocally` (with EI) |
| A9 discovery failures | Spec discovery with typed problems, 30 s cancellable deadlines, no foreign hosts | I `wellKnownOnOtherPortIsFollowed`; I `slowVersionsWaitsAndSucceeds` |
| A10 UIA dead ends | `UIAPlanner` over every stage type with fallback pages; parked intents with `UIAProgress`; typed outcome | I `crossSigningResetUiaSurvivesKillAndCompletes` (with EI) |
| A11 tokens in logs or URLs | Header-only tokens (one file), lint ES2, unloggable types, audit | BB-A17 |
| A12 requests bypassing the client | `URLSession` only in FabricNet; media, TURN, OAuth through the coordinator | I `everyRequestToTuwunelCarriesAuthorizationExceptAllowlist` (proxy) |
| PERF-04 keystroke path | Composer rule 4 | ES-B5 |
| PERF-05 idle CPU | Display link only while pending; animation policy; no backdrop blur over scrolling content | ES-B11 |
| PERF-06 per-event UI fan-out | Per-frame application of coalesced records with stable-ID diffs | BB-A8 |
| PERF-07 N+1 queries | One reader hop per view-model update; DC's plan checks | U `viewModelUpdateUsesOneReaderTransaction` |
| PERF-08 hidden-event floods | Collapsed runs as single items; pagination targets visible items (DC) | ES-B3's counts (1.10); U `PaginationControllerTests/visibleGapPagesUntilEnoughRowsThenStops` (a `visibleGap` demand's requests, placed rows and rows that render); U `MembershipLineTests/removalsAndReasonsStandOutsideRuns` (joins fold into one collapsed run). A gap left open: no count test yet gives the pagination a page of events that render no row (`PageVisibility`) or folds hidden events into a run |
| PERF-09 crypto head-of-line | EI; ES sends never wait on other rooms (lanes) | EI's tests |
| PERF-10 blocking platform calls | No file, database, network, Keychain or UserNotifications call on the main actor | backbone 6.2's main-actor read counts (`TimelineWorkTests`, `CatchUpRoomListTests/catchUpAppliesAtMostOnceToTheUIPerFrame`, CR-W13-141); file, Keychain and UserNotifications calls fenced structurally (G5) |
| PERF-11 logging cost | Lazy `Logger` interpolation; one line per request; transitions only | U `retryLoopLogsTransitionsNotAttempts` |
| PERF-12 slow servers as frozen UI | Long operations are intents or jobs with progress; UI never awaits a request | I `slowJoinShowsProgressAndUiStaysResponsive` |
| PERF-13 unmeasured regressions | 1.10 | the counted test of each ES-B row; release report `scripts/bench.sh --report` |
| PERF-14 slow room switching | Same-frame acknowledgement, warm LRU, cold budget, stored anchors | ES-B2, ES-B3 |
| PERF-15 ephemeral data | Fixed-size receipt and typing elements; DC's latest-value maps | U `receiptStreamDoesNotRelayoutRows` |
| MEM-03 leaks over uptime | Owned subscriptions, interest reference counts, sessions released on `ended`; rows that never own their controller or an account's source, and media reads that never hold their source (1.8.4, 1.8.5) | U `ClosedTimelineReleaseCompositionTests` (the production composition, by weak references and the clock's live tasks: a quit window that showed a room with an avatar, an image row and a custom emote frees its timeline controller, that room's timeline and the session's three media sources with no tracked task alive; opening another room frees the closed room's timeline and leaves exactly as many model tasks as before), `TimelineRowOwnershipTests` (a configured row view keeps no hold on its handler; a controller showing rows goes with its window), `MediaSourceLifetimeTests` and `RoomAvatarLifetimeTests` (a media source whose owners let go is freed with its read, which gives its subscription back; a timeline let go with its window, the timeline's inline images and a room row let go give back their interest; a room row keeps no hold on its avatar source) (CR-W13-170); `closingTwelveTimelinesReleasesEveryModelAndKeepsEachCacheAtItsRoomBound` |
| MEM-05 whole files in memory | Streaming transfers and chunked decryption | ES-B15 |
| MEM-06 unbounded disk | Pool budgets, LRU eviction, separate cache directory, Clear Media Cache | U `MediaCacheTests/poolOverItsCapEvictsLeastRecentlyUsedToEightyPercent` (bytes per pool, a count) |
| MEM-07 unbounded catch-up memory | Per-frame application; pages, not batches, reach the UI | BB-A8 |
| MEM-09 rare-path allocations | Log export streams (PN); paste above 64 KiB offered as a file | U `largePasteOffersFileInsteadOfInserting` |
| MEM-11 uncosted decoded caches | Byte-costed caches with pressure purges; no full-resolution timeline decodes | U `MediaCacheTests/decodedCacheEvictsByByteCostAndPurgesOnPressure` |
| STARTUP-03 critical path contended | First frame before runtime start; prefetch after | ES-B1 |
| STARTUP-05 unexpected full resyncs | DC; ES never asks for one | DC's tests |
| STARTUP-06 stale data shown as current | `ViewFreshness` rendered per list and timeline | U `catchingUpStateIsRendered` |
| STARTUP-07 new-device history work blocks | UI interactive throughout; backup and decryption progress in Settings (EI) | EI's tests; backbone 6.2's main-actor read counts (CR-W13-141) |
| STARTUP-09 partial data read as absent | Presentation consumes DC's `Completeness` and `Knowledge`; partial member lists label as such | U `partialMemberListIsLabelledPartial` |
| STARTUP-10 offline launch | 1.9 | S `offlineLaunchShowsCachedRoomsTimelineAndSearch` |
| MEDIA-03 fetch without state machine | 1.5.2 | I `imageLoadsAfterWakeWithoutReopeningRoom`; U `MediaRepositoryTests/scrolledAwayDownloadIsCancelledAfterTwoSecondsUnlessViewReturns`; I `corruptedAttachmentShowsHashMismatch` |
| MEDIA-05 encrypted media costs | `thumbnail_file` first; auto-download limit; ImageIO thumbnails | I `encryptedImageDownloadsOnlyThumbnailUntilOpened` |
| MEDIA-07 audio and formats | Metadata durations and waveforms; content sniffing; Quick Look fallback; byte-exact downloads | I `formatCorpusRendersAndDownloadsByteExact` |
| MEDIA-08 URL previews | `PreviewPolicy` | I `encryptedRoomMakesNoPreviewRequests`; I `previewFailureLeavesMessageRendered` |
| MEDIA-09 galleries inconsistent | DC query plus durable redaction eviction marks | I `galleryShowsExactlyUnredactedFilesAndEvictsRedacted` |
| MEDIA-10 local echo re-downloaded | Staged-file import into the cache | I `sentImageIsNotDownloadedAgainAfterRoomSwitch` |
| MEDIA-11 animated images | Animation after decoding, one policy, original bytes on send when they carry no location (else the container rewritten without its metadata, frames and timing kept) | U `animationPolicyHonoursAutoplayAndReduceMotion`; I `pastedGifIsSentByteIdentical` |
| MEDIA-12 avatars | Avatar pool offline; DC's avatar derivation | S `offlineLaunchRendersAllRoomListAvatarsFromCache` |
| RENDER-03 Markdown surprises | Receiver never interprets `body`; visible shortcuts; no `formatted_body` for plain messages | U golden composer corpus |
| RENDER-04 edits lose formatting | Lossless round trip of the subset | U round-trip property test |
| RENDER-05 reply fallbacks | One strip step before every surface; never sent | I `legacyReplyFallbacksAppearInNoSurface` |
| RENDER-06 divergent paths | One parser, projections | U `plainProjectionIsIdenticalAcrossSurfaces` |
| RENDER-07 HTML subset | Allowlist sanitiser, depth cap, single entity decode, no external images | U HTML corpus tests |
| RENDER-08 emoji and graphemes | Grapheme operations, system emoji font, byte-exact reaction keys | U Unicode emoji corpus; X `reactionKeysRoundTripByteIdentical` |
| RENDER-09 bidi | FSI…PDI in templates; per-paragraph direction; copy exact | U bidi snapshot tests |
| RENDER-10 pills | `NSSecureCoding` attachments; `m.mentions`; local name resolution | U `pillSurvivesServicesAndPasteboardRoundTrip`; X `sentMentionHasMentionsAndMatrixToLink` |
| RENDER-11 sender identity | Plain-text names; DC's disambiguation decision rendered with the ID | U `pillLookingDisplayNameRendersLiterally` |
| RENDER-12 line breaks | One newline semantics | U golden line-structure tests |
| DESKTOP-03 sleep and network changes | Network epochs; media re-arm; PN coalesces catch-up notifications | I C52 wake test |
| DESKTOP-04 shortcuts | Menu key equivalents only | U menu enumeration test |
| DESKTOP-05 focus | `FocusCoordinator` | U `twentyFastKeysAfterQuickSwitcherAllReachIt` |
| DESKTOP-06 native text features | `NSTextStorage` as the document | U `autocorrectReplacementAndDictationAreSentAsShown` |
| DESKTOP-07 copy, paste, drag | Richest type, thresholds, idempotent paste, file promises | U pasteboard harness tests |
| DESKTOP-08 appearance and windows | Dynamic colours, autosave, first-window appearance | U `appearanceSwitchResolvesColours` |
| DESKTOP-09 background presence | Banners render PN's registration and delivery health with fix actions; the badge renders PN's formula (1.8.10) | U banner tests per status |
| DESKTOP-10 links and activation | `Destination`; `matrix` scheme; activation with or without a running app | S `notificationActivationOpensThreadWhenAppWasNotRunning` (with PN) |
| DESKTOP-11 platform dependencies | No private API; minimum version declared; availability checked by the compiler | lint (symbol scan of the binary for private frameworks) |
| I18N-03 keyboard navigation | Key-view loop, type-select, autocomplete through `doCommand` | U `tabCycleVisitsListTimelineComposerInspector` |
| I18N-05 runtime translations | Strings compiled into the bundles, base fallback | U `missingLocaleFallsBackToBase` |
| I18N-06 composer transformations | Word-boundary shortcuts, one undo, off during composition | U shortcut tests |
| I18N-07 dates and time zones | `Date.FormatStyle`, refresh on change notifications | U `timeZoneChangeRefreshesTimestamps` |
| I18N-08 visual accessibility | Contrast test, no colour-only cues, motion and transparency settings | U `textColoursMeetContrastInBothAppearances` |
| I18N-10 fonts and expansion | System fonts; pseudo-locale snapshots | U pseudo-locale snapshot tests |
| V2 ghost rings | Whole-batch projection with every settlement recorded; `Arrival` and `Knowledge` age handed to PN's decider (server time, history never rings) | C106 tests; S `oldInviteWithoutAgeDeliveredByPaginationNeverRings` (with PN) |
| V3 ring does not stop | Settlements from any own device, the caller or a leave reach the projection in the batch that carries them; PN stops and replaces the ring | C106 tests |
| V4 call tied to UI | Registry outside UI; phases all reach `ended` | U `randomCallEventSequencesAlwaysEndWithEverythingReleased` (1,000 sequences, fake engine) |
| V5 alert in a widget | PN system notification with actions from the sync owner | S `agentOnlyDeclineSendsRejectWithoutOpeningApp` (with PN) |
| V6 glare and multi-device | Spec glare rule, `select_answer`, call waiting | X `simultaneousInvitesConvergeOnLesserCallWithTwoWayMedia` (aiortc) |
| V7 capture lifecycle | `CaptureAuthorizer`, `receiveOnly`/`none` answers, release on `ended` | X `videoInviteAnsweredWithoutCameraHasRecvOnlyVideo` (aiortc) |
| V8 TURN | TTL cache, per-URI validation, typed errors | I `invalidTurnUriIsDroppedAndCallProceeds` |
| V9 MatrixRTC | Out of scope (not in v1.19); unrecognized tile | U `rtcNotificationRendersUnsupportedTile` |
| V10 calls keep the machine awake | Power activity only while connecting or connected | U `endedCallReleasesCaptureAndPowerActivity` |
| V11 signalling interop | Version variants, raw reasons, stream metadata compatibility | S `inviteVersionVariantsEachRingOnce` |

---

## 3. Spec coverage

### 3.1 Client-Server OpenAPI files

FabricAPI implements every one of the 166 operations in the 72 files as an
`Endpoint` type (1.2.1); the manifest test proves the set, and every request
and response example in the YAML decodes and re-encodes equal. The table maps
each file to its effect and rate class and to the component that uses it.
"tuwunel ✗" marks operations tuwunel 1.9.3 does not serve (v1 inventory,
re-checked against `src/api/router`); those are covered by spec-example decode
tests and typed-error tests (weaker oracle, 4.2).

| File | Ops | Effect (rate class) | Used by (owner) |
|------|-----|---------------------|-----------------|
| `account-data.yaml` | 4 | read (fetch), idempotentWrite (send) | Shared-document editor (DC) for global account data (`getAccountData`, `setAccountData`); `m.marked_unread` written by the `sync.publishMarker` intent (`setAccountDataPerRoom`, DC 11); ES settings for ignored users, recent emoji, image packs, invite permissions. Room account data is read from `/sync` only, so `getAccountDataPerRoom` is implemented but not used by the app (owner decision 16, answer 10) |
| `account_deactivation.yaml` | 1 | idempotentWrite + UIA (send) | Settings → Accounts → Account Information, Deactivate Account… (DESIGN 3.24.2, W14.13's consent; on OAuth servers the account page's `org.matrix.account_deactivate` link when listed, and this endpoint is never sent), journal (EI); backend FabricAppRole's `AccountSecuritySettings` (`AccountSettings.accountSecurity`, CR-W11-28) |
| `admin.yaml` | 5 | read (fetch), idempotentWrite (send) | Admin UI gated by `m.account_moderation` (ES): FabricAppRole's `AdminModeration` adapter (`AccountSettings.moderation`, CR-W5-18) offers lock and suspend each only where the capability grants it and only for users of the account's own server, reads whois, lock and suspension state through EI's `AccountReads` with typed failures (`M_FORBIDDEN` not an administrator, `M_UNRECOGNIZED` not served), and changes them through intent kind `edge.adminModeration` (ES); tuwunel 1.9.3 keys the whois sessions by the empty text, read as sessions not attributed to a device |
| `administrative_contact.yaml` | 8 | read (fetch); idempotentWrite + UIA and nonIdempotent token requests (send); a texted or mailed code goes to the answer's `submit_url` (`ValidationTokens.submit`, trusted hosts only, 1.4.3) | Settings → Accounts → Email and phone (DESIGN 3.24.2; `bind3PID` and `unbind3pidFromAccount` for Let people find me, after the identity server's own validation session; both are Admin Contact Information endpoints, so the find-me boxes, like + and −, are drawn only while `m.3pid_changes` is absent or enabled, DESIGN 3.24.1), intent kind `edge.threePid` (ES); an add carries only a contact validated by its link or its submitted code; `post3PIDs` deprecated, never sent; tuwunel ✗ `post3PIDs`, `bind3PID`, `unbind3pidFromAccount`; MSISDN token routed but fails without an SMS sender; backend FabricAppRole's `ContactSettings` (`AccountSettings.contacts`, CR-W11-28); since tuwunel refuses binding, find-me's validation, bind and unbind and the chosen server's `id_server` on removal and deactivation are tested through the composed window on the scripted wire (`ContactFindMeCompositionTests`) |
| `appservice_ping.yaml` | 1 | nonIdempotent (send) | Appservice-token operation; implemented, not used by a user client |
| `appservice_room_directory.yaml` | 1 | idempotentWrite (send) | Appservice-token operation; implemented, not used; tuwunel ✗ |
| `authed-content-repo.yaml` | 5 | read (mediaDownload; `getConfigAuthed` fetch) | `MediaLocator` and `MediaRepository` (ES); `getConfigAuthed` in `ServerFactsJob` |
| `banning.yaml` | 2 | idempotentWrite (send) | Membership intents (DC); member actions UI (ES) |
| `capabilities.yaml` | 1 | read (fetch) | `ServerFactsJob` (ES); its stored answer feeds EI's `AccountManagementPolicy` (EI 1.34, CR-W5-12), which gates `account.changePassword` (`m.change_password`), adding and removing contacts in `account.administrativeContact` (`m.3pid_changes`), `edge.profileEdit` per field and `edge.profilePhoto` (`m.profile_fields`, else `m.set_displayname` and `m.set_avatar_url`) and `edge.adminModeration` (`m.account_moderation`) before each request, and `AccountCapabilities`' account actions (CR-W5-18); `m.room_versions` is not read as built |
| `content-repo.yaml` | 8 | `createContent`, `uploadContent` nonIdempotent, `uploadContentToMXC` idempotentWrite (mediaUpload); deprecated legacy reads (mediaDownload) | `MediaLocator`, `TransferSender` (ES) inside DC's send intent; the own profile photo (`edge.profilePhoto`, unencrypted: `createContent` then `uploadContentToMXC`, or `uploadContent` when `create` is not recognized; CR-W5-18); legacy reads only for servers below v1.11 |
| `create_room.yaml` | 1 | nonIdempotent (send) | Room creation intent with idempotency key (DC); create-room and new-DM sheets (ES) |
| `cross_signing.yaml` | 2 | idempotentWrite + UIA (keys) | EI; reset UI and UIA sheet (ES) |
| `device_management.yaml` | 5 | read (fetch); idempotentWrite, UIA for deletion (send) | Settings → Accounts → Devices (DESIGN 3.24.3; deletion never sent to an OAuth server), intent kind `edge.deviceManagement` (ES); own-device sign-out is EI's journal; a rename read back with `getDevice`; on OAuth the first listed device action's link (CR-W11-28) |
| `directory.yaml` | 4 | read (fetch), idempotentWrite (send) | Room alias intents (DC); room settings UI (ES) |
| `event_context.yaml` | 1 | read (pagination) | Event-focused timelines (DC); jump to event, search results (ES) |
| `filter.yaml` | 2 | `defineFilter` nonIdempotent, `getFilter` read (fetch) | Sync engine (DC) |
| `inviting.yaml` | 1 | idempotentWrite (send) | Membership intents (DC); invite sheet (ES) |
| `joining.yaml` | 2 | idempotentWrite (send) | Membership intents (DC); join actions, deep links (ES). `JoinRoom`'s servers are one `JoinRouting` (`via` from v1.12, `server_name` before it and while the versions are unknown, never both; the generator's `JOIN_ROUTING` table, CR-W14-43) |
| `key_backup.yaml` | 14 | read, idempotentWrite (keys) | EI; recovery UI (ES) |
| `keys.yaml` | 4 | `queryKeys`, `getKeysChanges` read; `uploadKeys` idempotentWrite; `claimKeys` nonIdempotent (keys) | EI, with ES's per-server breakers |
| `kicking.yaml` | 1 | idempotentWrite (send) | Membership intents (DC); member actions (ES) |
| `knocking.yaml` | 1 | idempotentWrite (send) | Membership intents (DC); knock UI (ES). `KnockRoom`'s servers are one `JoinRouting`, as `JoinRoom`'s |
| `leaving.yaml` | 2 | idempotentWrite (send) | Membership intents (DC); leave and forget actions (ES) |
| `list_joined_rooms.yaml` | 1 | read (maintenance) | Repair (DC) |
| `list_public_rooms.yaml` | 4 | read (fetch), idempotentWrite (send) | Directory browser with per-server negative cache (ES); visibility in room settings (DC intent, ES UI) |
| `login.yaml` | 2 | `getLoginFlows` read, `login` nonIdempotent (authentication) | Sign-in flows (ES design, EI executor) |
| `login_token.yaml` | 1 | nonIdempotent + UIA (send) | Generating: `LoginTokenModel` over `AccountLoginTokens` (1.8.11), offered only for an account whose stored `CredentialAPI` is `.legacy` (EI 1.10) while its stored server facts list `m.get_login_token` with `enabled: true`; `SignInFlows.generateLoginToken` answered through the account's authentication sheet, the token shown with its countdown, an `M_LIMIT_EXCEEDED` answer held as a wait counted down from `retry_after_ms` (60 s without one), the token never logged or stored. Signing in with one: `SignInModel.signIn(code:)` (1.4.3), offered when `GET /login` lists `m.login.token` with `get_login_token: true` and no flow carries `oauth_aware_preferred: true`. Tested against tuwunel with the proxy rewriting `/capabilities` and `/login` (`SignInCodeIntegrationTests`) and through the app composition (`LoginTokenCompositionTests`) (CR-W11-23). The views are W14.11's: the Sign-In Code sheet (DESIGN.md [S14]) and [S22]'s Use a Sign-In Code… (CR-W14-23) |
| `logout.yaml` | 2 | idempotentWrite (authentication) | Logout journal (EI); `logout_all` is Settings → Accounts' Sign Out of All Devices… on legacy servers only (`AccountSecuritySettings`, CR-W14-25, CR-W11-28) |
| `message_pagination.yaml` | 1 | read (pagination) | Pagination and back-fill (DC) |
| `mutual_rooms.yaml` | 1 | read (fetch) | User profile "rooms in common" (ES) |
| `notifications.yaml` | 1 | read (fetch) | Not used for UI (local ledger is authoritative, Law 17); differential oracle in DC and PN tests for unencrypted rooms |
| `oauth_server_metadata.yaml` | 1 | read (authentication) | Discovery and `ServerFactsJob` (ES) |
| `old_sync.yaml` | 3 | read, deprecated (fetch) | Implemented, never sent; tuwunel ✗ `initialSync`, `getOneEvent` |
| `openid.yaml` | 1 | nonIdempotent (send) | Implemented and integration-tested; its token registers the account with the identity server (`/account/register`) before a lookup, validation or bind: Settings → Accounts → Identity server and Let people find me (DESIGN 3.24.2, 3.24.4) and W14.10's email and phone invitations; no widgets |
| `password_management.yaml` | 3 | `changePassword` idempotentWrite + UIA, signed in (`account.changePassword`) and signed out (the reset's anonymous request with the identity stage, 1.4.3); token requests nonIdempotent (authentication), their `submit_url` used for the code (`SubmitValidationToken`) | Settings → Accounts → Change Password… (DESIGN 3.24.2) and sign-in sheet "Forgot Password?" (1.4.3, `PasswordResetModel`); tuwunel ✗ MSISDN, ✗ signed-out change (403 `M_FORBIDDEN`); the signed-in change's backend is FabricAppRole's `AccountSecuritySettings` (CR-W11-28) |
| `peeking_events.yaml` | 1 | read (pagination) | Previews of world-readable rooms (DC), room preview UI (ES) |
| `policy_server.yaml` | 1 | read (fetch) | Implemented; no client feature (server-oriented well-known); read anonymously from `https://<hostname of the named server>`, port dropped; tuwunel ✗ |
| `presence.yaml` | 2 | read (fetch), idempotentWrite (send) | Latest-value presence (DC); own presence setting and indicators (ES). DC's half is built: `sync.setPresence` keeps the choice in `presence_outbox`, intent kind `sync.presence` sends `setPresence`, the app's `/sync` carries the choice as `set_presence` and `EphemeralState` keeps every user's latest report with the last-active instant, status message, name and avatar (DC 6.3, 6.4, 12.1, CR-W6-10). The runtime holds one `EphemeralState` per lease and exposes it read-only through the account's `AccountEphemeral` relay (`AccountSurface.ephemeral`), which every observer subscribes to with a stream of its own and which goes empty when the lease ends; `getPresence` is the on-demand read `PresenceReads` (single-flight per user, merged only when asked after the map's entry arrived; `AccountSurface.presence`, members only) (CR-W6-13). The Settings control's backend is FabricAppRole's `PresenceSetting` (`AccountSettings.presence`: the stored choice followed at every commit, `sync.setPresence` with `online` or `offline`, members and guests alike, CR-W11-28). Not built yet: the Settings checkbox and the indicators, which come with W14.8 and W14.9 (the typing line, `TypingModel`, with W14.5) |
| `profile.yaml` | 4 | read with negative cache (fetch), idempotentWrite (send) | Profile editing intent `edge.profileEdit` (the display name, its removal, removing the photo, `m.tz`) and `edge.profilePhoto` (`avatar_url` after the upload), driven by FabricAppRole's `ProfileSettings` (`AccountSettings.profile`: the own profile read with `GET /profile/{userId}`, the fields the policy lets the user change, "Share my time zone"), and profile views, which also read another user's `m.tz` as their local time (`ServerPeopleDirectory.sharedTimeZone(of:)`, owner decision 7; CR-W5-18) (ES) |
| `pusher.yaml` | 2 | read (fetch), idempotentWrite (send) | Settings → Notifications → Other apps lists existing pushers and removes one (DESIGN 3.24.5) through `AccountSurface.pushers` (`PusherSettings`: the list, and `sync.removePusher`, `POST /pushers/set` with an explicit `"kind": null`, DC 12.1); `PusherSummary` keeps the push key as an opaque non-printing `PusherKey`; Fabric registers none (the agent is the delivery path) |
| `pushrules.yaml` | 9 | read (fetch), idempotentWrite (send) | Shared-document editor (DC), evaluator (PN), notification settings UI (ES) |
| `read_markers.yaml` | 1 | idempotentWrite (send) | Receipt intents (DC) from PN's `ReceiptGate` over ES's `AttentionFacts` |
| `receipts.yaml` | 1 | idempotentWrite (send) | Same |
| `redaction.yaml` | 1 | idempotentWrite (send) | Send intents (DC); remove action (ES); a guest redacts through `room_send.yaml` instead (DC 9.10, EI S13) |
| `refresh.yaml` | 1 | nonIdempotent (authentication) | `TokenRefresher` (EI) under 1.4.4 |
| `registration.yaml` | 4 | `register` nonIdempotent + UIA, token requests nonIdempotent, availability read (authentication) | Sign-up (ES design, EI executor); guest sign-in (`kind=guest`, `SignInFlows.signInAsGuest`) stored as a guest account; the guest upgrade with `guest_access_token`, which the YAML's schema lacks and FabricAPI's `RegisterRequest.guestAccessToken` adds (EI 1.36, 1.4.3); tuwunel ✗ MSISDN token (no SMS sender: the native phone stage, its `submit_url` on the hosts `ValidationHosts` admits, a `submit_url` that is malformed or on another host opening the fallback page with nothing sent there, and the fallback page are tested with scripted answers, `SignInFlowsTests`; the composed app's registration form takes the discovered profile's `ValidationHosts`, so a `submit_url` on the identity server its `.well-known` declares or on its issuer keeps the native stage, `RegistrationHostsCompositionTests`), ✗ in-place upgrade (`M_USER_IN_USE`, EI T7; tested through the proxy's emulation, 4.2) |
| `registration_tokens.yaml` | 1 | read (authentication) | Sign-up form validation (ES): `RegistrationModel` checks each token typed into the `m.login.registration_token` stage before it is sent (1.4.3 "Registration") |
| `relations.yaml` | 3 | read (pagination) | Relations back-fill (DC): a thread gap is filled with `GET /relations/{root}?dir=b&recurse=true`, without `rel_type`, so the relations to back-filled replies come with them (DC 8.5 "Filling", CR-W5-17) |
| `report_content.yaml` | 3 | nonIdempotent (send) | The `sync.roomAdmin` actions `reportEvent`, `reportRoom` and `reportUser` (DC 12.1), which the report sheets' `Reporting` backend submits and follows to the server's answer (ES, CR-W12-68) |
| `room_event_by_timestamp.yaml` | 1 | read (fetch) | "Jump to date" (ES) over event-focused timelines (DC): `PaginationDemand.focusDate`, `TimelineModel.focus(at:direction:)`, offered from v1.6 and never to a guest (DC 9.9, CR-W5-16) |
| `room_initial_sync.yaml` | 1 | read (fetch) | Implemented, not used (DC uses state and messages) |
| `room_send.yaml` | 1 | idempotentWrite (send) | Send intents (DC), including call signalling on call lanes (ES) |
| `room_state.yaml` | 1 | idempotentWrite (send) | State intents (DC); room settings (ES); a guest's invites, removals, bans and unbans as `m.room.member` writes (DC 9.10, 1.4.7) |
| `room_summary.yaml` | 1 | read with negative cache (fetch) | Invite and link previews, space explorer (ES) |
| `room_upgrades.yaml` | 1 | nonIdempotent (send) | Upgrade intent (DC); tombstone banner and upgrade UI (ES) |
| `rooms.yaml` | 5 | read (fetch) | State, members, single events (DC) |
| `search.yaml` | 1 | read (maintenance) | Server search for unencrypted history (DC FabricSearch); merged results UI (ES) |
| `space_hierarchy.yaml` | 1 | read (fetch) | Space graph and explorer (DC, ES UI) |
| `sso_login_redirect.yaml` | 2 | browser navigation, never sent by the coordinator | `SSORedirectLocator` (FabricAPI) builds the URL, with the attempt's identifier in `redirectUrl`, for `ASWebAuthenticationSession` (ES) |
| `support.yaml` | 1 | read (fetch) | Help → Contact Server Support (ES); read anonymously from `https://<hostname of the user's server name>`, never the client API base URL, and a 404 means no support information |
| `sync.yaml` | 1 | read (sync, long poll) | Sync engine (DC); the skeleton sets `include_leave` to learn held rooms (DC 6.5, 10.5) |
| `tags.yaml` | 3 | read (fetch), idempotentWrite (send) | Tag intents (DC; a name over 255 bytes is refused before writing, DC 13.3); favourites, low priority and user tags (ES) |
| `third_party_lookup.yaml` | 6 | read (fetch) | Directory protocol browser (ES); tested with an appservice registration served by `FixtureHTTP` (1.13.1): protocol list, single protocol, and locations and users by protocol with their fields against the bridge's answers; tuwunel answers the reverse lookups by third-party alias and user ID with empty lists (no namespace routing), so their non-empty answers are judged by the specification's examples (weaker oracle) |
| `third_party_membership.yaml` | 1 | idempotentWrite (send) | Invite by email (DC intent `sync.roomAdmin` `inviteByThirdParty`, ES sheet) after a lookup (EI 1.37 `AddressInvitations`), `id_server` and `id_access_token` from the identity session when the request is made, never stored; tuwunel rejects third-party invites (typed-error test) |
| `threads_list.yaml` | 1 | read (pagination) | Threads panel (DC, ES UI) |
| `to_device.yaml` | 1 | idempotentWrite (keys) | EI |
| `typing.yaml` | 1 | idempotentWrite (send) | Best-effort typing (DC) from the composer (ES) |
| `users.yaml` | 1 | read (fetch) | People search and invite sheet merged with local members (ES) |
| `versions.yaml` | 1 | read (authentication during discovery, fetch afterwards) | Discovery, `ServerFactsJob` (ES) |
| `voip.yaml` | 1 | read (fetch) | `TurnCredentialCache` (ES); never asked for a guest account, whose calls use direct paths only (1.4.7) |
| `wellknown.yaml` | 1 | read (authentication) | Discovery (ES) |
| `whoami.yaml` | 1 | read (authentication) | Post-login device confirmation (EI); `is_guest` before a guest upgrade (only `true` lets it start), after it and in its recovery, a missing field meaning a full account (EI 1.36) |

The four OAuth server endpoints (registration, token, revocation, device
authorisation) are additional `Endpoint` types with absolute URLs from the
persisted metadata (1.2.1), and so is the `submit_url` of a token request
(`SubmitValidationToken`, 1.2.1).

Identity Service API files (`data/api/identity`, 11 files, PLAN 2.3): every
operation is an `IdentityServiceEndpoint` (1.2.8), sent to an identity server
only, in its own scope with its own token; no identity server runs in the
harness (tuwunel is a homeserver), so their behaviour is tested against the
specification's examples and an in-process identity server double written
from the specification (weaker oracle).

| File | Use |
|------|-----|
| `versions.yaml`, `v2_ping.yaml` | Discovery step 6 and the check of a typed server use `GET /_matrix/identity/v2` (1.4.3, EI 1.37); `/versions` is typed only |
| `v2_auth.yaml` | Registration with an OpenID token, `GET /account` confirmation, logout when the server changes and at sign-out (EI 1.37) |
| `v2_terms.yaml` | The terms flow (EI 1.37) |
| `v2_lookup.yaml` | `/hash_details` and hashed `/lookup` before invitations by address and in the server check (EI 1.37) |
| `v2_email_associations.yaml`, `v2_phone_associations.yaml` | Validation before a bind (`IdentityValidation`, EI 1.37) |
| `v2_associations.yaml`, `v2_store_invite.yaml`, `v2_invitation_signing.yaml`, `v2_pubkey.yaml` | Typed endpoints only: binds and invitation storage go through the homeserver (`bind3PID`, `/invite` with `id_server`) |

### 3.2 Modules

| Module | ES component | Other owners |
|--------|--------------|--------------|
| `account_data.md` | Settings surfaces that edit account data | DC shared-document editor |
| `admin.md` | Admin UI, `edge.adminModeration` | |
| `content_repo.md` | `MediaLocator`, `MediaRepository`, `TransferSender`, `MediaPreparer`, thumbnails, previews, `SafeFileName` | DC upload steps |
| `device_management.md` | Sessions UI, `edge.deviceManagement` | EI own device |
| `dm.md` | New DM sheet, DM presentation | DC `m.direct` and DM detection |
| `end_to_end_encryption.md` | Encrypted attachment I/O (1.5.6), shields, verification and recovery UI | EI everything else |
| `event_annotations.md` | Reaction picker and rendering, byte-exact keys | DC aggregation |
| `event_context.md` | Jump to event | DC |
| `event_replacements.md` | Edit composer, lossless round trip; the timeline item recognises an edit from its cleartext `m.relates_to` (an encrypted edit too) and shows one the relations index refused as an ordinary message (CR-W14-39) | DC applies edits |
| `guest_access.md` | Guest sign-in when the server allows guest registration (`SignInFlows.signInAsGuest`, 1.4.3), stored as a guest account (EI 1.36, owner decision 13; the guest mode CR-W12-16 left open); `GuestAdmission` and the coordinator's guest rule (1.2.7, 1.3.7), so a guest token goes only with the module's 26 operations, and the entries the module added later only on servers that advertise their version; offered only on servers that advertise v1.2 or later; `AccountCapabilities`, the guest pages, the explanation sheet, the upgrade sheet, invitations, removals and bans through the listed state write (with the invite sheet's hint for a guest inviting someone on another server), the join failures and the room that stops allowing guests, and the removal's "Leave conversations", withheld while an upgrade is unresolved (1.4.7); no URL previews for a guest (1.5.8); room settings: the form's guest-access switch (`RoomSettings.guests`, `RoomSettingChange.guests`, written with `RoomGuestAccess.command(in:)`), whose change away from `can_join` made by a guest asks first, because the server then removes every guest, the guest included (1.4.7) | DC (9.10), EI (1.36), PN (1.3.7) |
| `history_visibility.md` | Room settings; "history may be shared" indicator | DC, EI |
| `ignore_users.md` | Ignore actions and hidden rendering: `AccountSurface.ignoredUsers` (`IgnoredUsersBackend`) records Block and Unblock as `m.ignored_user_list` edits (the account's own user refused, a guest refused through `AccountAction.ignoreUser`) and lists the synced ignored users for Blocked People and a person's Block or Unblock state (CR-W12-83) | DC |
| `image_packs.md` | Composer autocomplete and sticker picker from packs (W14.7 wires both to `ImagePacks`, `ImagePackSuggestions`, `RichInline.customEmote(_:)` and `StickerContent(packImage:)`); inline `img` rendering, with `InlineImageKind.customEmote` exactly when `data-mx-emoticon` is present (1.7.2), each received emote and inline picture fetched as the plain thumbnail of its slot through the account's `MediaRepository`, drawn in its slot over a placeholder and named by its title or alt text in a tooltip (1.7.4; `InlineImageLayoutTests`, `InlineImageTests`, `InlineImageCompositionTests`); the account's packs for every room (`AccountSurface.imagePacks`, `ImagePackPreferences`: Use in All Conversations and its removal, any reference removable, a left room's included) and the pack editor of Room Settings (`AccountSurface.packEditor`, `ImagePackEditorBackend`: create, describe, add, rename, remove and delete through checked `m.room.image_pack` edits, and an image uploaded through the current lease, `AccountRuntime.uploadMedia`, before it is added); not gated on v1.19, since packs are state and account data (CR-W12-81, CR-W12-82) | DC account and room data |
| `instant_messaging.md` | `FabricRichText` (HTML subset, spoilers, maths fallback, captions), msgtype cells, Markdown shortcuts | DC content model |
| `invite_permission.md` | Settings UI for `m.invite_permission_config`; Invite People and `/invite` report `M_INVITE_BLOCKED` once the server answered (CR-W12-68) | DC enforcement in invites |
| `mentions.md` | Composer pills and `m.mentions` | DC/PN highlight evaluation |
| `moderation_policies.md` | Policy events rendered as state tiles: `StateChange.policyRule(target, ModerationPolicyOutcome)` from the timeline's classifier (an empty, undecodable or redacted rule is the removal form); W14.5 draws them as system events | DC |
| `mutual_rooms.md` | Profile "rooms in common" | |
| `openid.md` | Identity-server registration (EI 1.37, W5.3): the OpenID token is exchanged at the identity server's `/account/register` | EI |
| `policy_servers.md` | Endpoint only; `m.room.policy` shows as the state tile `StateChange.policyServer`, and content that is wiped or lacks a required field as `.policyServer(nil)`, the removal (CR-W14-40) | DC renders related state |
| `presence.md` | Presence indicators, own presence setting (interface phase; see `presence.yaml` in 3.1) | DC latest-value map |
| `push.md` | Notification settings UI | PN evaluator and ledger, DC rules editor |
| `read_markers.md` | Read-marker line, `AttentionFacts` publication. The line and Go > Jump to First Unread sit after the room's `m.fully_read` when it is stored and its event is placed in main, and after the effective read position (receipts) only when no marker is resolved (`ReadMarkerLine`, `FirstUnreadSearch`): a marker another client moves without a receipt moves the line, and counts stay receipt-based | DC, PN `ReceiptGate` |
| `receipts.md` | `AttentionFacts` publication; who has seen a message, for the Seen by row of its More actions menu (DESIGN C48; no receipt shows under any row since 2026-11-08): `MessageReadersReading` reads, once when the menu opens, other users' `m.read` receipts (unthreaded or of the scope, never `main` for a thread reply; never the own user or an ignored user) that reach the message, newest receipt first with names and pictures (DC `MessageReaders`: by the room's live sequence, or by the thread's order for a reply only the thread holds); rows never observe receipts, so receipts never re-lay out rows (PERF-15). W14.5 draws it | DC, PN `ReceiptGate` |
| `recent_emoji.md` | Emoji picker ordering | DC account data |
| `reference_relations.md` | Reference rendering | DC |
| `report_content.md` | Report sheets over the `sync.roomAdmin` report actions | DC 12.1 |
| `rich_replies.md` | Reply rendering, fallback stripping, reply composer (no fallbacks sent); every replying content kind (text, media, sticker, location, poll) carries its quote, and an in-thread reply (`is_falling_back` false or absent) quotes its target (CR-W14-39) | DC relation |
| `room_previews.md` | Room preview UI, also for a guest, whose join button follows the preview's `guest_can_join` (1.4.7) | DC peeking |
| `room_upgrades.md` | Tombstone banner, upgrade UI; the tombstone is a timeline line naming the replacement room (`StateChange.tombstone`) | DC |
| `search.md` | Search UI | DC FabricSearch |
| `secrets.md` | Recovery UI | EI |
| `send_to_device.md` | | EI, DC |
| `server_acls.md` | Room settings display; a timeline line describing each change against the previous content (`StateChange.serverACL`, CR-W14-40) | DC |
| `server_notices.md` | Server notice room presentation; a refused leave or decline (`M_CANNOT_LEAVE_SERVER_NOTICE_ROOM`) keeps the room and says why (CR-W12-68); the active notices (MAP §20 fact `serverNotice(active)`, consumed by W14.13's card and left out of W14.8's Pinned Messages) are `AccountSession.serverNotices`, the window's `AccountServerNotices` over DC's `ActiveServerNoticesReading`, whose pins `AccountPins` reads with the same classifier (DC 9.11, CR-W3-18) | DC |
| `spaces.md` | Spaces rail, explorer, child ordering display | DC space graph |
| `sso_login.md` | SSO flows (1.4.3), `SystemWebAuthenticator` | EI executor |
| `stickers.md` | Sticker cells and sending from image packs; an incoming `m.sticker` (clear or encrypted) is a sticker media row whose image the timeline requests | DC send |
| `tags.md` | Favourites and low-priority sections in each tag's `order`; user tags (`u.*` and names without a namespace) by display name for the Tags filter, W14.4 (CR-W14-18) | DC: the namespaces (`TagName.meaning`), the sort key with the tag order and the user-tag index and per-tag query (DC 10.5, CR-W3-15) |
| `third_party_invites.md` | Invite-by-email sheet (identity server from `m.identity_server`, chosen through the identity question whose recommendation is discovery's; null turns identity-server features off; EI 1.37); timeline lines for an invitation by its `display_name`, its revocation, and the member invite that binds it (`StateChange.thirdPartyInvite`, `.thirdPartyInviteRevoked`, `MembershipChangeKind.thirdPartyInviteBound`, CR-W14-40) | DC |
| `third_party_networks.md` | Directory protocol browser | |
| `threading.md` | Thread panel and thread composer | DC |
| `typing_notifications.md` | Composer typing signals, fixed typing row | DC |
| `voip_events.md` | FabricVoIP and FabricCallMedia (1.6) | DC sends, PN rings |

---

## 4. Test strategy

### 4.1 Counterparts per component

| Component | Counterpart (never Fabric against itself) | What the counterpart proves | Suite |
|-----------|-------------------------------------------|-----------------------------|-------|
| FabricAPI endpoints | tuwunel; spec YAML examples | Every served operation is exercised by at least one behaviour test per spec file against tuwunel (`<file>BehavesAgainstTuwunel`); unserved ones by spec-example decoding and typed-error tests | unit, integration |
| `FailureClassifier` | fault proxy in front of tuwunel; tuwunel's media limiter | Real wire shapes: HTML 429 and 502, dropped and black-holed responses, refused connections, a genuine `M_LIMIT_EXCEEDED` with delay | unit (recorded outcomes), integration |
| `RequestCoordinator` | fault proxy counters in front of tuwunel | Single flight, negative caching, breakers, pauses, epochs observed as request counts and timings on the wire | integration, system |
| Sign-in, refresh, soft logout, UIA | tuwunel (password, short-lived tokens, strict reuse grace, UIA stages, native OAuth, device grant, SSO through a second instance); nio | tuwunel accepts or rejects each step; nio confirms the device ID and identity keys are unchanged after re-authentication | integration, system |
| Media fetch, cache, decoding | tuwunel (authenticated media only, thumbnails, previews with `FixtureHTTP`), nio (plain and encrypted attachments) | Authenticated endpoints only; thumbnails at bucket sizes; nio-encrypted attachments decrypt and hash-verify; ImageIO decodes generated corpora | integration, interop, unit |
| Media sending | tuwunel, nio, vodozemac oracle | nio downloads, decrypts and hashes Fabric's encrypted uploads; vodozemac oracle `attachment_decrypt` cross-checks; exactly one event after kills | interop |
| Call signalling | nio (raw `m.call.*`, version variants), aiortc call peer | Spec-conformant events accepted by an independent caller and callee; glare converges; rejects and hangups end the other side; Fabric's hold, upgrade and share reach aiortc as the directions it applied and answered, aiortc's hold and upgrade are honoured and answered, and an expired negotiation is ignored and undone (`AiortcNegotiationCallsTests`, event-driven `NegotiationRig`, call timers on a manual clock) | interop, calls, system |
| Call media | aiortc call peer | Two-way video with frame counters decoded on both sides, aiortc's tone received with audio level above zero, `recvOnly` answers (E7); `AiortcMediaCallsTests` over the event-driven `CallRig` (the peer's lines, the registry's updates, Fabric's submissions and remote frames resume every wait; the call timers on a manual clock that never moves; Fabric's synthetic frames on another manual clock advanced one frame per frame aiortc's video delivers, CR-W13-122) | calls |
| Ring decisions | tuwunel, nio, PN's `RecordingPresenter` | Rings, withdrawals and missed-call replacements exactly as committed state implies | system |
| Rich text in | nio (sends the HTML corpus as real events) | Wire round trip; rendering goldens are spec-derived (weaker, 4.2) | integration, unit |
| Rich text out, Markdown shortcuts, mentions | nio; the spec event schemas (jsonschema in the venv) | nio receives exactly the visible text, `m.mentions` and `matrix.to` links; content validates against the spec schema | interop |
| Composer, focus, menus, accessibility | AppKit itself (in-process, E8, E9); nio for wire effects | Input methods through `NSTextInputClient`, the accessibility tree, the responder chain | ui |
| Attention publication | AppKit itself (a real window, table and `AttentionPublisher` in-process) with PN's predicates and a `TestTimeSource` | `idleUserIsNotFocusedThroughRealPublisher`: the room is shown, input stops and the test idle source grows with the clock; past 120 s no receipt is produced and past 5 minutes the writer's predicate says not focused, with no event and no frame; a row inserted into the visible table before 120 s yields `seen` 1 s later with no further frame (attack R1-B2). Reading without input: 3 minutes with no Fabric input and the system idle source under 5 minutes (other input elsewhere) is still focused | ui |
| Localisation | the `en_US_POSIX` wire bytes (A18) | Requests byte-identical under `tr_TR`, `ar_EG`, `fa_IR` | locale |
| Budgets | SQLite's statement step counters, the requests the listener or fault proxy counts at the wire, the frame source the test drives; for the report, the app's own `phys_footprint` (`proc_pid_rusage`) and signpost intervals | Each 1.10 row's counted test fails when the work behind the budget grows, on any machine; times and footprints go into the release report and fail no run (CR-W13-26). No Budget suite remains: run-17 P-LATENCY-UI deleted the last ones (`AppLaunchBudgetTests`, `CatchUpPresentationBudgetTests`, `HandoverBudgetTests`, `SendEchoBudgetTests`, `TimelineBudgetTests`) for the count tests of 1.10 (CR-W13-141), so no Budget run is left: `scripts/test.sh` has no `bench` suite and `scripts/test.sh report` is the report (1.13.6, CR-W13-153) | unit, ui, integration, system (counts); report, gui (report) |
| Logging | `OSLogStore` with the audit bundle; the compiler | No secret or marker in any entry; wrappers fail to compile in a logger | system |

### 4.2 Weaker oracles (labelled in each test's documentation comment)

| Area | Why no counterpart can check it | Oracle used |
|------|---------------------------------|-------------|
| HTML rendering into a `RichDocument` | nio and tuwunel do not render | Goldens derived from the spec allowlist and HTML parsing rules, plus fuzzing for totality |
| Download resume with `Range` | tuwunel has no `Range` support (E11) | The fault proxy's `serve_ranges` from its own buffer |
| TURN relay | No TURN server among the counterparts | tuwunel issues real TURN credentials; tests assert fetch, TTL refresh, validation and the engine's ICE server configuration; relayed media is not tested |
| Microphone and camera capture | No test may open a real device, make a sound or trigger a TCC prompt (E5) | The silent audio device's tone stands in for the microphone in the suite bundle's calls, and aiortc verifies received audio energy; the real devices are the shipping app's only |
| The bundle's audio output | No test may make a sound (E5; product owner 2026-11-09) | `Fabric --self-test media` (ES-S8) renders the bundled ring sound offline through `AVAudioEngine`'s manual rendering, which no audio device backs, and checks the render's loudest sample; the bundle's real path to the Mac's speakers (the output device and the system mixer) is not exercised by any automated check |
| `ASWebAuthenticationSession` (ES-S1) | It drives Safari and needs a click | Owner-run acceptance step in the `gui` checklist; the protocol itself is covered by `HeadlessBrowser` |
| SwiftUI forms' accessibility | SwiftUI builds no accessibility tree in-process until a client is announced (E8) | Lint ES4 in every run; in the interface suite, `SwiftUIFormsAccessibilityTests` announces a client as VoiceOver does (`AXEnhancedUserInterface`, the real-app checks' in-app driver's way), waits for every hosting view of the Settings window to build its tree, and walks every pane with the requests AppKit hands a client: every control a person operates reads something, and each pane's SwiftUI content is reached. The optional `gui-automation` suite's `swiftUIFormsPassAccessibilityAudit` (out of process, on screen) is not run under the owner's rules |
| Localisation placeholders | No counterpart has Fabric's strings | Self-consistency against the base strings |
| Coordinator internals (breaker transitions, epochs) | Internal state | Unit tests with a fake transport, confirmed end to end by proxy counters |
| Guest upgrade in place | tuwunel ignores `guest_access_token` (EI T7), and no allowed counterpart implements the upgrade (Synapse is excluded by REQUIREMENTS) | The fault proxy's `upgrade_emulation` answers the upgrade's `/register` by turning the real tuwunel guest into a real full user (admin password reset and a same-device login, EI T8), so the user, device, rooms and keys the test checks afterwards are tuwunel's own; the `/register` exchange itself is the proxy's, and so is the rejection of the old token (`old_token`), because tuwunel keeps it valid (EI T8). The `M_USER_IN_USE` refusal runs against plain tuwunel (strong oracle) |
| Which calls a guest may make | tuwunel lets guests call almost everything (EI T6) | The fault proxy's `guest_strict` rule, built from the module's links, its two prose restrictions and its `added-in` markers in the spec copy (not from Fabric's table), answers every other operation on a guest token with 403 `M_GUEST_ACCESS_FORBIDDEN` and counts it; its own test checks the prose restrictions and the version rule |
| A room that stops allowing guests | tuwunel leaves the guest joined (EI T6), and no allowed counterpart sets the guest's membership to `leave` as the module requires | The operator of `guests: .allowedWithOperator` runs tuwunel's admin command `users force-leave-room` after the guest-access change, which writes the leave a compliant server writes (the guest as sender); the leave itself is tuwunel's, its timing is the test's. The unchanged-membership case runs against plain tuwunel (strong oracle) |

### 4.3 Bundle and GUI acceptance (`scripts/test.sh gui`)

| ID | Check |
|----|-------|
| ES-S1 | OAuth sign-in against tuwunel (`oauth: .native`) completes through `ASWebAuthenticationSession` in the bundled app (owner clicks Continue); the device ID equals the one in the scope |
| ES-S2 | `Fabric --self-test webrtc` in the bundle creates an `RTCPeerConnectionFactory` and a peer connection (proves rpath and signing of `Contents/Frameworks/WebRTC.framework`) |
| ES-S3 | `Info.plist` keys of 1.12 present; no `OSLogPreferences` in the production bundle; icon present; `codesign --verify --deep --strict` passes; the designated requirement contains `anchor apple generic` and the bundle identifier and no `cdhash`; no nested bundle exists |
| ES-S4 | `AppGuiReportTests` runs the `app.*` scenarios of ES-B1 to ES-B6, ES-B11, ES-B13, ES-B14, ES-B18 and ES-B20 on the bench bundle and writes their figures into the release report beside 1.10's targets. It is a report suite (`.reportRun`, CR-W13-26): a test fails only on its scenario's functional check (the cold launch shows the first 60 rooms, every scenario returns its samples, the media scroll reaches both ends and holds media interest for at most five screens of rows, the thread open opens every thread, the first sync shows 60 rooms), never on a number; the suite is skipped while the run asks for the built-in display (`.skippedUnderTheScreenRequest`). `app.idleCPU` brings the app forward, floats a window over it and sends it to the Dock, so it runs only with the owner at the Mac: its test needs `FABRIC_OWNER_AT_THE_MAC=1` set by hand outside the machine queue (`OwnerAtTheMac`), and the bundle refuses it on screen unless its launch carries `--perf-owner-present` (CR-W13-175); the gating counts are 1.10's "Protected by" tests in the normal suites. `scripts/test.sh report --opt-in` runs it, the owner at the Mac: the report dispatch (1.13.6, CR-W13-153) sets `FABRIC_REPORT`, `FABRIC_REPORT_DIR` and `FABRIC_OPT_IN_SUITE=gui` and hands the figures to `scripts/bench.sh --report --include` |
| ES-S5 | `calls-mic`: a voice call from the suite bundle to the aiortc peer, its microphone the silent audio device's tone (no device opens, nothing plays and nothing asks for access, E5), connects and delivers audio energy to aiortc (`AppRoleGuiTests/voiceCallFromTheBundleConnectsToTheAiortcPeer`); the Mac's real microphone is the shipping app's only |
| ES-S6 | PN-P7 (`AgentBundleGuiTests/headlessRoleHoldsNoAppOnlyStateIdleAndAfterACatchUp`, `AgentBundleGuiTests/headlessRoleOwnsNoWindowAndIsNoApplication` and the report `AgentBundleGuiReportTests/headlessRoleFootprintReport`) and BB-A28 run on the `gui` bundle: `Contents/MacOS/Fabric` with the agent-role argument (started by `launchctl` on a scratch label, as the real job does) against tuwunel (`AgentBundleGuiTests`). They gate on the class and thread censuses of the agent (`heap` and `sample` find no WebRTC, AVFoundation, AVKit, QuickLookUI, SwiftUI hosting, window or view object and no WebRTC, media or Core Animation render thread) idle and after a 10,000-event catch-up (PN-P7) and under 60 messages of nio traffic, each awaited in the agent's store (BB-A28); ES adds that the agent owns no window and its activation policy reads `.prohibited`. The censuses run on a `gui` bundle signed `bundle.sh --debuggable`, the hardened runtime plus `get-task-allow`, because `heap` reads only the readonly memory of a hardened process without it, and their `heap` and `sample` readings fail unless the tool read the agent (CR-W12-88). The footprint (25 MB idle, 40 MB after the catch-up, under traffic and while a data job runs) and the dirty memory attributed to WebRTC and the UI frameworks (3 MB, 1.1, 1.12.1) are figures of the report run on the production signature (`AgentBundleGuiReportTests`, `scripts/test.sh report` with `gui --opt-in`; `footprint` reads a hardened process), never a gate (docs/TESTING.md rule 3; BB CR-W13-94, CR-W13-134, CR-W13-136); no suite carries a time limit |
| ES-S7 | Optional `gui-automation`: the UI-test bundle drives the real app: sign-in sheet, a mouse-selected room whose list keeps reordering (`mouseSelectedRoomKeepsListUnfrozenAndReorders` end to end), verification sheet, health banners, and `swiftUIFormsPassAccessibilityAudit` (1.10.1) over every SwiftUI form, the forms wave 14 redesigned included (DESIGN.md 5.4 and 5.5: their accessibility tree is empty in process, so the `design` suite's audits cannot reach them; CR-W14-14) |
| ES-S8 | `bundledAppIsHardenedAndCallsStillWork` (PLAN W12.9, CR-W12-88): the bundle's executable carries the hardened runtime and exactly the entitlements of `Packaging/Fabric.entitlements`; `Fabric --self-test webrtc` passes with `DYLD_INSERT_LIBRARIES` set and the library never loads; `Fabric --self-test media` decodes the bundled ring sound and plays it through an `AVAudioEngine` in offline manual rendering mode, which no audio device backs, every frame rendered and the render's loudest sample above zero (a silent render, from a player that never played or a file never scheduled, fails it); the voice call of ES-S5 connects and the peer hears Fabric's audio |

### 4.4 Fault-injection tests

| Test | Fault | Assertion |
|------|-------|-----------|
| BB-A21 | black-holed long poll 10 min, then 500, HTML 429, malformed JSON | the long poll times out at its first-byte deadline (timeout + 15 s) and is repeated as a long poll with an escalated deadline (1.2.1); the supervised loop restarts after twice the current deadline without progress (backbone 6.4); nio's message within two polls after the fault clears |
| `wakeCancelsBlackHoledLongPollAndReissuesWithinOneSecond` | stale connection (no reset) plus a synthetic wake | new `/sync` within 1 s |
| BB-A15, BB-A19 | response dropped after forwarding `/send`, `createRoom` | one event, one room |
| BB-A16 and `mediaCreateRateLimitedByTuwunelHonoursRetryAfter` | HTML 429 every third request; real media-create limiter | no request of the paused operation before the delay; other operations continue |
| `joinRateLimitDoesNotDelayMessageSends` | proxy answers `joinRoom` with 429 and `Retry-After: 30` during "Join all rooms of this space" | the second join's pause is a sleeper at exactly 30 s past the first join's answer, still parked after 29 test seconds and `idle()` with one join request at the proxy, and it joins once the test clock reaches 30 s; a message and a receipt in another room are sent before the test clock moves |
| `interfaceChangeReissuesByteLessComputedRequestAtOnce` | proxy delays the first byte of a `timeout=0` `/sync` by 90 s; a `primaryInterfaceChanged` epoch at 15 s | the request is cancelled at the epoch and reissued on a new connection within 1 s; the proxy counts two `since`-carrying `/sync` requests and the second response is applied (attack R3-PERFORMANCE-01; replaces round two's `computedSyncSurvivesInterfaceChangeWhileServerComputes`) |
| `wakeCancelsComputedRequestIssuedBeforeSleep` | computed `/sync` black-holed, then a synthetic sleep and wake | the request is cancelled at the wake epoch and reissued within 1 s |
| BB-A33 (a) `ByteLessYieldSystemTests/yieldCancelsARequestWithoutBytesAndTheAppOwnsWithNoClockAdvance` (system, `HostRig`, 2 cases; replaces round two's `appLaunchDuringAgentComputeWaitsForResponseNotRestart` and the byte-less cancel of run-17's deleted `yieldCancelsRequestWithoutBytesAndFinishesFlowingResponse`); (b) `TakeoverTraceSystemTests/flowingResponseIsFinishedByTheYieldingAgentAndDeliveredOnce` (system, `HostRig`; replaces that deleted test's flowing response, CR-W13-141) | (a) the rig's server holds the agent's `/sync` before its first byte, and in the second case keeps holding it while the agent's clock advances 90 s past the poll's timeout and first-byte deadline; an app launches meanwhile; (b) the agent's `/sync` answered with about 60 KB of room state whose body flows at 1 KB per second of the server clock (`MemoryHomeserver.pace`), while the app launches | (a) with no clock advanced from the launch on, the agent cancels the request at the yield (the server logs it withdrawn) and the app owns at exactly the next generation, its first `/sync` from the position the agent committed, never two `/sync`s in flight, and it decrypts the message sent while the request was held; (b) the app does not own while the body flows; once the clocks moved past its last byte, it owns at exactly the next generation, the body was delivered whole and once, and the server is asked for that response's `since` once. Timings are reports, never gated (BB 9.1, CR-W13-92; attacks R3-PERFORMANCE-01, R3-PERFORMANCE-10) |
| `stagedMediaIsNeverPlaintextOnDisk` | file sends with a marker pattern into a room confirmed unencrypted and an encrypted one | no file under the account directory contains the pattern before the sends, at any read of the waits for their terminal phases (one after each commit of the owner's writer), or after them; each send completes once |
| `offlineLaunchPastTokenLifetimeKeepsSessionAndDevice` | proxy refuses all connections at launch, token expired | cached UI, session kept; after reconnect one refresh and the same device |
| `tokenEndpoint503Html502AndResetNeverEndSession` | token endpoint faults | session unchanged; refresh retried |
| `killBetweenTokenResponseAndPersistNeverDeletesData` | SIGKILL at the crash point after the token response, grace 15 s and 0 | grace 15 s: continues; grace 0: `deviceRevoked`, store and Keychain bytes identical |
| `virtualThrottleInitialSyncCompletesWithNoAbortedRequest` | every chunk `/sync` throttled on the proxy's virtual clock; the coordinator's clock moves 20 s per step received, so a chunk flows far past its first-byte and idle deadlines together (lowered `SegmentBudget` and `SpillThreshold`, CR-W13-111) | no request aborted by Fabric while bytes flow: one finished throttled request per chunk |
| `killDuringEncryptedVideoUploadSendsExactlyOnce` | 2 MB video; the first upload forwarded and its answer held by the proxy; the owner killed in-process once the hold is there | exactly two uploads to the one media ID; nio sees one event whose file decrypts and hashes correctly |
| `fileAboveUploadLimitFailsBeforeAnyTransfer` | `max_request_size = 10 MiB`, a file one byte above `m.upload.size` | the item's first terminal phase, read with sync off, is `blocked(fileTooLarge)`; the proxy logs no media or send request |
| `thumbnailAnswering500IsRequestedAtMostFiveTimesPerHour`, `imageLoadsAfterWakeWithoutReopeningRoom` | thumbnail 500, then recovery plus wake | at most 5 requests per hour; loads after wake |
| `corruptedAttachmentShowsHashMismatch` | proxy flips a byte of an encrypted download | "file is corrupted" shown, no plaintext written |
| `malformedMediaInfoCorpusRendersWithoutCrashAndKeepsAnchor` | nio corpus | no crash; integer thumbnail requests only; anchor unmoved |
| `everyEventOfATwoHundredEventPoisonCorpusBuildsTheOneRowItsFamilyCallsFor` (FabricPresentationTests) | the first 200 events of the seeded poison corpus (`PoisonCorpus`, every family and both extremes) stored in one sync | every event one row through the production timeline model; unsupported rows exactly for invalid content and unknown types |
| `everyEventOfAThreeHundredEventPoisonCorpusRendersAsOneLabelledRowOfItsKindScrollingToTheStart` (FabricUITests) | the first 300 events of the seeded poison corpus stored in one sync; `TimelineViewController` in a window never ordered on screen, frames driven by hand, scrolled a screen at a time from the live end | the view asks for older rows by itself until the window reaches the oldest stored event; every event configured as a row view with a height and a VoiceOver label, never twice in one table; unsupported rows exactly for invalid content and unknown types |
| spec-minimum run | `profile("spec-minimum")` | the integration suite passes |
| `skewedAgeLiveInviteRingsWithinBounds`, `oldInviteWithoutAgeDeliveredByPaginationNeverRings` | `skewed-age` profile (+70 s, −300 s), `unsigned.age` stripped | live invite rings 50 s and 60 s; paginated one never does |
| `encryptedDmInviteRingsWithinSixSecondsDespiteHeldKeyAndPoisonEvent` | room key held 5 s, malformed event in the batch | ring within 6 s, lasting until the lifetime deadline |
| `invitePlusHangupDeliveredTogetherNeverRings` | network blocked while nio invites and hangs up | no ring, one missed-call notification |
| `networkDropDuringRingEndsAtLifetimeDeadline` | proxy refuses after the invite | ring withdrawn at the deadline |
| `appKilledDuringCallLeavesNoSessionAfterRelaunch` | SIGKILL during a connected call with aiortc | relaunch shows no active session; aiortc observes ICE failure or Fabric's hangup after recovery |
| `deadRemoteServerYieldsAtMostTwoKeyQueriesPerTenMinutes` | `failures` names one server, or is removed | bounded key queries |
| `mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact` | 64 MB disk image filled | placeholder; store bytes unchanged; resumes after freeing space |
| BB-A18 | locale runs | byte-identical requests |
| `epochChangeDuringAFlowingBodyNeverRestartsIt` | path flaps (an interface change epoch per cycle, on the coordinator's clock) during a catch-up and a download that the proxy throttles on its virtual clock, one step received per cycle; a black-holed capabilities read | neither request is restarted and both bodies are byte-exact; the byte-less read is cancelled at every epoch and reissued at once |
| `damagedUiDatabaseKeepsBackgroundDeliveryOffAndDrafts` | byte-flipped `ui.sqlite` with background delivery off | the agent stays unregistered; the damaged file is renamed aside; drafts recoverable |

---

## 5. Interfaces needed from other subsystems

### 5.1 From data-core (DC)

| Interface | Shape | Used by |
|-----------|-------|---------|
| Repositories (readers) | `RoomListPage` (ordered, filtered pages), `TimelineWindow` (stable `TimelineItemID` that is the transaction ID for echoes and the event ID after, `ContentRevision` per item, explicit gap items with fill state, `ViewFreshness`), `RoomSummary`, `UnreadCounts` per room (`exact`/`atLeast`), `MemberNameIndex.prefix(_:limit:)`, `MentionNames` (user and room display names), `RoomEncryption`, member `Completeness`, gallery (FabricUI `LiveQueryDefinition` over the main sequence, CR-W11-4), search query and coverage, outgoing echo states with park reasons | view models, `PreviewPolicy`, badge, composer |
| Commands ES submits | send (text as `RichDocument` serialised by ES, media with `MediaPlan`, relations), edit, react, redact, retry and cancel, mark read (public or private), typing (best effort), call signalling sends on `LaneKey.call`, membership, room creation and DM, state and alias changes, tags, ignore, push-rule edits, account-data edits, event-focused timeline and jump-to-date requests | composer, menus, call sessions |
| Content model (FabricProtocol) | `DeclaredSize`, `DeclaredByteCount`, `DeclaredDuration`, `DeclaredMimeType` for media info and thumbnail info (1.5.5); `EncryptedFile` with `v`; `m.call.*` contents accepting `version` as string or number and invites without `party_id`; `m.mentions`; media captions | FabricMedia, FabricVoIP, item builders |
| Media hooks | send steps that upload the staged ciphertext as-is for an encrypted room and decrypt it into a temporary file for an unencrypted one, with no `encryptAttachment` step (20-data-core 12.5); staged ciphertext of a successful send kept until imported or 10,000 commits later (20-data-core 16); `OutgoingMediaReader.stagedFile(for: MxcUri) -> Knowledge<StagedCiphertext>` and `markImported(_:)` implemented by DC for the protocol declared in FabricMedia; redaction application writes durable redacted-media marks drained by ES's app-registered `edge.mediaEviction` job | MediaRepository |
| Benchmarks | FabricBench scenario registration per owner folder; `SyntheticTimeline` seeding a store for app scenarios | 1.10 |
| Test harness hand-over | the existing per-owner peer command folders and `CrashPoint` driver keep working after the harness moves to ES (6.1) | 1.13 |

### 5.2 From e2ee-and-identity (EI)

| Interface | Shape | Used by |
|-----------|-------|---------|
| `CredentialSource` (declared in FabricAPI) | `current(for:) -> CredentialRead` (EI 1.10: `token(AccessToken, CredentialGeneration, TokenAccess)`, the access declared in FabricAPI beside it, EI 1.36, `unavailable(Unavailability)`, `notSignedIn(AccountStage)`); `tokenRejected(_:) -> CredentialRecovery` with cases `retry(with:)`, `waitForOwner`, `retryLater(NetworkFailure)`, `softLoggedOut`, `deviceRevoked`; `generationChanges(_:) -> TrackedStream<CredentialGeneration>` (a tracked wait, backbone 3.7, CR-W13-40) | coordinator (1.3.7) |
| `TokenRefresher` behaviour | the order of 1.4.4 and EI 1.10: re-read, `inFlight` committed, refresh after a stable path, new pair, generation and homeserver-clock schedule committed power-safe in the account store (no Keychain write), then first use; replay of an `inFlight` refresh first by the next owner; proactive refresh at half-life from the persisted schedule in whichever process owns, at a quiet moment; transient failures never end a session | C57, C58 |
| Sign-in executor | runs the FabricAPI discovery outcomes, `AuthorizationAttempt`, device grant polling and UIA plans; persists `HomeserverProfile` and auth metadata; registers a new OAuth client at the start of every authorisation flow and keeps its `client_id` only in the session's `OAuthSession` (CR-W4-11) | sign-in UI |
| `WebAuthenticator` | `authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult`; `WebAuthRequest { url, completion }` with `WebAuthCompletion.callback(scheme:)` (OAuth, SSO) or `.userDismissal` (UIA fallback and `m.oauth` pages, which never redirect: closing the sheet is the completion and the caller resubmits); `WebAuthResult.callback(URL)` or `.dismissed` | `SystemWebAuthenticator` |
| Attachment cipher (FabricCrypto, EI 1.29) | `AttachmentDecryptor` streaming over chunks, hashing ciphertext as it goes, with `finish()` reporting `.hashMatches` or a mismatch, and a memory sink as well as a staging-file sink; `AttachmentCipher` streaming from a source into a staged file, used by `MediaPreparer` | 1.5.6, 1.5.7 |
| Session facts | credential state, registry stage, soft-logout flag, restriction, logout journal progress, orphaned-store detection, bootstrap checklist | `SessionPresentation`, banners |
| Breaker reports | per-server outcomes of `/keys/query` and `/keys/claim` through `RemoteServerBreakers.record(_:)`, and `admission(for:)` before batching | C51 |
| UI models | trust and shield readers, verification state machines, SAS emoji table (generated, localised), recovery and backup progress | security UI |
| Guest accounts | `TokenAccess` and `CredentialRead.token` with it (FabricAPI); `RegisteredAccount.access`; `GuestUpgrade` and `GuestUpgradeOutcome`; `AccountGrant` and `GuestName` (EI 1.36) | the coordinator's guest rule (1.3.7), `SignInOptions.guest` and `SignInModel.continueAsGuest(name:)` (1.4.3), `AccountCapabilities`, the guest pages and the upgrade sheet (1.4.7) |

### 5.3 From process-and-notifications (PN)

| Interface | Shape | Used by |
|-----------|-------|---------|
| `SystemEvents` | wake, sleep, path changes, session lock as an async stream, wired by the runtime into the coordinator (network epochs) and `AttentionPublisher` | 1.3.7, 1.8.12 |
| Focus and attention | PN's `Mutex` source for the backbone's `AttentionFacts` (raw facts with instants, account included), carried into each account's `CommitContext` and PN's `ReceiptGateDriver` | ledger suppression, receipts (C5) |
| Ring decisions and presentation | PN's ring decider over `CallStateReader` facts (`CallRecord`, `ActiveCallState`), Answer and Decline actions, deadlines, missed-call replacement, Decline submitting `m.call.reject` through a DC send command on the call lane | C106 |
| Activation | `x-fabric-open:` URLs (PN's `ActivationURL` codec) delivered to `application(_:open:)`, decoded into `Destination` (account, room, event, thread, call action) | `Destination` |
| Notification text | bodies from `PlainProjection(.notification)`, titles from `FabricStrings` with base fallback | C104 |
| Health and lifecycle | startup states for the launch surface, `DeliveryHealth`, agent registration status and the actions that open System Settings | banners |
| Log export | `LogExporter.export(to: URL) async throws(LogExportFailure) -> LogExportSummary` with progress | Export Logs… |
| Bundle and roles | the launch-agent plist (`BundleProgram` `Contents/MacOS/Fabric` with the agent-role argument) and the build ID for `scripts/bundle.sh`; the agent role's entry point in its role library (closure checked by G3); `NotificationResponseRouter` in both roles and `ActivationRelay` (an `x-fabric-open:` URL or `--activation <seq>`, the activator for a second instance), whose primary branch the wave-0 checks set (PN 0.3) | 1.1, 1.8.2, 1.12 |

---

## 6. Backbone issues and requested changes

Every request below was decided in the integration revision and applied to the
backbone in place.

### 6.1 Ownership and file layout

| # | Request | Decision |
|---|---------|----------|
| O1 | Test infrastructure ownership | Accepted: DC keeps the harness core, the FabricBench framework, `SyntheticTimeline` and `scripts/lint.sh`; ES owns `scripts/test.sh` and the `Calls/`, `Auth/`, `Media/` harness folders (backbone 1.1, 1.5, 10.1). |
| O2 | Bundle assembly | Accepted: PN's `scripts/bundle.sh` sources ES's `scripts/bundle-app.sh`; one signing rule (backbone 1.4). |
| O3 | Authentication split and one callback scheme | Accepted (1.4.1); EI 1.9 and ES use the bundle-identifier scheme for OAuth and SSO. |
| O4 | `FabricStrings` target | Accepted (backbone 1.1, level 3). |
| O5 | Document names | Accepted (backbone header). |
| O6 | The receipt gate is PN's | Accepted (backbone 10.1); ES publishes `AttentionFacts` (1.8.12). |

### 6.2 Flaws found and fixes

| # | Flaw | Decision |
|---|------|----------|
| F-1 | Call signalling behind a parked room message | Accepted: `LaneKey.call(RoomId, CallID)` (backbone 4.3); the two lanes share the room's outbound session safely because `encrypt` takes the prepared session reference (EI 1.17, attack R1-IC-06). |
| F-2 | `CallState` inputs | Accepted: `membership`, `roomState` added (backbone 2.3). |
| F-3 | `CredentialRecovery.retryLater`, `AuthenticationFailure.notSignedIn` | Accepted (backbone 5.1). |
| F-4 | Focus without an account | Accepted, folded into `AttentionFacts` (`VisibleTimeline.account`, backbone 2.3). |
| F-5 | Cache eviction is not destruction | Accepted (backbone 5.4). |
| F-6 | TURN refresh is not an intent; ES intent kinds | Accepted (backbone 4.7). |
| F-7 | `WebRTCCallEngine` on the main actor | Accepted as a declared exception (backbone 6.1). |
| F-8 | FabricMedia needs FabricSQLite; `OutgoingMediaReader` | Accepted (backbone 1.1, 10.2). |

### 6.3 Contract additions

All applied: schema modules `edge` and `voip`; `LaneKey.call`; `CallState`
inputs; the FabricAPI cases of F-3 plus `MatrixErrorKind.noMatrixBody` and
`.oauth(OAuthErrorCode)`; `AttentionFacts` with the account; `FabricStrings`
and FabricMedia's FabricSQLite edge; the framework lists per target (backbone
1.1).

### 6.4 Lint, allowlists and observability names

All applied: ES1 to ES4 as backbone lint L14; the `SyntheticFrameSource.swift`
island (backbone 1.6); the reveal-allowlist entries; the task roots; the
`SignallingPayload` and `IceCredential` unloggable wrappers; the signposts
(backbone 7.5).

### 6.5 Round-two requests

Decided in `attacks/round2/RESOLUTION-e2ee-edge-plan.md`; the backbone, PN and
DC changes are applied by their owners:

| # | Request | Why |
|---|---------|-----|
| R2-1 | One bundle, one executable: the agent role in a library whose closure G3 checks, the app role in `FabricAppRole`, `main.swift` as the dispatch template (G8, lint L15); backbone 1.4 layout without the nested bundle; signing with the Apple Development certificate (the same request as PN-B17) | EI K10 to K12; 1.1, 1.12 |
| R2-2 | The 429 pause keyed by operation, not by rate class (BB-A16 wording, FabricNet responsibility "per-operation 429 pause") | attack R2-PERFORMANCE-13; 1.3.5 |
| R2-3 | A yield finishes a `/sync` response that was sent with `.computed` or is receiving bytes; escalation by liveness, not a fixed 10 s (superseded in round three by R3-1: only a response receiving bytes is finished) | attack R2-PERFORMANCE-03; 1.3.7 |
| R2-4 | Budget rows ES-B18 and ES-B19 in backbone 9.1, marked as the owner's sliding-sync trigger | attack R2-PERFORMANCE-09; 1.10 |
| R2-5 | Staged media is ciphertext only, with random names (backbone 3.1 file table; DC 12.5, 16) | attack R2-NOTIFICATIONS-17; 1.5.7 |


### 6.6 Round-three requests

Decided in `attacks/round3/RESOLUTION-e2ee-edge-plan.md`; the backbone, PN and
DC changes are applied by the integrator:

| # | Request | Why |
|---|---------|-----|
| R3-1 | One rule for requests without a response byte, whatever their profile: every network epoch and every yield cancels them; a response receiving bytes is never cut (backbone 3.3, DC 6.3 steps 3 and 5, PN 1.3.2 and 1.10.2 cite ES 1.3.7); a long poll that missed its first byte is repeated as `.longPoll(serverTimeout:attempt:)` | attacks R3-PERFORMANCE-01, R3-PERFORMANCE-10; 1.2.1, 1.3.7 |
| R3-2 | One agent-role argument, one parser and one library name, defined in backbone 1.1 and 1.4.1 only (PN, ES and PLAN cite them; ES and PLAN never spell the argument) | attacks R3-NOTIFICATIONS-02, R3-INTEGRITY-05; 1.9, 1.12 |
| R3-3 | ES-B18 and ES-B19 marked as reporting rows outside the build gate in backbone 9.1; ES-B12's owner allowance includes scheduled token refreshes | attack R3-PERFORMANCE-05; 1.10 |
