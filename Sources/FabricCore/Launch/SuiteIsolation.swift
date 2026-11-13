package import Foundation
internal import os

/// Whether a bundle was assembled for a test suite: `scripts/bundle.sh --suite <name>` writes `FabricTestSuite` into its
/// `Info.plist`, and nothing else does.
nonisolated package enum SuiteMark: Sendable, Equatable {
    /// No mark: the real app.
    case production
    /// A test copy assembled for the named suite (`gui`, `platform`, `keychain`, `bench`).
    case suite(String)

    /// The `Info.plist` key.
    package static let key = "FabricTestSuite"

    /// The mark of `bundle`.
    package init(bundle: Bundle) {
        self.init(value: bundle.object(forInfoDictionaryKey: Self.key) as? String)
    }

    /// The mark an `Info.plist` value of `key` gives: a suite for any string, production for none.
    package init(value: String?) {
        switch value {
        case .some(let suite): self = .suite(suite)
        case .none: self = .production
        }
    }
}

/// Why a test copy refuses to run (`SuiteIsolation`). A test copy is compiled as the tests channel, whose names no real
/// identity uses; these refusals are the second barrier, for a copy that was started without a data folder and keychain
/// file of its own, or that reaches a real channel's folder or carries a real channel's identifier.
///
/// It is a `PublicLogValue`: its text is one of the fixed sentences below, which name at most a channel and a folder
/// kind, never a path, an identifier, an environment value or anything a user wrote.
nonisolated package enum SuiteRefusal: Error, Sendable, Equatable, PublicLogValue {
    /// `FABRIC_DATA_ROOT` is unset or empty.
    case noDataRoot
    /// `FABRIC_DATA_ROOT` is not an absolute path.
    case relativeDataRoot
    /// The data root is a real channel's folder, inside one or holds one, once every symbolic link is followed.
    case channelFolder(Channel, ChannelFolderKind)
    /// A symbolic link chain in the data root does not end (more than `SuiteIsolation.linkLimit` links).
    case unresolvableDataRoot
    /// `FABRIC_KEYCHAIN_RUN` is unset or empty, so the copy would use the channel's item names in the login keychain.
    case noKeychainRun
    /// A run's keychain was asked for a channel's namespace, whose items live in the login keychain.
    case channelKeychain
    /// The bundle carries a real channel's identifier, so its Mach service would be the real agent's.
    case channelIdentifier(Channel)
    /// The user's Library folders are unknown, so no data root can be compared with the channel's.
    case libraryUnknown

    /// The one line a refused process logs.
    package var description: String {
        switch self {
        case .noDataRoot: "a test copy started without FABRIC_DATA_ROOT, which would put it on the real app's data folder"
        case .relativeDataRoot: "a test copy started with a FABRIC_DATA_ROOT that is not an absolute path"
        case .channelFolder(let channel, let kind): "a test copy's FABRIC_DATA_ROOT reaches the \(channel.name) channel's real \(kind.name) folder"
        case .unresolvableDataRoot: "a test copy's FABRIC_DATA_ROOT holds a symbolic link chain that does not end"
        case .noKeychainRun: "a test copy started without FABRIC_KEYCHAIN_RUN, which would put it on the real app's keychain items"
        case .channelKeychain: "a test copy asked for the channel's keychain namespace in the login keychain"
        case .channelIdentifier(let channel): "a test copy carries the \(channel.name) channel's bundle identifier, which would reach the real agent"
        case .libraryUnknown: "a test copy cannot find the user's Library folders to compare its data root with"
        }
    }
}

/// Which of a channel's real folders a data root reaches.
nonisolated package enum ChannelFolderKind: Sendable, Equatable {
    /// `~/Library/Application Support/<channel root>`.
    case data
    /// `~/Library/Caches/<channel root>`.
    case caches

    /// The word the refusal uses.
    var name: String {
        switch self {
        case .data: "data"
        case .caches: "caches"
        }
    }
}

/// Where the channels' real folders are.
nonisolated package enum ChannelLocations: Sendable, Equatable {
    /// Under the user's Library: the home directory the process was given and the account's home directory from the user
    /// database, both, so a changed `HOME` cannot hide the real folders.
    case user
    /// Under these two folders (tests).
    case under(applicationSupport: URL, caches: URL)

    /// Every real channel's data and caches folder.
    func folders() throws(SuiteRefusal) -> [(channel: Channel, kind: ChannelFolderKind, folder: URL)] {
        let bases: [(applicationSupport: URL, caches: URL)]
        switch self {
        case .under(let applicationSupport, let caches):
            bases = [(applicationSupport, caches)]
        case .user:
            let manager = FileManager.default
            guard let applicationSupport = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
                let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first
            else {
                throw .libraryUnknown
            }
            var found = [(applicationSupport, caches)]
            if let home = manager.homeDirectory(forUser: NSUserName()) {
                let library = home.appending(path: "Library", directoryHint: .isDirectory)
                found.append(
                    (library.appending(path: "Application Support", directoryHint: .isDirectory), library.appending(path: "Caches", directoryHint: .isDirectory)))
            }
            bases = found
        }
        return bases.flatMap { base in
            Channel.real.flatMap { channel in
                [
                    (channel, ChannelFolderKind.data, base.applicationSupport.appending(path: channel.dataRootName, directoryHint: .isDirectory)),
                    (channel, ChannelFolderKind.caches, base.caches.appending(path: channel.dataRootName, directoryHint: .isDirectory)),
                ]
            }
        }
    }
}

/// What a process of a bundle may run on (backbone 1.4.1): the real app runs on its channel's folder and keychain, and a
/// test copy only on a data root and keychain run of its own.
nonisolated package enum ProcessIsolation: Sendable, Equatable {
    /// The real app.
    case production
    /// A test copy on its own data root and keychain run.
    case suite(SuiteIsolation)

    /// The isolation of a process of a bundle marked `mark` started with `environment`; a test copy without a data root
    /// and keychain run of its own is refused.
    package static func of(mark: SuiteMark, environment: [String: String], locations: ChannelLocations = .user) throws(SuiteRefusal) -> ProcessIsolation {
        switch mark {
        case .production: .production
        case .suite: .suite(try SuiteIsolation.check(environment: environment, locations: locations))
        }
    }
}

/// The data root and keychain run of a test copy, checked against the channels' real folders.
///
/// Every test copy ("suite bundle") is compiled as the tests channel, so its default folder and keychain names are no
/// person's; it carries a real channel's identifier only when its runner copied it there (the acceptance runner's
/// notification identity). Its runner gives it `FABRIC_DATA_ROOT` and `FABRIC_KEYCHAIN_RUN`; a copy started any other
/// way (LaunchServices for a notification click, a `matrix:` link, the Finder, `open`; launchd for a job it registered;
/// an agent passing on too little) arrives without them and would fall back to its channel's default folder and
/// keychain items. `refuseUnlessIsolated()` is the first statement of every executable that opens the store, the
/// keychain or Mach services, and exits such a copy
/// before anything else runs; the launch options of the roles refuse the same states as typed errors.
///
/// The data root is compared after following every symbolic link it holds, and by file identity (device and inode) of
/// the deepest folder of each that exists, so a link, a firmlink (`/System/Volumes/Data/Users/...`) or another case
/// cannot reach the real folder; a root inside a real folder or holding one is refused too. Names below the deepest
/// existing folder are compared without case, as APFS does. The user's Library is where Foundation says, and
/// `CFFIXED_USER_HOME` moves Foundation's answer (the user database's home included), so a root that passes through a
/// channel's folder name under any `Library` (`Library/Application Support/Fabric Dev`, `Library/Caches/Fabric`) is
/// refused wherever that Library is.
///
/// ```swift
/// SuiteIsolation.refuseUnlessIsolated()                                   // main.swift, before the role
/// let isolation = try ProcessIsolation.of(mark: SuiteMark(bundle: .main), environment: environment)
/// ```
nonisolated package struct SuiteIsolation: Sendable, Equatable {
    /// The data root variable.
    package static let dataRootVariable = "FABRIC_DATA_ROOT"
    /// The keychain run variable.
    package static let keychainRunVariable = "FABRIC_KEYCHAIN_RUN"
    /// The most symbolic links one data root may pass through, as the kernel's `MAXSYMLINKS`.
    static let linkLimit = 32

    /// The data root, as the environment named it.
    package let root: URL
    /// The keychain run, `app.fabric.test.<run>`.
    package let keychainRun: String

    /// The data root and keychain run `environment` names, refused unless both are there and the root reaches no
    /// channel's real folder under `locations`.
    package static func check(environment: [String: String], locations: ChannelLocations = .user) throws(SuiteRefusal) -> SuiteIsolation {
        guard let path = environment[dataRootVariable], !path.isEmpty else {
            throw .noDataRoot
        }
        let root = URL(filePath: path, directoryHint: .isDirectory)
        try admit(path, locations: locations)
        guard let run = environment[keychainRunVariable], !run.isEmpty else {
            throw .noKeychainRun
        }
        return SuiteIsolation(root: root, keychainRun: run)
    }

    /// Refuses `path` as a test copy's folder unless it is absolute and reaches no channel's real folder under
    /// `locations` (the app's benchmark root uses it too).
    package static func admit(_ path: String, locations: ChannelLocations = .user) throws(SuiteRefusal) {
        guard path.hasPrefix("/") else {
            throw .relativeDataRoot
        }
        let root = try ResolvedPath(path)
        if let (channel, kind) = root.namedChannelFolder() {
            throw .channelFolder(channel, kind)
        }
        for (channel, kind, folder) in try locations.folders() {
            let real = try ResolvedPath(folder.path(percentEncoded: false))
            if root.isWithin(real) || real.isWithin(root) {
                throw .channelFolder(channel, kind)
            }
        }
    }

    /// Refuses a test copy that carries a real channel's bundle identifier: the bundled helper and the platform probe read no
    /// data root, and reach the Mach service and the background item that identifier names.
    package static func checkIdentity(mark: SuiteMark, bundleIdentifier: String) throws(SuiteRefusal) {
        guard case .suite = mark, let channel = Channel.real.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        throw .channelIdentifier(channel)
    }

    /// The first statement of the bundled executable: a test copy of `bundle` without a data root and keychain run of
    /// its own logs why and exits with `EX_CONFIG` before anything else runs; the real app continues untouched.
    package static func refuseUnlessIsolated(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) {
        do {
            _ = try ProcessIsolation.of(mark: SuiteMark(bundle: bundle), environment: environment)
        } catch {
            refuse(error)
        }
    }

    /// Logs `refusal` as the process's one line, on `Log.launch` and on standard error, and exits with `EX_CONFIG`.
    package static func refuse(_ refusal: SuiteRefusal) -> Never {
        Log.launch.fault("refused to start: \(refusal, privacy: .public)")
        FileHandle.standardError.write(Data("fabric: refused to start: \(refusal.description)\n".utf8))
        exit(EX_CONFIG)
    }
}

/// An absolute path with every symbolic link the file system holds in it followed, as the kernel would follow them.
nonisolated struct ResolvedPath: Sendable, Equatable {
    /// The components below `/`.
    let components: [String]

    /// Resolves `path`, which is absolute: `.` and empty components are dropped, `..` leaves the folder resolved so far,
    /// and each existing link is replaced by its target; components below the first one that does not exist stay.
    init(_ path: String) throws(SuiteRefusal) {
        var resolved: [String] = []
        var pending = Array(Self.split(path).reversed())
        var links = 0
        while let next = pending.popLast() {
            switch next {
            case "", ".":
                continue
            case "..":
                _ = resolved.popLast()
                continue
            default:
                break
            }
            let candidate = resolved + [next]
            guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: Self.path(of: candidate)) else {
                resolved = candidate
                continue
            }
            links += 1
            guard links <= SuiteIsolation.linkLimit else {
                throw .unresolvableDataRoot
            }
            if target.hasPrefix("/") {
                resolved = []
            }
            pending.append(contentsOf: Self.split(target).reversed())
        }
        components = resolved
    }

    /// Whether this path is `outer` or inside it: some existing folder of this path is the deepest existing folder of
    /// `outer` (by device and inode), and what follows it here starts with the rest of `outer`, compared without case.
    func isWithin(_ outer: ResolvedPath) -> Bool {
        var base = outer.components.count
        var baseIdentity = Self.identity(of: outer.components)
        while baseIdentity == nil, base > 0 {
            base -= 1
            baseIdentity = Self.identity(of: Array(outer.components.prefix(base)))
        }
        guard let baseIdentity else {
            return false
        }
        let rest = outer.components.dropFirst(base).map { $0.lowercased() }
        for depth in 0...components.count {
            guard let identity = Self.identity(of: Array(components.prefix(depth))) else {
                return false
            }
            if identity == baseIdentity, components.dropFirst(depth).map({ $0.lowercased() }).starts(with: rest) {
                return true
            }
        }
        return false
    }

    /// The real channel folder this path passes through by name under any `Library` folder, compared without case:
    /// `Library/Application Support/<channel root>` or `Library/Caches/<channel root>`.
    func namedChannelFolder() -> (Channel, ChannelFolderKind)? {
        let folded = components.map { $0.lowercased() }
        for start in folded.indices.dropLast(2) where folded[start] == "library" {
            let kind: ChannelFolderKind
            switch folded[start + 1] {
            case "application support": kind = .data
            case "caches": kind = .caches
            default: continue
            }
            if let channel = Channel.real.first(where: { $0.dataRootName.lowercased() == folded[start + 2] }) {
                return (channel, kind)
            }
        }
        return nil
    }

    /// The device and inode of the existing item at `components`, or none.
    private static func identity(of components: [String]) -> FileIdentity? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path(of: components)),
            let device = attributes[.systemNumber] as? NSNumber, let inode = attributes[.systemFileNumber] as? NSNumber
        else {
            return nil
        }
        return FileIdentity(device: device.int64Value, inode: inode.uint64Value)
    }

    /// The absolute path of `components`.
    private static func path(of components: [String]) -> String {
        "/" + components.joined(separator: "/")
    }

    /// The components of `path` between its slashes.
    private static func split(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }
}

/// One file system item's identity.
nonisolated struct FileIdentity: Sendable, Equatable {
    /// `st_dev`.
    let device: Int64
    /// `st_ino`.
    let inode: UInt64
}

extension Channel {
    /// The word a refusal uses.
    var name: String {
        switch self {
        case .release: "release"
        case .development: "development"
        case .tests: "tests"
        }
    }
}
