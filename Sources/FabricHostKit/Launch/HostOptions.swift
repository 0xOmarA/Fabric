internal import FabricAgentAccess
internal import FabricAgentAccessFixtures
internal import FabricCore
internal import FabricAPI
internal import FabricNet
internal import FabricMCP
internal import FabricMCPRelay
internal import FabricNotify
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// The command line of the test host (PN 4.4, backbone 1.4.1 "Other executables"): parsed by the host's own parser,
/// never by `LaunchRole`, so no Fabric executable ever accepts a role argument of the old spelling.
///
/// ```
/// FabricHost --host-role=app|agent --root <dir> --build-id <hex> --presenter record
///            --notification-center <file> --presenter-authorization authorized|denied|alertsOff|notDetermined
///            --response-routing ui|headless --clock manual|system --clock-epoch <nanoseconds> --homeserver <url>
///            --signals relay|platform --delivered-list shared|codeIdentityBound --boot-session <32 hex digits>
///            --runtime immediate|held --registrations current|next|fixtures --ignore-yields true|false
///            --machine-slept <milliseconds> --seeded-fault <name> --locale <identifier> --store-syncs declared|skipped
/// ```
///
/// Every option but `--host-role` and `--root` has a default: build `01`, the root's `notification-center.jsonl`,
/// the center's permission left as it is, routing by role (an app host navigates, an agent host relays), the system
/// clocks, each account's own homeserver, signals over the platform's channel, the shared delivered list, this Mac's
/// boot session and a runtime that starts at once (`held` waits for a `start` line, so a test can inspect the root
/// after the files opened and before any account is acquired) and this build's kinds and handlers (`next` stands in for
/// the release after it, so a host of each is a newer and an older build on one root, BB-A30; `fixtures` registers the
/// fixture kinds of `FabricAgentAccessFixtures` after this build's, agent access 7, CR-W12-113). `--locale` (`tr_TR`,
/// `ar_EG`, `en_US_POSIX`) runs the host in that locale and language, as a Mac set to them runs the app (`HostLocale`,
/// BB-A18); without it the host keeps the locale it was started with. `--store-syncs skipped` opens every store of the
/// host's runtime with no sync at all (`StoreSyncs.skippedByTheTestHost`), so its commits never queue behind the Mac's
/// other flushes; without it the host's stores make the syncs their files declare, as the bundled roles' always do.
///
/// `--clock manual` puts every clock of the host on one manual time source that moves only through `advanceClock`
/// (backbone 3.7; docs/TESTING.md 2); `--clock-epoch` is the machine clock's reading, in nanoseconds since boot, at
/// that source's start (0 unless given), which every host of one test shares so receipt stamps compare across them
/// (CR-W13-37), and `--machine-slept` starts the continuous clock that far ahead, as a night the machine slept
/// through before this process started moves every process's clock (BB CR-W13-4). Both need the manual clock: the
/// system clocks cannot be moved. `--signals relay` writes each signal the host posts as a `signal` event and takes
/// the other hosts' signals as `signal` lines, so the harness orders them (PN 4.4). A value may follow its option as
/// the next element or after `=`; an unknown option, a repeated one or a malformed value is refused with the option's
/// name. PN 4.4's `--health-thresholds` and `--timing` are not accepted: the runtime's thresholds are constants, and
/// the tests reach them by advancing a manual clock.
struct HostOptions: Sendable {
    /// The behaviour of the runtime.
    let role: HostRole
    /// The data root every host of one test shares.
    let paths: FabricPaths
    /// The running build's identity.
    let build: BuildStamp
    /// The one notification-center journal of the test root.
    let notificationCenter: URL
    /// What the host sets the shared permission to at start.
    let authorization: AuthorizationSetting
    /// Where activations of notification responses go.
    let routing: RoutingChoice
    /// Which clocks the host runs on.
    let clock: HostClockChoice
    /// How the host's process signals reach the other hosts of the root.
    let signals: SignalChannelChoice
    /// Where every account's requests go.
    let homeserver: HomeserverChoice
    /// Whether the delivered list survives builds.
    let deliveredList: DeliveredListMode
    /// The boot session the custody check and the identity gate read.
    let bootSession: BootSessionChoice
    /// When the runtime starts.
    let start: RuntimeStart
    /// Which release's kinds and handlers the accounts register.
    let registrations: RegistrationRelease
    /// Whether the host handles the yield requests other hosts post.
    let yieldRequests: YieldRequestHandling
    /// Whether the host serves agent access through the production composition, and on which loopback port (agent
    /// access 17.3, W12.7e's part).
    let agentAccess: HostAgentAccess
    /// The fault a generic test is shown failing on, `nil` (the default) for none (`--seeded-fault`, agent access 17.5;
    /// its cases are `SeededFault`'s, in `SeededFaults.swift`).
    let seededFault: SeededFault?
    /// The locale the host runs in, or `nil` for the one it was started with.
    let locale: HostLocale?
    /// Whether the host's stores make their files' syncs (`--store-syncs`), the declared ones unless skipped.
    let storeSyncs: StoreSyncs

    /// The options of `arguments` (without the executable's own path).
    static func parse(_ arguments: [String]) throws(HostOptionError) -> HostOptions {
        let values = try OptionValues.split(arguments)
        guard let roleText = values.take("host-role") else {
            throw .missing("--host-role")
        }
        guard let rootText = values.take("root") else {
            throw .missing("--root")
        }
        let root = URL(filePath: rootText, directoryHint: .isDirectory)
        let role = try HostRole(parsing: roleText)
        let agentAccess = try HostAgentAccess(access: values.take("agent-access"), port: values.take("access-port"), rates: values.take("rate-limits"))
        let options = HostOptions(
            role: role,
            paths: FabricPaths(root: root, cachesRoot: root.appending(path: "caches", directoryHint: .isDirectory)),
            build: try values.take("build-id").map(Self.build(parsing:)) ?? BuildStamp(bytes: [1]),
            notificationCenter: values.take("notification-center").map { URL(filePath: $0, directoryHint: .notDirectory) }
                ?? root.appending(path: "notification-center.jsonl", directoryHint: .notDirectory),
            authorization: try values.take("presenter-authorization").map(AuthorizationSetting.init(parsing:)) ?? .unchanged,
            routing: try values.take("response-routing").map(RoutingChoice.init(parsing:)) ?? .byRole,
            clock: try HostClockChoice(
                clock: values.take("clock"), epoch: values.take("clock-epoch"), slept: values.take("machine-slept")),
            signals: try values.take("signals").map(SignalChannelChoice.init(parsing:)) ?? .platform,
            homeserver: try HomeserverChoice.parsing(homeserver: values.take("homeserver"), servers: values.take("homeserver-of")),
            deliveredList: try values.take("delivered-list").map(Self.deliveredList(parsing:)) ?? .shared,
            bootSession: try values.take("boot-session").map(BootSessionChoice.init(parsing:)) ?? .system,
            start: try values.take("runtime").map(RuntimeStart.init(parsing:)) ?? .immediate,
            registrations: try values.take("registrations").map(Self.registrations(parsing:)) ?? .current,
            yieldRequests: try values.take("ignore-yields").map(YieldRequestHandling.init(parsing:)) ?? .handled,
            agentAccess: agentAccess, seededFault: try SeededFault(parsing: values.take("seeded-fault"), access: agentAccess),
            locale: try values.take("locale").map(HostLocale.init(parsing:)),
            storeSyncs: try values.take("store-syncs").map(Self.storeSyncs(parsing:)) ?? .declared)
        if let presenter = values.take("presenter"), presenter != "record" {
            throw .malformed("--presenter", presenter)
        }
        if let unknown = values.remaining.first {
            throw .unknown(unknown)
        }
        return options
    }

    /// The syncs of `declared` or `skipped`.
    static func storeSyncs(parsing text: String) throws(HostOptionError) -> StoreSyncs {
        switch text {
        case "declared": .declared
        case "skipped": .skippedByTheTestHost
        default: throw .malformed("--store-syncs", text)
        }
    }

    /// A build stamp from hex digits.
    private static func build(parsing text: String) throws(HostOptionError) -> BuildStamp {
        guard let bytes = Hexadecimal.decode(text, allowingUppercase: true), !bytes.isEmpty else {
            throw .malformed("--build-id", text)
        }
        return BuildStamp(bytes: bytes)
    }

    /// The release of `current` or `next`, or this build's with the fixture kinds added (`fixtures`).
    static func registrations(parsing text: String) throws(HostOptionError) -> RegistrationRelease {
        switch text {
        case "current": .current
        case "next": .next
        case "fixtures": .adding(FixtureRegistrations.additions)
        default: throw .malformed("--registrations", text)
        }
    }

    /// The delivered-list mode of `shared` or `codeIdentityBound`.
    private static func deliveredList(parsing text: String) throws(HostOptionError) -> DeliveredListMode {
        switch text {
        case "shared": .shared
        case "codeIdentityBound": .codeIdentityBoundList
        default: throw .malformed("--delivered-list", text)
        }
    }
}

/// The behaviour the host's runtime has (`RuntimeRole.host`): the app's priority and attention, or the agent's.
enum HostRole: Sendable, Equatable {
    /// The app: owns every account while it runs, holds `app.lock`, publishes attention, runs the receipt gate.
    case app
    /// The agent: owns only while no app holds `app.lock`, holds `agent.lock`, writes `agent.sqlite`.
    case agent

    /// The role of `app` or `agent`.
    init(parsing text: String) throws(HostOptionError) {
        switch text {
        case "app": self = .app
        case "agent": self = .agent
        default: throw .malformed("--host-role", text)
        }
    }

    /// The name events carry.
    var name: String {
        switch self {
        case .app: "app"
        case .agent: "agent"
        }
    }
}

/// What the host does to the shared permission at start.
enum AuthorizationSetting: Sendable, Equatable {
    /// Leaves it as the journal says (initially `authorized`).
    case unchanged
    /// Sets it to this value.
    case set(PresenterAuthorization)

    /// The setting of a permission name.
    init(parsing text: String) throws(HostOptionError) {
        guard let value = AuthorizationName.value(of: text) else {
            throw .malformed("--presenter-authorization", text)
        }
        self = .set(value)
    }
}

/// Where the activation of a notification response goes (PN 4.4 `--response-routing`).
enum RoutingChoice: Sendable, Equatable {
    /// The role decides: an app host navigates in process, an agent host relays.
    case byRole
    /// Navigate in process, as the UI role does.
    case ui
    /// Relay through `ActivationRelay`, as the headless role does.
    case headless

    /// The choice of `ui` or `headless`.
    init(parsing text: String) throws(HostOptionError) {
        switch text {
        case "ui": self = .ui
        case "headless": self = .headless
        default: throw .malformed("--response-routing", text)
        }
    }
}

/// Which clocks the host runs on (`--clock`, backbone 3.7, docs/TESTING.md 2).
enum HostClockChoice: Sendable, Equatable {
    /// One manual time source for every clock of the host, moved only by `advanceClock`, from `start`.
    case manual(ManualClockStart)
    /// The system clocks: the one real-time smoke test per role.
    case system

    /// The choice of `--clock` (`system` when absent) with the manual clock's `--clock-epoch` and `--machine-slept`,
    /// which the system clocks refuse.
    init(clock: String?, epoch: String?, slept: String?) throws(HostOptionError) {
        switch clock ?? "system" {
        case "manual":
            self = .manual(
                ManualClockStart(
                    epochNanoseconds: try epoch.map(Self.epoch(parsing:)) ?? 0, slept: try slept.map(Self.slept(parsing:)) ?? .zero))
        case "system":
            if epoch != nil {
                throw .needsManualClock("--clock-epoch")
            }
            if slept != nil {
                throw .needsManualClock("--machine-slept")
            }
            self = .system
        case let other:
            throw .malformed("--clock", other)
        }
    }

    /// A machine-clock epoch from whole nanoseconds since boot, none negative.
    private static func epoch(parsing text: String) throws(HostOptionError) -> Int64 {
        guard let nanoseconds = Int64(text), nanoseconds >= 0 else {
            throw .malformed("--clock-epoch", text)
        }
        return nanoseconds
    }

    /// A sleep before launch from whole milliseconds, none negative.
    private static func slept(parsing text: String) throws(HostOptionError) -> Duration {
        guard let milliseconds = Int64(text), milliseconds >= 0 else {
            throw .malformed("--machine-slept", text)
        }
        return .milliseconds(milliseconds)
    }
}

/// Where a manual clock starts: the shared epoch its receipts are stamped from and the machine sleep before launch.
struct ManualClockStart: Sendable, Equatable {
    /// The machine clock's reading, in nanoseconds since boot, at the manual clock's start (`--clock-epoch`): a receipt
    /// is stamped with it plus the continuous clock's offset (`MachineClock.manual`).
    let epochNanoseconds: Int64
    /// How long the machine slept before this host started (`--machine-slept`): the continuous clock starts that far
    /// ahead.
    let slept: Duration
}

/// How the host's process signals travel (`--signals`, PN 4.4).
enum SignalChannelChoice: Sendable, Equatable {
    /// Over `DistributedNotificationCenter`, the platform's channel: the one test of the real channel.
    case platform
    /// As `signal` events out and `signal` lines in, which the harness carries between the hosts of a root, so a
    /// signal reaches a host exactly when the test's timeline delivers it.
    case relay

    /// The channel of `platform` or `relay`.
    init(parsing text: String) throws(HostOptionError) {
        switch text {
        case "platform": self = .platform
        case "relay": self = .relay
        default: throw .malformed("--signals", text)
        }
    }
}

/// Where accounts' requests go.
enum HomeserverChoice: Sendable, Equatable {
    /// To the homeserver of each account's registry row.
    case perAccount
    /// To this URL for every account (a fault proxy in front of the server).
    case fixed(HomeserverURL)
    /// To the URL named for the server of each account's user ID, and to the first URL for an account of any other
    /// server or not registered yet (a fault proxy in front of each of several servers, agent access 7.8).
    case byServer(HomeserverURL, [String: HomeserverURL])

    /// The choice of a URL.
    init(parsing text: String) throws(HostOptionError) {
        do {
            self = .fixed(try HomeserverURL(validating: text))
        } catch {
            throw .malformed("--homeserver", text)
        }
    }

    /// The choice of `--homeserver` and `--homeserver-of` (`name=URL`, comma-separated), which needs `--homeserver`.
    static func parsing(homeserver: String?, servers: String?) throws(HostOptionError) -> HomeserverChoice {
        guard let servers else {
            return try homeserver.map(HomeserverChoice.init(parsing:)) ?? .perAccount
        }
        guard let homeserver, case .fixed(let fallback) = try HomeserverChoice(parsing: homeserver) else {
            throw .missing("--homeserver")
        }
        var urls: [String: HomeserverURL] = [:]
        for pair in servers.split(separator: ",", omittingEmptySubsequences: false) {
            guard let equals = pair.firstIndex(of: "="), equals != pair.startIndex,
                let url = try? HomeserverURL(validating: String(pair[pair.index(after: equals)...])),
                urls.updateValue(url, forKey: String(pair[..<equals])) == nil
            else {
                throw .malformed("--homeserver-of", servers)
            }
        }
        return .byServer(fallback, urls)
    }
}

/// The boot session the host reports.
enum BootSessionChoice: Sendable, Equatable {
    /// This Mac's (`kern.bootsessionuuid`).
    case system
    /// These 16 bytes: a simulated reboot when they differ from the last host's.
    case fixed([UInt8])

    /// The choice of 32 hex digits.
    init(parsing text: String) throws(HostOptionError) {
        guard let bytes = Hexadecimal.decode(text, allowingUppercase: true), bytes.count == 16 else {
            throw .malformed("--boot-session", text)
        }
        self = .fixed(bytes)
    }
}

/// When the host's runtime starts (`--runtime`).
enum RuntimeStart: Sendable, Equatable {
    /// Right after the environment is built.
    case immediate
    /// When a `start` control line arrives.
    case held

    /// The start of `immediate` or `held`.
    init(parsing text: String) throws(HostOptionError) {
        switch text {
        case "immediate": self = .immediate
        case "held": self = .held
        default: throw .malformed("--runtime", text)
        }
    }
}

/// Whether a host handles the `yieldRequested` signals other hosts post (`--ignore-yields`).
enum YieldRequestHandling: Sendable, Equatable {
    /// Each request reaches the runtime, which yields as the role does.
    case handled
    /// Requests are dropped where they arrive, as by an owner whose loop never runs them (PN-S34), and the owner never
    /// yields at a commit boundary either (`BoundaryYield.never`): only the requester's escalation (`SIGTERM`) ends
    /// its ownership.
    case ignored

    /// Whether the host's agent owner yields at its own boundaries while a UI role holds `app.lock`: an owner that
    /// ignores yield requests ignores their stand-in at its commit boundaries too, so only the escalation ends it.
    var boundaryYield: BoundaryYield {
        switch self {
        case .handled: .atBoundaries
        case .ignored: .never
        }
    }

    /// The handling of `--ignore-yields true` or `false`.
    init(parsing text: String) throws(HostOptionError) {
        switch text {
        case "true": self = .ignored
        case "false": self = .handled
        default: throw .malformed("--ignore-yields", text)
        }
    }
}

/// `--agent-access off|on|fixtures`, `--access-port <port>|any` and `--rate-limits lifted` (agent access 17.3, W12.7e's
/// and W12.7f's parts): an agent-access host serves `AgentAccess.compose` over `HostAccessListener` on the loopback port,
/// so the system suites reach the composition that ships through the test relay; `fixtures` serves production's
/// catalog followed by `FabricAgentAccessFixtures`' (agent access 7). `on` and `fixtures` need the port; `any` binds a
/// free loopback port the system picks and `accessListening` names it, so a test never races another process for a
/// reserved port (ES 1.13.1). The port or `--rate-limits` without a server is refused, and `lifted` is AA-B8's counted
/// runs' only.
enum HostAgentAccess: Sendable, Equatable {
    /// No agent-access server (the default).
    case off
    /// The production composition over `catalog` on `port`, its rate buckets as `rates` says.
    case on(port: HostAccessPort, rates: RateLimitMode, catalog: HostAccessCatalog)

    /// The choice of the three options' values.
    init(access: String?, port: String?, rates: String?) throws(HostOptionError) {
        let catalog: HostAccessCatalog
        switch access ?? "off" {
        case "off":
            if port != nil {
                throw .malformed("--access-port", "needs --agent-access on")
            }
            if let rates {
                throw .malformed("--rate-limits", rates)
            }
            self = .off
            return
        case "on": catalog = .production
        case "fixtures": catalog = .withFixtures
        case let other:
            throw .malformed("--agent-access", other)
        }
        guard let port else {
            throw .missing("--access-port")
        }
        let chosen: HostAccessPort
        if port == "any" {
            chosen = .anyFree
        } else if let number = UInt16(port), number > 0 {
            chosen = .fixed(number)
        } else {
            throw .malformed("--access-port", port)
        }
        switch rates {
        case .none: self = .on(port: chosen, rates: .standard, catalog: catalog)
        case "lifted": self = .on(port: chosen, rates: .lifted, catalog: catalog)
        case .some(let other): throw .malformed("--rate-limits", other)
        }
    }
}

/// The catalog an agent-access host serves (agent access 7, 17.3): production's, as the agent ships it, or production's
/// followed by the fixtures', which only a test host ever serves.
enum HostAccessCatalog: Sendable, Equatable {
    /// `--agent-access on`: the production catalog.
    case production
    /// `--agent-access fixtures`: production's entries, then `FixtureCatalog.entries`.
    case withFixtures

    /// The entries the server composes.
    var entries: [AccessCatalogEntry] {
        switch self {
        case .production: AccessCatalog.productionEntries
        case .withFixtures: AccessCatalog.productionEntries + FixtureCatalog.entries
        }
    }

    /// The entries of one page of the list methods (agent access 7.1): the agent's 50 for production's catalog, 8 for
    /// the fixtures', so their listing spans several pages and AA-G1 reads it over every page.
    var listPageSize: ListPageSize {
        switch self {
        case .production: .standard
        case .withFixtures: .fixtureCatalog
        }
    }
}

/// The loopback port a host's access listener binds (agent access 3.10, 17.3).
package enum HostAccessPort: Sendable, Equatable {
    /// This port, which the caller reserved.
    case fixed(UInt16)
    /// A free port the system picks at bind time, reported in `accessListening`.
    case anyFree
}

/// The option values of a command line, consumed one option at a time.
private final class OptionValues {
    /// The values by option name, without the leading dashes.
    private var values: [String: String]

    /// Splits `arguments` into option names and values.
    static func split(_ arguments: [String]) throws(HostOptionError) -> OptionValues {
        var values: [String: String] = [:]
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            guard argument.hasPrefix("--"), argument.count > 2 else {
                throw .unknown(argument)
            }
            let body = argument.dropFirst(2)
            let name: String
            let value: String
            if let equals = body.firstIndex(of: "=") {
                name = String(body[..<equals])
                value = String(body[body.index(after: equals)...])
                index += 1
            } else {
                name = String(body)
                let next = index + 1
                guard next < arguments.endIndex else {
                    throw .missing(argument)
                }
                value = arguments[next]
                index += 2
            }
            guard values[name] == nil else {
                throw .repeated("--" + name)
            }
            values[name] = value
        }
        return OptionValues(values: values)
    }

    /// Values from their names.
    private init(values: [String: String]) {
        self.values = values
    }

    /// Removes and returns the value of `name`.
    func take(_ name: String) -> String? {
        values.removeValue(forKey: name)
    }

    /// The options nobody took, as written.
    var remaining: [String] {
        values.keys.sorted().map { "--" + $0 }
    }
}

/// Why the command line was refused.
enum HostOptionError: Error, Sendable, Equatable {
    /// A required option, or the value of the last option, is missing.
    case missing(String)
    /// An option the host does not know.
    case unknown(String)
    /// An option given twice.
    case repeated(String)
    /// An option whose value is not one of its forms.
    case malformed(String, String)
    /// An option only `--clock manual` takes, given with the system clocks.
    case needsManualClock(String)
}

/// What one `FabricHost` process runs. W12.10's part (agent access 3.10, 17.3): `--mcp-relay`, the shipped relay pump
/// over stdio with a loopback upstream, and `--mcp-protocol-only`, the protocol layer over the loopback listener with
/// the protocol-only handler; every other command line is the runtime host of PN 4.4.
///
/// ```
/// FabricHost --mcp-relay --port <port> --client-identity <name> [--claude-channel]
/// FabricHost --mcp-protocol-only --access-port <port>
/// ```
enum HostLaunch: Sendable {
    /// The runtime host.
    case runtime(HostOptions)
    /// The test relay.
    case relay(RelayHostOptions)
    /// The protocol-only host on this port.
    case protocolOnly(port: UInt16)

    /// The launch of `arguments` (without the executable's own path).
    static func parse(_ arguments: [String]) throws(HostOptionError) -> HostLaunch {
        if arguments.first == "--mcp-relay" {
            return .relay(try relay(Array(arguments.dropFirst())))
        }
        if arguments.first == "--mcp-protocol-only" {
            let values = try pairs(Array(arguments.dropFirst()), flags: [])
            guard let port = values.values["access-port"] else {
                throw .missing("--access-port")
            }
            return .protocolOnly(port: try Self.port(port, option: "--access-port"))
        }
        return .runtime(try HostOptions.parse(arguments))
    }

    /// The relay's options.
    private static func relay(_ arguments: [String]) throws(HostOptionError) -> RelayHostOptions {
        let values = try pairs(arguments, flags: ["claude-channel"])
        guard let port = values.values["port"] else {
            throw .missing("--port")
        }
        guard let name = values.values["client-identity"], !name.isEmpty else {
            throw .missing("--client-identity")
        }
        return RelayHostOptions(
            port: try Self.port(port, option: "--port"), clientName: name,
            mode: values.flags.contains("claude-channel") ? .claudeChannel : .standard)
    }

    /// A TCP port.
    private static func port(_ text: String, option: String) throws(HostOptionError) -> UInt16 {
        guard let port = UInt16(text), port > 0 else {
            throw .malformed(option, text)
        }
        return port
    }

    /// `--name value` pairs and bare flags; an unknown, repeated or valueless option is refused.
    private static func pairs(_ arguments: [String], flags known: Set<String>) throws(HostOptionError) -> OptionPairs {
        var pairs = OptionPairs(values: [:], flags: [])
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            guard argument.hasPrefix("--") else {
                throw .unknown(argument)
            }
            let name = String(argument.dropFirst(2))
            if known.contains(name) {
                guard pairs.flags.insert(name).inserted else {
                    throw .repeated(argument)
                }
                index += 1
                continue
            }
            guard index + 1 < arguments.count else {
                throw .missing(argument)
            }
            guard pairs.values[name] == nil else {
                throw .repeated(argument)
            }
            pairs.values[name] = arguments[index + 1]
            index += 2
        }
        let allowed: Set<String> = ["port", "client-identity", "access-port"]
        if let unknown = pairs.values.keys.first(where: { !allowed.contains($0) }) {
            throw .unknown("--" + unknown)
        }
        return pairs
    }
}

/// Parsed `--name value` pairs and flags.
private struct OptionPairs {
    /// Values by option name.
    var values: [String: String]
    /// Flags given.
    var flags: Set<String>
}

/// What `--registrations` gives agent access in the host (agent access 7, 6.3; CR-W12-113): the kind table every part
/// of the host reads operations with, the cancel route's values and the identities that take custom-scheme URLs, each
/// production's plus the fixtures' under `fixtures`.
extension RegistrationRelease {
    /// Whether the fixture kinds are registered.
    var registersFixtures: Bool {
        self == .adding(FixtureRegistrations.additions)
    }

    /// The cancel route's values.
    var accessCancels: CancelValues {
        registersFixtures ? CancelValues.production.adding(FixtureRegistrations.cancels) : .production
    }

    /// The identities that open custom-scheme URL elicitations besides `InteractionQuirks`' own.
    var accessURLIdentities: Set<String> {
        registersFixtures ? FixtureRegistrations.urlIdentities : []
    }
}
