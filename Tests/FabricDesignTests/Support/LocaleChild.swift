import AppKit
import FabricTestScratch
import Foundation

/// The child process of set G's locale renders (DESIGN.md 5.3, W13.2): this test bundle, started again through a copy
/// of the Swift Testing helper that sits beside the locale's string table, told by its environment which locale it
/// renders and where to.
///
/// A locale is a property of the process, not of a window: AppKit reads the layout direction once, before its first
/// window, Foundation reads the region and languages once, and the app's strings come from `L10nResolver.main`, which
/// reads the `Localizable.strings` of `Bundle.main` in the user's first language once. So each locale renders in a
/// process of its own, started with the locale as launch arguments (`launchArguments(_:)`), so the locale is set before
/// anything reads it. Its `Bundle.main` is the folder of the helper it was started through (a plain executable's bundle
/// is its folder), so the copy of the helper in a folder holding `<language>.lproj/Localizable.strings` gives the child
/// the app bundle's layout for that language, and the app's strings load from it exactly as they load from
/// `Fabric.app/Contents/Resources` (ES 1.8.13).
enum LocaleChild {
    /// The environment value naming the locale the child renders.
    nonisolated static let variable = "FABRIC_LOCALE_RENDER_CHILD"

    /// The locale this process renders, when it is a child.
    nonisolated static var locale: RenderLocale? {
        ProcessInfo.processInfo.environment[variable].flatMap(RenderLocale.init(rawValue:))
    }

    /// Whether this process is a child.
    nonisolated static var isChild: Bool {
        locale != nil
    }

    /// The launch arguments that set `locale` for a process from its start, as a Mac set to it would: the region, the
    /// first language and, for a right-to-left language, the writing and layout direction, each in the argument domain
    /// (`-Key value`) before any code of the process runs. Setting them later is too late: a test process makes its first
    /// font requests as its bundle loads (FabricTestBeeps' font warm-up), and once it did, Arabic set by the child's test
    /// no longer reached AppKit's layout direction (2026-11-13).
    nonisolated static func launchArguments(_ locale: RenderLocale) -> [String] {
        var arguments = ["-AppleLocale", locale.identifier, "-AppleLanguages", "(\"\(locale.language)\")"]
        if locale.direction == .rightToLeft {
            arguments += ["-AppleTextDirection", "YES", "-NSForceRightToLeftWritingDirection", "YES"]
        }
        return arguments
    }

    /// Takes `locale` as the process's region, first language and, for a right-to-left language, writing and layout
    /// direction, the values the child was started with (`launchArguments(_:)`) set again in the argument domain; the
    /// application's layout direction afterwards, which is the locale's only when AppKit had not read it before.
    @MainActor
    static func take(_ locale: RenderLocale) -> NSUserInterfaceLayoutDirection {
        var domain = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        domain["AppleLocale"] = locale.identifier
        domain["AppleLanguages"] = [locale.language]
        if locale.direction == .rightToLeft {
            domain["AppleTextDirection"] = true
            domain["NSForceRightToLeftWritingDirection"] = true
        }
        UserDefaults.standard.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        return NSApplication.shared.userInterfaceLayoutDirection
    }

    /// Runs the child for `locale`, its renders written into `folder`, until it exits; its exit status and what it
    /// printed (kept in `folder` as `<locale>-child.log`). The helper is copied into a folder of its own beside the
    /// locale's string table (`Tests/FabricDesignTests/Fixtures/Locales/<language>.lproj`). The exit is awaited through
    /// the process's termination handler, which is set before the child starts.
    static func run(_ locale: RenderLocale, into folder: URL) async throws -> LocaleChildEnd {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "--test-bundle-path"), flag + 1 < arguments.count, let helper = arguments.first else {
            throw LocaleChildFailure.unsupportedRunner(arguments)
        }
        let bundle = arguments[flag + 1]
        let app = try TestScratch.newFolder(named: "locale-app-\(locale.rawValue)")
        let helperCopy = app.appending(path: URL(filePath: helper).lastPathComponent, directoryHint: .notDirectory)
        let table = app.appending(path: "\(locale.table).lproj", directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: URL(filePath: helper), to: helperCopy)
        try FileManager.default.copyItem(at: locale.fixture, to: table)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let logURL = folder.appending(path: "\(locale.rawValue)-child.log")
        FileManager.default.createFile(atPath: logURL.path(percentEncoded: false), contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = helperCopy
        process.arguments =
            ["--test-bundle-path", bundle, "--filter", "LocaleRendersChild", bundle, "--testing-library", "swift-testing"] + launchArguments(locale)
        var environment = ProcessInfo.processInfo.environment
        environment[variable] = locale.rawValue
        environment["FABRIC_DESIGN_RENDERS"] = folder.path(percentEncoded: false)
        environment["FABRIC_PENDING_WAITS"] = nil
        process.environment = environment
        process.standardOutput = log
        process.standardError = log
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { ended in
                continuation.resume(returning: ended.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
        try log.close()
        return LocaleChildEnd(status: status, log: (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
    }
}

/// The locales of set G.
enum RenderLocale: String, Sendable, CaseIterable {
    /// German in Germany: the long strings.
    case german = "de-de"
    /// Arabic: right to left, and its own digits.
    case arabic = "ar"

    /// The locale's identifier.
    var identifier: String {
        switch self {
        case .german: "de_DE"
        case .arabic: "ar"
        }
    }

    /// The language the process prefers first.
    var language: String {
        switch self {
        case .german: "de-DE"
        case .arabic: "ar"
        }
    }

    /// The name of the string table's `.lproj` folder.
    var table: String {
        switch self {
        case .german: "de"
        case .arabic: "ar"
        }
    }

    /// The layout and writing direction of the language.
    var direction: NSUserInterfaceLayoutDirection {
        switch self {
        case .german: .leftToRight
        case .arabic: .rightToLeft
        }
    }

    /// The fixture folder of the locale's string table.
    var fixture: URL {
        DesignRepository.root.appending(path: "Tests/FabricDesignTests/Fixtures/Locales/\(table).lproj", directoryHint: .isDirectory)
    }
}

/// How a locale child ended.
struct LocaleChildEnd: Sendable {
    /// Its exit status: 0 once its test passed.
    let status: Int32
    /// What it printed.
    let log: String
}

/// Why a locale child could not start.
enum LocaleChildFailure: Error {
    /// The test process was not started by the Swift Testing helper with a bundle path, so the bundle cannot be run
    /// again.
    case unsupportedRunner([String])
}
