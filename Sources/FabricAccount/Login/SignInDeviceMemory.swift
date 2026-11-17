package import FabricAPI
package import FabricCore
package import Foundation
internal import Synchronization
internal import os

/// The device ID the next sign-in on a server asks for, kept from the moment an attempt chose it until a sign-in on that
/// server finished with it.
///
/// A request that spends a single-use token (the login token, the OAuth code, the device code) may have signed in at the
/// server although its answer never came: the server then holds a session for the device that attempt named, and nobody
/// holds its tokens. Every attempt on that server asks for the same device ID until one finishes, so the next sign-in
/// takes that session's place (client-server API, "Relationship between access tokens and devices": a client that sets
/// the device ID makes the server invalidate the tokens previously assigned to that device) and no session nobody uses
/// stays in the person's list. Device IDs are per user: a leftover of another user than the one who signs in next stays at
/// the server, under the name of an unfinished Fabric sign-in.
///
/// The ID is kept per homeserver (`HomeserverURL.baseText`), with no time limit: nothing reads the Mac's clock for it,
/// and an old ID does no harm (it only names the device the next sign-in asks for). It is forgotten once a sign-in on
/// that server finished with it, whoever signed in.
package protocol SignInDeviceMemory: Sendable {
    /// The device ID an earlier attempt on `homeserver` chose and no sign-in there has finished with, if any.
    func device(on homeserver: HomeserverURL) -> DeviceId?
    /// Keeps `device` as the one the next attempt on `homeserver` asks for.
    func remember(_ device: DeviceId, on homeserver: HomeserverURL)
    /// Forgets the device ID kept for `homeserver`: a sign-in there finished with it.
    func forget(on homeserver: HomeserverURL)
}

/// The device IDs kept in memory: a test's, or a part that never signs in (a guest's upgrade names its own device).
package final class HeldSignInDevices: SignInDeviceMemory {
    /// The kept IDs by server.
    private let kept = Mutex<[String: DeviceId]>([:])

    /// A memory holding nothing.
    package init() {}

    /// The device ID kept for `homeserver`.
    package func device(on homeserver: HomeserverURL) -> DeviceId? {
        kept.withLock { $0[homeserver.baseText] }
    }

    /// Keeps `device` for `homeserver`.
    package func remember(_ device: DeviceId, on homeserver: HomeserverURL) {
        kept.withLock { $0[homeserver.baseText] = device }
    }

    /// Forgets the device ID kept for `homeserver`.
    package func forget(on homeserver: HomeserverURL) {
        _ = kept.withLock { $0.removeValue(forKey: homeserver.baseText) }
    }
}

/// The device IDs kept in a file of the app's folder (`FabricPaths.signInDevices`), so a person who quits between an
/// attempt whose end is unknown and the next one still gets the same device: a JSON object from each server's base URL
/// to the device ID, written whole and atomically on every change. A file that cannot be read counts as empty and a
/// write that fails is logged: the IDs are then kept in memory for this run, and the cost of losing one is the leftover
/// session it was kept to replace.
package final class FileSignInDevices: SignInDeviceMemory {
    /// The file.
    private let file: URL
    /// The kept IDs by server, read from the file on first use.
    private let kept = Mutex<[String: DeviceId]?>(nil)

    /// A memory kept in `file`.
    package init(file: URL) {
        self.file = file
    }

    /// The device ID kept for `homeserver`.
    package func device(on homeserver: HomeserverURL) -> DeviceId? {
        kept.withLock { kept in Self.loaded(&kept, from: file)[homeserver.baseText] }
    }

    /// Keeps `device` for `homeserver` and writes the file.
    package func remember(_ device: DeviceId, on homeserver: HomeserverURL) {
        change { $0[homeserver.baseText] = device }
    }

    /// Forgets the device ID kept for `homeserver` and writes the file.
    package func forget(on homeserver: HomeserverURL) {
        change { $0.removeValue(forKey: homeserver.baseText) }
    }

    /// Applies `edit` to the kept IDs and writes them.
    private func change(_ edit: (inout [String: DeviceId]) -> Void) {
        let file = file
        kept.withLock { kept in
            var current = Self.loaded(&kept, from: file)
            edit(&current)
            kept = current
            Self.write(current, to: file)
        }
    }

    /// The kept IDs, read from `file` the first time.
    private static func loaded(_ kept: inout [String: DeviceId]?, from file: URL) -> [String: DeviceId] {
        if let kept {
            return kept
        }
        let read = Self.read(file)
        kept = read
        return read
    }

    /// The IDs in `file`; none when it is absent or unreadable, and an entry that is no device ID is left out.
    private static func read(_ file: URL) -> [String: DeviceId] {
        guard let data = try? Data(contentsOf: file) else {
            return [:]
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
            Log.identity.error("the sign-in devices file could not be read; it counts as empty")
            return [:]
        }
        return object.reduce(into: [:]) { ids, entry in
            if let device = try? DeviceId(entry.value) {
                ids[entry.key] = device
            }
        }
    }

    /// Writes `ids` to `file` atomically, in the app's folder, which exists whenever a sign-in runs.
    private static func write(_ ids: [String: DeviceId], to file: URL) {
        do {
            let data = try JSONSerialization.data(withJSONObject: ids.mapValues(\.rawValue), options: [.sortedKeys])
            try data.write(to: file, options: [.atomic])
        } catch {
            Log.identity.error("the sign-in devices file could not be written; the device IDs are kept for this run only")
        }
    }
}
