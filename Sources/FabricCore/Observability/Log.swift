#if DEBUG
    package import Foundation
#endif
internal import os
internal import Synchronization

/// The logging facade: one `LogChannel` per category, all under one subsystem (backbone 7.1).
///
/// The subsystem is `BuildIdentity.bundleIdentifier`, a generated constant rather than `Bundle.main`, so
/// the app, the agent and the host of one build log under one predicate
/// (`log stream --predicate 'subsystem == "app.fabric.mac"'` for the release channel), and test executables and
/// suite bundles, compiled as the tests channel, under `app.fabric.mac.tests`. There is no other way to log: `print`,
/// `NSLog`, `os_log` and file loggers are forbidden (lint L4), and secrets and user text cannot be
/// interpolated at all (7.3).
///
/// A channel takes a `LogMessage`, Fabric's own interpolation type with `os.Logger`'s spelling, rather than an
/// `OSLogMessage`, which only the compiler can read and no code can render (BB 7.6, CR-W13-134): every emission is
/// rendered once, written to the unified log with each value's privacy, and in debug builds handed to every listening
/// `LogTap` with its values in full.
///
/// ```swift
/// Log.sync.info("batch applied: \(count, privacy: .public) rooms")
/// ```
package enum Log {
    /// Process start, first frame (ES, PN).
    package static let launch = logger(for: .launch)
    /// Locks, generations, handover (PN, DC).
    package static let ownership = logger(for: .ownership)
    /// Store open, transactions, health (DC).
    package static let store = logger(for: .store)
    /// Schema steps and data jobs (DC).
    package static let migration = logger(for: .migration)
    /// Sync requests, batches, positions, gaps (DC).
    package static let sync = logger(for: .sync)
    /// Timeline windows, pagination, repair (DC).
    package static let timeline = logger(for: .timeline)
    /// Intents and commands (DC).
    package static let intents = logger(for: .intents)
    /// Olm, Megolm, keys, decryption outcomes (EI).
    package static let crypto = logger(for: .crypto)
    /// Verification and cross-signing (EI).
    package static let verification = logger(for: .verification)
    /// Backup and secret storage (EI).
    package static let backup = logger(for: .backup)
    /// Credentials, login, logout, Keychain (EI).
    package static let identity = logger(for: .identity)
    /// Requests, coordinator, transfers (ES).
    package static let network = logger(for: .network)
    /// Media fetch and decode (ES).
    package static let media = logger(for: .media)
    /// Calls (ES).
    package static let voip = logger(for: .voip)
    /// Search index and queries (DC).
    package static let search = logger(for: .search)
    /// Ledger, poster, health notices (PN).
    package static let notifications = logger(for: .notifications)
    /// Push rule evaluation (PN).
    package static let push = logger(for: .push)
    /// Agent registration, OS events, log export (PN).
    package static let platform = logger(for: .platform)
    /// Views and view models (ES).
    package static let ui = logger(for: .ui)
    /// Agent access: connections, calls, approvals (AA 13).
    package static let agentAccess = logger(for: .agentAccess)
    /// Hover: each change of what the pointer hovers in a list, the transcript or a page of buttons, by kind (ES).
    package static let hover = logger(for: .hover)
    /// Main-window moves, display transitions and frame requests.
    package static let windowMove = logger(for: .windowMove)

    /// The channel of `category` under Fabric's subsystem.
    package static func logger(for category: LogCategory) -> LogChannel {
        LogChannel(category: category)
    }
}

/// Fixed log categories (backbone 7.1). One per area; owners use their own.
package enum LogCategory: String, Sendable, CaseIterable {
    /// Process start, first frame (ES, PN).
    case launch
    /// Locks, generations, handover (PN, DC).
    case ownership
    /// Store open, transactions, health (DC).
    case store
    /// Schema steps and data jobs (DC).
    case migration
    /// Sync requests, batches, positions, gaps (DC).
    case sync
    /// Timeline windows, pagination, repair (DC).
    case timeline
    /// Intents and commands (DC).
    case intents
    /// Olm, Megolm, keys, decryption outcomes (EI).
    case crypto
    /// Verification and cross-signing (EI).
    case verification
    /// Backup and secret storage (EI).
    case backup
    /// Credentials, login, logout, Keychain (EI).
    case identity
    /// Requests, coordinator, transfers (ES).
    case network
    /// Media fetch and decode (ES).
    case media
    /// Calls (ES).
    case voip
    /// Search index and queries (DC).
    case search
    /// Ledger, poster, health notices (PN).
    case notifications
    /// Push rule evaluation (PN).
    case push
    /// Agent registration, OS events, log export (PN).
    case platform
    /// Views and view models (ES).
    case ui
    /// Agent access: connections, calls, approvals (AA 13; appended, CR-W12-50).
    case agentAccess
    /// Hover: each change of what the pointer hovers, by kind and class name only, a few lines a second at most (ES;
    /// appended for the real-pointer trace of 2026-11-13).
    case hover
    /// Main-window moves, display transitions and frame requests.
    case windowMove
}

/// The levels of backbone 7.1, in rising order of weight.
package enum LogLevel: Int, Sendable, CaseIterable, Comparable {
    /// Per-event and per-row detail; not persisted by default.
    case debug
    /// Request start and end, batch sizes, retry scheduling.
    case info
    /// State changes worth reading hours later.
    case notice
    /// Failures after classification.
    case error
    /// Broken invariants.
    case fault

    /// Orders levels by weight, so a test can ask for `notice` or above.
    package static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    /// The unified log's type of the level: `notice` is the unified log's default type, the lowest that is persisted.
    var osType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .error: .error
        case .fault: .fault
        }
    }
}

/// One category's logger: `os.Logger`'s five levels over `LogMessage`.
package struct LogChannel: Sendable {
    /// The category every emission of the channel carries.
    package let category: LogCategory
    /// The unified log's handle of the category, which also answers whether a level is enabled.
    private let handle: OSLog
    /// The logger over `handle`.
    private let logger: Logger

    /// The channel of `category` under `BuildIdentity.bundleIdentifier`.
    fileprivate init(category: LogCategory) {
        self.category = category
        handle = OSLog(subsystem: BuildIdentity.bundleIdentifier, category: category.rawValue)
        logger = Logger(handle)
    }

    /// Logs `message` at `debug`.
    package func debug(_ message: LogMessage) {
        emit(message, at: .debug)
    }

    /// Logs `message` at `info`.
    package func info(_ message: LogMessage) {
        emit(message, at: .info)
    }

    /// Logs `message` at `notice` (the unified log's default level).
    package func notice(_ message: LogMessage) {
        emit(message, at: .notice)
    }

    /// Logs `message` at `error`.
    package func error(_ message: LogMessage) {
        emit(message, at: .error)
    }

    /// Logs `message` at `fault`.
    package func fault(_ message: LogMessage) {
        emit(message, at: .fault)
    }

    /// Renders `message` once, when the unified log takes `level` or a tap listens, and hands it to both: the values are
    /// evaluated a single time, as `os.Logger` evaluates them, and never when nobody would read them.
    private func emit(_ message: LogMessage, at level: LogLevel) {
        #if DEBUG
            let taps = LogTap.listening
        #endif
        let enabled = handle.isEnabled(type: level.osType)
        #if DEBUG
            guard enabled || !taps.isEmpty else {
                return
            }
        #else
            guard enabled else {
                return
            }
        #endif
        let rendered = message.rendered()
        #if DEBUG
            LogRepeatGuard.count(category, text: rendered.publicText)
            if !taps.isEmpty {
                let record = LogRecord(
                    level: level, category: category, text: rendered.fullText, publicText: rendered.publicText, origin: LogOrigin.current)
                for tap in taps {
                    tap.receive(record)
                }
            }
        #endif
        if enabled {
            UnifiedLogShape(rendered).write(to: logger, type: level.osType)
        }
    }
}

/// How the unified log shows an interpolated value (backbone 7.2): `os.Logger`'s privacy, spelled as it is.
package struct LogPrivacy: Sendable, Equatable {
    /// The value in clear.
    package static let `public` = LogPrivacy(rule: .fixed(.none))
    /// The value redacted as `<private>`.
    package static let `private` = LogPrivacy(rule: .fixed(.redacted))
    /// `os.Logger`'s default: numbers and Booleans in clear, everything else redacted.
    package static let auto = LogPrivacy(rule: .automatic)

    /// How the mask is chosen.
    let rule: LogPrivacyRule

    /// A private value under `mask`: `.hash` shows a hash of it, so equal values correlate and none is readable.
    package static func `private`(mask: LogPrivacyMask) -> LogPrivacy {
        switch mask {
        case .hash: LogPrivacy(rule: .fixed(.hashed))
        }
    }

    /// The mask of a value of type `Value` under this privacy.
    func mask<Value>(for _: Value.Type) -> LogMask {
        switch rule {
        case .fixed(let mask): mask
        case .automatic: Value.self is any Numeric.Type || Value.self == Bool.self ? .none : .redacted
        }
    }
}

/// The privacy of a value whose type is not marked safe to print (`PublicLogValue`): `.private`, `.private(mask:)` or
/// `.auto`, never `.public`, so writing `.public` for such a value does not compile.
package struct HiddenLogPrivacy: Sendable, Equatable {
    /// The privacy it stands for.
    let privacy: LogPrivacy

    /// The value redacted as `<private>`.
    package static let `private` = HiddenLogPrivacy(privacy: .private)
    /// `os.Logger`'s default: numbers and Booleans in clear, everything else redacted.
    package static let auto = HiddenLogPrivacy(privacy: .auto)

    /// A private value under `mask`.
    package static func `private`(mask: LogPrivacyMask) -> HiddenLogPrivacy {
        HiddenLogPrivacy(privacy: .private(mask: mask))
    }
}

/// How a `LogPrivacy` picks a value's mask.
enum LogPrivacyRule: Sendable, Equatable {
    /// Always this mask.
    case fixed(LogMask)
    /// By the value's type, as `os.Logger`'s `.auto`.
    case automatic
}

/// The masks a private value can carry (backbone 7.2).
package enum LogPrivacyMask: Sendable, Equatable {
    /// A hash of the value: correlatable, not readable.
    case hash
}

/// What the unified log shows of a value: the value, `<private>`, or its hash.
enum LogMask: Sendable, Equatable {
    /// The value itself.
    case none
    /// `<private>`.
    case redacted
    /// `<mask.hash: …>`.
    case hashed
}

/// A log line with its interpolated values and their privacy, written as `os.Logger`'s are
/// (`"applied \(count, privacy: .public) rooms"`). Values are taken as `os.Logger` takes them, as escaping autoclosures,
/// so a message nobody reads evaluates nothing.
///
/// A value is shown in clear (`.public`) only when it is a `String` the call site took from a named property, a
/// `PublicLogValue` (numbers, durations and types reviewed as safe to print), or its shape through `\(cases: value)`;
/// any other `CustomStringConvertible` value takes `HiddenLogPrivacy`, which has no `.public`, so writing one does not
/// compile, and lint L47 refuses a `.public` string built by printing a value (`String(describing:)`, a description).
///
/// Only `String`, `CustomStringConvertible` and metatype values interpolate. The wrapper types of 7.3 conform to none
/// of them, so passing one fails to compile with the missing `CustomStringConvertible` conformance, as with
/// `os.Logger`. `scripts/check-unloggable.sh` type-checks every wrapper through `Log` (`Log.platform.debug("\(value)")`)
/// as well as through `os.Logger`, so an overload added here that accepts a wrapper (an unconstrained generic one, say)
/// fails that check. A value without a privacy is `.auto`: numbers and Booleans in clear, everything else redacted.
package struct LogMessage: ExpressibleByStringInterpolation {
    /// The message's parts in order.
    let segments: [LogSegment]

    /// A message of one literal.
    package init(stringLiteral value: String) {
        segments = [.literal(value)]
    }

    /// A message built by interpolation.
    package init(stringInterpolation: LogInterpolation) {
        segments = stringInterpolation.segments
    }

    /// The message with every value evaluated once.
    func rendered() -> RenderedLogMessage {
        RenderedLogMessage(
            segments.flatMap { segment in
                switch segment {
                case .literal(let text): [RenderedLogSegment(text: text, mask: .none)]
                case .value(let value, let mask): [RenderedLogSegment(text: value(), mask: mask)]
                case .structure(let parts): parts()
                }
            })
    }
}

/// The interpolation of `LogMessage`: `os.Logger`'s `appendInterpolation(_:privacy:)` for the values Fabric's call sites
/// log.
package struct LogInterpolation: StringInterpolationProtocol {
    /// The parts so far.
    fileprivate(set) var segments: [LogSegment] = []

    /// An empty interpolation.
    package init(literalCapacity: Int, interpolationCount: Int) {
        segments.reserveCapacity(interpolationCount * 2 + 1)
    }

    /// Appends literal text, which is always public.
    package mutating func appendLiteral(_ literal: String) {
        guard !literal.isEmpty else {
            return
        }
        segments.append(.literal(literal))
    }

    /// Appends a string under `privacy`.
    package mutating func appendInterpolation(_ value: @autoclosure @escaping () -> String, privacy: LogPrivacy = .auto) {
        segments.append(.value(value, privacy.mask(for: String.self)))
    }

    /// Appends a value's `description` under `privacy`, which is never `.public`: a type is shown in clear only when it
    /// is marked safe to print (`PublicLogValue`) or through `\(cases:)`. Disfavoured, so a `PublicLogValue` written
    /// without a privacy, or with a private one, takes its own overload instead of being ambiguous.
    @_disfavoredOverload
    package mutating func appendInterpolation<Value: CustomStringConvertible>(
        _ value: @autoclosure @escaping () -> Value, privacy: HiddenLogPrivacy = .auto
    ) {
        segments.append(.value({ value().description }, privacy.privacy.mask(for: Value.self)))
    }

    /// Appends the `description` of a value whose type is marked safe to print, under `privacy`, `.public` included.
    package mutating func appendInterpolation<Value: PublicLogValue>(_ value: @autoclosure @escaping () -> Value, privacy: LogPrivacy = .auto) {
        segments.append(.value({ value().description }, privacy.mask(for: Value.self)))
    }

    /// Appends an integer under `privacy`; a literal (`\(7)`) takes this one rather than the generic ones.
    package mutating func appendInterpolation(_ value: @autoclosure @escaping () -> Int, privacy: LogPrivacy = .auto) {
        segments.append(.value({ value().description }, privacy.mask(for: Int.self)))
    }

    /// Appends a floating-point number under `privacy`; a literal (`\(2.5)`) takes this one.
    package mutating func appendInterpolation(_ value: @autoclosure @escaping () -> Double, privacy: LogPrivacy = .auto) {
        segments.append(.value({ value().description }, privacy.mask(for: Double.self)))
    }

    /// Appends a Boolean under `privacy`; a literal (`\(true)`) takes this one.
    package mutating func appendInterpolation(_ value: @autoclosure @escaping () -> Bool, privacy: LogPrivacy = .auto) {
        segments.append(.value({ value().description }, privacy.mask(for: Bool.self)))
    }

    /// Appends a value's shape (`LogCases`): its case names and numbers in clear, its identifiers hash-masked, its text
    /// redacted, any other struct or class by its type name. The way an error or an outcome reaches a log line.
    package mutating func appendInterpolation(cases value: @autoclosure @escaping () -> Any?) {
        segments.append(.structure({ LogCases.segments(of: value()) }))
    }

    /// Appends a type's name under `privacy` (a metatype is public under `.auto`, as in `os.Logger`).
    package mutating func appendInterpolation(_ value: @autoclosure @escaping () -> Any.Type, privacy: LogPrivacy = .auto) {
        let mask: LogMask =
            switch privacy.rule {
            case .fixed(let mask): mask
            case .automatic: .none
            }
        segments.append(.value({ String(describing: value()) }, mask))
    }
}

/// One part of a `LogMessage`.
enum LogSegment {
    /// Literal text of the call site.
    case literal(String)
    /// An interpolated value, evaluated when the message is rendered, and what the unified log shows instead of it.
    case value(() -> String, LogMask)
    /// An interpolated value's shape (`\(cases:)`), evaluated when the message is rendered into its own parts.
    case structure(() -> [RenderedLogSegment])
}

/// One part of a rendered message: its text and what the unified log shows of it.
struct RenderedLogSegment: Sendable, Equatable {
    /// The text.
    let text: String
    /// What the unified log shows instead of it (`none` for literals and public values).
    let mask: LogMask
}

/// A message whose values were evaluated.
struct RenderedLogMessage: Sendable, Equatable {
    /// The parts in order.
    let segments: [RenderedLogSegment]

    /// A message of `segments`.
    init(_ segments: [RenderedLogSegment]) {
        self.segments = segments
    }

    /// The whole text, every value in full: what a tap records.
    var fullText: String {
        segments.map(\.text).joined()
    }

    /// The text as the unified log shows it to a reader without the private data: literals and public values in clear,
    /// each redacted value as `<private>` and each hashed one as `<mask.hash>` (the hash itself is the log's own).
    var publicText: String {
        segments.map { segment in
            switch segment.mask {
            case .none: segment.text
            case .redacted: "<private>"
            case .hashed: "<mask.hash>"
            }
        }.joined()
    }
}

/// A rendered message as the unified log takes it: the public text before the first hidden value, then each hidden value
/// with the public text after it.
///
/// `os.Logger` takes only messages whose shape the compiler knows, so every shape is one of `write(to:type:)`'s
/// literal calls: no hidden value, one or two, each redacted or hashed. A message with more hidden values keeps the
/// first as it is and joins the rest, with the public text between them, into one redacted value: privacy is only ever
/// strengthened, never weakened. Fabric's call sites hide one value at most (backbone 7.2).
struct UnifiedLogShape: Sendable, Equatable {
    /// The most hidden values a shape keeps apart.
    static let separateValues = 2

    /// The public text before the first hidden value.
    let head: String
    /// The hidden values in order, at most `separateValues`.
    let hidden: [HiddenLogValue]

    /// The shape of `message`.
    init(_ message: RenderedLogMessage) {
        var head = ""
        var hidden: [HiddenLogValue] = []
        for segment in message.segments {
            switch segment.mask {
            case .none:
                if let last = hidden.popLast() {
                    hidden.append(HiddenLogValue(text: last.text, mask: last.mask, tail: last.tail + segment.text))
                } else {
                    head += segment.text
                }
            case .redacted, .hashed:
                if hidden.count == Self.separateValues, let last = hidden.popLast() {
                    hidden.append(HiddenLogValue(text: last.text + last.tail + segment.text, mask: .redacted, tail: ""))
                } else {
                    hidden.append(HiddenLogValue(text: segment.text, mask: segment.mask, tail: ""))
                }
            }
        }
        self.head = head
        self.hidden = hidden
    }

    /// Writes the shape to `logger` at `type`, each hidden value under its mask and all text between them public.
    func write(to logger: Logger, type: OSLogType) {
        switch hidden.count {
        case 0:
            logger.log(level: type, "\(head, privacy: .public)")
        case 1:
            let value = hidden[0]
            switch value.mask {
            case .hashed:
                logger.log(level: type, "\(head, privacy: .public)\(value.text, privacy: .private(mask: .hash))\(value.tail, privacy: .public)")
            case .redacted, .none:
                logger.log(level: type, "\(head, privacy: .public)\(value.text, privacy: .private)\(value.tail, privacy: .public)")
            }
        default:
            let first = hidden[0]
            let second = hidden[1]
            switch (first.mask, second.mask) {
            case (.hashed, .hashed):
                logger.log(
                    level: type,
                    "\(head, privacy: .public)\(first.text, privacy: .private(mask: .hash))\(first.tail, privacy: .public)\(second.text, privacy: .private(mask: .hash))\(second.tail, privacy: .public)"
                )
            case (.hashed, .redacted), (.hashed, .none):
                logger.log(
                    level: type,
                    "\(head, privacy: .public)\(first.text, privacy: .private(mask: .hash))\(first.tail, privacy: .public)\(second.text, privacy: .private)\(second.tail, privacy: .public)"
                )
            case (.redacted, .hashed), (.none, .hashed):
                logger.log(
                    level: type,
                    "\(head, privacy: .public)\(first.text, privacy: .private)\(first.tail, privacy: .public)\(second.text, privacy: .private(mask: .hash))\(second.tail, privacy: .public)"
                )
            case (.redacted, .redacted), (.redacted, .none), (.none, .redacted), (.none, .none):
                logger.log(
                    level: type,
                    "\(head, privacy: .public)\(first.text, privacy: .private)\(first.tail, privacy: .public)\(second.text, privacy: .private)\(second.tail, privacy: .public)"
                )
            }
        }
    }
}

/// A value the unified log does not show in clear, and the public text after it.
struct HiddenLogValue: Sendable, Equatable {
    /// The value.
    let text: String
    /// What the unified log shows instead (`redacted` or `hashed`).
    let mask: LogMask
    /// The public text up to the next hidden value or the end.
    let tail: String
}

#if DEBUG
    /// Every Fabric emission of this process while it listens, rendered with every value in full, private ones included
    /// (backbone 7.6, BB-A17): the in-process oracle of the secrets audit and of the emission counts of 7.1, which the
    /// unified log, written by `logd` on its own schedule, cannot be (docs/TESTING.md rule 2). Debug builds only.
    ///
    /// A tap hears every emission of the process, other tests' included; a record's `origin` names the crash world of
    /// the task that emitted it, so a test counts its own rig's emissions by the rig's root.
    ///
    /// ```swift
    /// try await LogTap.listen { tap in
    ///     try await rig.run()
    ///     #expect(!tap.records.contains { $0.text.contains(secret) })
    /// }
    /// ```
    package final class LogTap: Sendable {
        /// The taps listening now.
        private static let taps = Mutex<[LogTap]>([])

        /// What this tap heard, in emission order per thread.
        private let heard = Mutex<[LogRecord]>([])

        /// A tap that hears nothing until `listen` adds it.
        private init() {}

        /// Runs `body` with a tap that hears every emission from its start until `body` returns.
        package static func listen<Result, Failure: Error>(
            isolation: isolated (any Actor)? = #isolation, _ body: (LogTap) async throws(Failure) -> Result
        ) async throws(Failure) -> Result {
            let tap = LogTap()
            taps.withLock { $0.append(tap) }
            defer { taps.withLock { $0.removeAll { $0 === tap } } }
            return try await body(tap)
        }

        /// The taps listening now.
        static var listening: [LogTap] {
            taps.withLock { $0 }
        }

        /// Every emission heard so far.
        package var records: [LogRecord] {
            heard.withLock { $0 }
        }

        /// Notes `record`.
        func receive(_ record: LogRecord) {
            heard.withLock { $0.append(record) }
        }
    }

    /// One emission a `LogTap` heard.
    package struct LogRecord: Sendable, Equatable {
        /// The level.
        package let level: LogLevel
        /// The category.
        package let category: LogCategory
        /// The message with every value in full, private ones included.
        package let text: String
        /// The message as the unified log shows it without its private data: what any reader of the log or of an
        /// export sees in clear (`<private>` and `<mask.hash>` in place of hidden values).
        package let publicText: String
        /// The crash world of the emitting task.
        package let origin: LogOrigin
    }

    /// Where an emission came from: the crash world of the emitting task, which an in-process rig member's tasks carry
    /// (`CrashPoints.withScope`), or none.
    package enum LogOrigin: Sendable, Equatable {
        /// A task outside every crash scope.
        case outsideAnyCrashWorld
        /// A task of the crash world rooted at this folder.
        case crashWorld(URL)

        /// The origin of the calling task.
        static var current: LogOrigin {
            guard let scope = CrashPoints.scope else {
                return .outsideAnyCrashWorld
            }
            return .crashWorld(scope.world)
        }
    }
#endif

