internal import Foundation

/// The settings the driver changed, with the value each had before, so `restoreAll` can put them back.
///
/// The journal is a JSON-lines file beside the driver bundle (`Fabric Test Driver.journal.jsonl`), not in a run's
/// folder, so a run that crashed after changing a setting is restored by the next run's `restoreAll` (which
/// `scripts/test.sh platform` sends before and after the suite). Only the first change of each setting is kept: its
/// previous value is the one to restore.
struct SettingsJournal {
    /// The journal file.
    let file: URL

    /// The journal of the driver bundle at `bundleURL`.
    init(bundleURL: URL) {
        let name = bundleURL.deletingPathExtension().lastPathComponent
        file = bundleURL.deletingLastPathComponent().appending(path: "\(name).journal.jsonl")
    }

    /// The journaled previous values, oldest first; lines that do not decode are skipped.
    func entries() -> [SettingValue] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            return []
        }
        return text.split(separator: "\n").compactMap { line in
            try? JSONDecoder().decode(SettingValue.self, from: Data(line.utf8))
        }
    }

    /// Records `previous` unless the same setting is journaled already.
    func record(_ previous: SettingValue) throws(JournalError) {
        guard !entries().contains(where: { $0.isSameSetting(as: previous) }) else {
            return
        }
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
        do {
            let lines = try remaining.map { try JSONEncoder().encode($0) + Data("\n".utf8) }
            try lines.reduce(Data(), +).write(to: file, options: .atomic)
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
        case (.loginItem, _), (.notification, _), (.focus, _): false
        }
    }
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

/// Why the journal could not be written.
enum JournalError: Error, Equatable {
    /// The file could not be written; the reason is kept.
    case unwritable(String)
}
