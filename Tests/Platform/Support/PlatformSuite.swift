import Foundation
import Testing

/// Whether the opt-in `platform` suite runs, and how its checks keep the Mac's settings as they found them.
///
/// The checks register a launchd job, post notifications, touch the login keychain and change notification, Login Items
/// and Focus settings on the owner's Mac (restoring each one), so they run only when `scripts/test.sh platform
/// --opt-in` sets `FABRIC_OPT_IN_SUITE=platform`. They run unattended: every interface step goes through
/// `FabricTestDriver` (PN 4.2), which needs one Accessibility grant, and the driver also answers the scratch
/// identifier's notification permission prompt. Each check records what it observed through a `FactRecord`; outcomes
/// that set a primary branch rather than pass or fail (W0-1 to W0-5, W0-7 to W0-10, W0-12, W0-6 b, K13's shell write,
/// the Focus and permission behaviour) are recorded there and asserted only to be one of the designed branches.
enum PlatformSuite {
    /// True only inside the opted-in platform suite.
    static var isOptedIn: Bool {
        ProcessInfo.processInfo.environment["FABRIC_OPT_IN_SUITE"] == "platform"
    }

    /// The folder every check's facts are written to.
    static var factsFolder: URL {
        get throws(PlatformCheckError) {
            try Repository.runDirectory.appending(path: "platform-facts", directoryHint: .isDirectory)
        }
    }

    /// Restores every setting the driver journaled, from a suite's `deinit` before its teardown unregisters the job (a
    /// Login Items row exists only while the job is registered); a restore that leaves anything changed is recorded as
    /// an issue of the running check, and `SettingsGuard` then tries once more and fails the check if it must.
    static func restoreSettings(using driver: TestDriver) {
        do {
            let report = try driver.restoreAll()
            if !report.remaining.isEmpty {
                Issue.record("settings could not be restored: \(report.remaining)")
            }
        } catch {
            Issue.record("settings could not be restored: \(error)")
        }
    }
}

/// The scope of every platform check: it refuses to start outside the platform run that holds the machine-wide lock
/// (`PlatformState.requireRunLock()`) and while the driver's journal still lists a changed setting that cannot be
/// restored, and after the check (whether it passed, failed or threw) it restores whatever is still journaled
/// and records an issue naming every setting that stays changed. So no check runs on settings an earlier check left
/// changed, and no check ends with a setting changed without failing.
struct SettingsGuard: SuiteTrait, TestTrait, TestScoping {
    /// Applies to every check of the suite, one scope per check.
    var isRecursive: Bool { true }

    /// Runs one check between the two journal checks.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try PlatformState.requireRunLock()
        let driver = try TestDriver.connect()
        try Self.requireNothingChanged(driver, before: test.name)
        do {
            try await function()
        } catch {
            Self.restoreAfter(test.name, using: driver)
            throw error
        }
        Self.restoreAfter(test.name, using: driver)
    }

    /// Restores what an earlier check or run left journaled, and throws when anything stays changed or the journal
    /// cannot be read.
    private static func requireNothingChanged(_ driver: TestDriver, before check: String) throws(PlatformCheckError) {
        switch try driver.journal() {
        case .unreadable(let reason):
            throw .settingsStillChanged("\(check) does not start: the driver's journal cannot be read (\(reason))")
        case .entries(let entries) where entries.isEmpty:
            return
        case .entries:
            let report = try driver.restoreAll()
            guard report.remaining.isEmpty else {
                throw .settingsStillChanged("\(check) does not start while these stay changed: \(report.remaining)")
            }
        }
    }

    /// Restores what the check left journaled; anything that stays changed is an issue of the check.
    private static func restoreAfter(_ check: String, using driver: TestDriver) {
        do {
            switch try driver.journal() {
            case .unreadable(let reason):
                Issue.record("after \(check) the driver's journal cannot be read: \(reason)")
            case .entries(let entries) where entries.isEmpty:
                return
            case .entries:
                let report = try driver.restoreAll()
                if !report.remaining.isEmpty {
                    Issue.record("after \(check) these settings stay changed: \(report.remaining)")
                }
            }
        } catch {
            Issue.record("after \(check) the settings could not be restored: \(error)")
        }
    }
}

/// The trait on the platform suite.
extension Trait where Self == SettingsGuard {
    /// Every check refuses to start on changed settings and restores the settings it changed, loudly.
    static var restoresSettingsAroundEachCheck: Self { SettingsGuard() }
}

/// The observations of one check, written to `<run>/platform-facts/<check>.json` after every observation, so a check
/// that throws half-way still leaves what it saw; `_record` says whether the check reached `finish()`.
///
/// `scripts/test.sh` merges the files into `summary.json` beside each check's pass or fail. A record may also be
/// mirrored to a second file that outlives the run (PN-M8's once-per-machine record, `PlatformState.permissionRecord`).
final class FactRecord {
    /// The run's file of this check.
    private let file: URL
    /// A second file written with the same contents, if any.
    private let mirror: URL?
    /// The observations so far, by key.
    private var fields: [String: FactField] = [:]
    /// Whether the check finished.
    private var state = FactRecordState.incomplete

    /// Starts the record of `check` and writes it at once, empty and incomplete.
    init(_ check: String, mirroredTo mirror: URL? = nil) throws(PlatformCheckError) {
        file = try PlatformSuite.factsFolder.appending(path: "\(check).json")
        self.mirror = mirror
        try write()
    }

    /// Records `value` under `key`, replacing an earlier value, and returns it.
    @discardableResult
    func note<Value: Encodable>(_ key: String, _ value: Value) throws(PlatformCheckError) -> Value {
        fields[key] = .value(try Self.encode(value, key))
        try write()
        return value
    }

    /// Appends `value` to the list under `key` and returns it.
    @discardableResult
    func append<Value: Encodable>(_ key: String, _ value: Value) throws(PlatformCheckError) -> Value {
        let encoded = try Self.encode(value, key)
        fields[key] = switch fields[key] {
        case .list(let earlier): .list(earlier + [encoded])
        case .value, nil: .list([encoded])
        }
        try write()
        return value
    }

    /// Marks the record complete.
    func finish() throws(PlatformCheckError) {
        state = .complete
        try write()
    }

    /// One value as JSON.
    private static func encode(_ value: some Encodable, _ key: String) throws(PlatformCheckError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        do {
            return try encoder.encode(value)
        } catch {
            throw .fileFailed("cannot encode the fact \(key): \(error)")
        }
    }

    /// Writes the record (and its mirror) as pretty-printed JSON with sorted keys.
    private func write() throws(PlatformCheckError) {
        do {
            let values = try fields.mapValues { field in
                switch field {
                case .value(let data): try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
                case .list(let items): try items.map { try JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) }
                }
            }
            let object = values.merging(["_record": state.rawValue]) { current, _ in current }
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try ([file] + [mirror].compactMap { $0 }).forEach { target in
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
            }
        } catch {
            throw .fileFailed("cannot write the facts \(file.lastPathComponent): \(error)")
        }
    }
}

/// One observation of a `FactRecord`, kept as JSON.
enum FactField {
    /// A single value.
    case value(Data)
    /// Values appended one after the other.
    case list([Data])
}

/// Whether a check reached the end of its observations.
enum FactRecordState: String {
    /// It stopped (or is still running) before `finish()`.
    case incomplete
    /// It called `finish()`.
    case complete
}
