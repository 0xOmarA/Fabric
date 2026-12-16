internal import FabricTestChannel
internal import Foundation

/// The settings the driver changed, with the value each had before, so `restoreAll` can put them back.
///
/// The journal is one JSON-lines file per Mac (`machineWide`: `settings-journal.jsonl` in `stateFolder`), because
/// Focus, Login Items and notification settings belong to the whole machine: a run that crashed after changing a
/// setting is restored by the next run's `restoreAll` (which `scripts/test.sh platform` sends before and after the
/// suite) from whichever worktree or clone it starts, and deleting a checkout's `build/` folder never loses it.
/// `scripts/test.sh` holds the machine-wide run lock beside it, so one platform run at a time writes it. Only the first
/// change of each setting is kept: its previous value is the one to restore.
struct SettingsJournal {
    /// The journal file.
    let file: URL

    /// The folder of the driver's machine-wide state (`Fabric Test Driver` under the user's Application Support), also
    /// holding the runner's lock and PN-M8's record.
    static let stateFolder = URL.applicationSupportDirectory.appending(path: "Fabric Test Driver", directoryHint: .isDirectory)

    /// The one journal of this Mac, used by every driver launch whatever bundle it was started from.
    static let machineWide = SettingsJournal(file: stateFolder.appending(path: "settings-journal.jsonl"))

    /// The journaled previous values, oldest first; none when the file does not exist. A line that does not decode
    /// (written by another version of the driver) is an error, never skipped, because skipping it would let the next
    /// rewrite forget a setting that is still changed.
    func entries() throws(JournalError) -> [SettingValue] {
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return []
        }
        let text: String
        do {
            text = try String(contentsOf: file, encoding: .utf8)
        } catch {
            throw .unreadable(String(describing: error))
        }
        return try text.split(separator: "\n").map { line throws(JournalError) in
            do {
                return try JSONDecoder().decode(SettingValue.self, from: Data(line.utf8))
            } catch {
                throw .undecodable(String(line))
            }
        }
    }

    /// Records `previous` unless the same setting is journaled already.
    func record(_ previous: SettingValue) throws(JournalError) {
        guard try !entries().contains(where: { $0.isSameSetting(as: previous) }) else {
            return
        }
        try createFolder()
        do {
            let line = try JSONEncoder().encode(previous) + Data("\n".utf8)
            if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try Data().write(to: file)
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: line)
        } catch {
            throw .unwritable(String(describing: error))
        }
    }

    /// Replaces the journal with `remaining` (the entries a restore could not put back).
    func replace(with remaining: [SettingValue]) throws(JournalError) {
        try createFolder()
        do {
            let lines = try remaining.map { try JSONEncoder().encode($0) + Data("\n".utf8) }
            try lines.reduce(Data(), +).write(to: file, options: .atomic)
        } catch {
            throw .unwritable(String(describing: error))
        }
    }

    /// Creates the journal's folder when it does not exist yet (the first change on this Mac).
    private func createFolder() throws(JournalError) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw .unwritable(String(describing: error))
        }
    }
}

/// Journal identity of a setting.
extension SettingValue {
    /// Whether `other` names the same setting, whatever its value.
    func isSameSetting(as other: SettingValue) -> Bool {
        switch (self, other) {
        case (.loginItem(let name, _), .loginItem(let otherName, _)): name == otherName
        case (.notification(let app, let setting), .notification(let otherApp, let otherSetting)):
            app.bundleIdentifier == otherApp.bundleIdentifier && setting.kind == otherSetting.kind
        case (.focus, .focus): true
        case (.display(let setting), .display(let other)): setting.kind == other.kind
        case (.loginItem, _), (.notification, _), (.focus, _), (.display, _): false
        }
    }
}

/// The display setting without its value.
extension DisplaySetting {
    /// Which setting this is, without its value.
    var kind: DisplaySettingKind {
        switch self {
        case .increaseContrast: .increaseContrast
        case .reduceTransparency: .reduceTransparency
        case .glassTint: .glassTint
        case .sidebarIconSize: .sidebarIconSize
        }
    }
}

/// The display settings without their values.
enum DisplaySettingKind: Equatable {
    /// "Increase contrast".
    case increaseContrast
    /// "Reduce transparency".
    case reduceTransparency
    /// The Liquid Glass tint.
    case glassTint
    /// "Sidebar icon size".
    case sidebarIconSize
}

/// The setting without its value.
extension NotificationSetting {
    /// Which setting this is, without its value.
    var kind: NotificationSettingKind {
        switch self {
        case .allowNotifications: .allowNotifications
        case .showInNotificationCenter: .showInNotificationCenter
        case .playSound: .playSound
        case .alertStyle: .alertStyle
        }
    }
}

/// The notification settings without their values.
enum NotificationSettingKind: Equatable {
    /// "Allow notifications".
    case allowNotifications
    /// "Show in Notification Center".
    case showInNotificationCenter
    /// "Play sound for notifications".
    case playSound
    /// The alert style.
    case alertStyle
}

/// Why the journal could not be read or written.
enum JournalError: Error, Equatable {
    /// The file exists but could not be read; the reason is kept.
    case unreadable(String)
    /// A line does not decode as a `SettingValue`; the line is kept so the owner can see what it was.
    case undecodable(String)
    /// The file could not be written; the reason is kept.
    case unwritable(String)
}
