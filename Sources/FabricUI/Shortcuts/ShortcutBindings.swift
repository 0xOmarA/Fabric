package import AppKit
internal import Observation

/// The result of proposing a binding.
nonisolated package enum ShortcutBindingCheck: Equatable, Sendable {
    /// The binding can be saved.
    case available
    /// These commands already have the combination.
    case conflict([String])
    /// The shortcut is owned by macOS.
    case reserved
    /// This focus region requires a modifier.
    case modifierRequired
}

/// The local choices layered over the command registry's defaults.
@MainActor
@Observable
package final class ShortcutBindings {
    /// The live app's settings.
    package static let shared = ShortcutBindings(defaults: .standard)
    /// Sent with this bindings object when its current keys change.
    package static let didChange = Notification.Name("FabricShortcutBindingsDidChange")
    /// Local preferences key.
    private static let storageKey = "FabricShortcutBindings"

    /// Only changed and cleared commands are stored. An empty array is a clear.
    private var overrides: [String: [MenuKeyEquivalent]] = [:]
    /// The registry whose command identities can be saved.
    private let commands: [ShortcutCommand]
    /// The app's local defaults database, when persistence is requested.
    private let defaults: UserDefaults?

    /// Loads supported command choices from local settings.
    package init(defaults: UserDefaults? = nil, commands: [ShortcutCommand] = ShortcutRegistry.commands) {
        self.defaults = defaults
        self.commands = commands
        if let data = defaults?.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([String: [MenuKeyEquivalent]].self, from: data) {
            let known = Set(commands.map(\.id))
            overrides = saved.filter { known.contains($0.key) }
            if overrides.count != saved.count { persist() }
        }
    }

    /// All commands changed from their defaults.
    package var changedCount: Int { overrides.count }

    /// The keys in effect for this command.
    package func keys(for command: ShortcutCommand) -> [MenuKeyEquivalent] {
        overrides[command.id] ?? command.defaultKeys
    }

    /// The keys in effect for a command identity.
    package func keys(for id: String) -> [MenuKeyEquivalent] {
        commands.first { $0.id == id }.map { keys(for: $0) } ?? []
    }

    /// The default pointer gesture applies only while this command has no override.
    package func pointerGesture(for command: ShortcutCommand) -> ShortcutPointerGesture? {
        hasOverride(for: command) ? nil : command.pointerDefault
    }

    /// Restores a pointer default specifically, since an empty keyboard assignment also clears it.
    package func resetPointerGesture(for command: ShortcutCommand) {
        guard command.pointerDefault != nil else { return }
        overrides[command.id] = nil
        changed()
    }

    /// Whether a command is customized or cleared.
    package func hasOverride(for command: ShortcutCommand) -> Bool {
        overrides[command.id] != nil
    }

    /// Checks the scope, macOS reservations and other current assignments.
    package func check(_ keys: [MenuKeyEquivalent], for command: ShortcutCommand) -> ShortcutBindingCheck {
        if keys.contains(where: { key in
            ReservedShortcuts.all.contains { $0.shortcut == key } && !command.defaultKeys.contains(key)
        }) {
            return .reserved
        }
        if command.scope != .message && keys.contains(where: { $0.modifiers.isEmpty && !command.defaultKeys.contains($0) }) {
            return .modifierRequired
        }
        let conflicts = commands.filter { other in
            other.id != command.id && command.scope.overlaps(other.scope) && self.keys(for: other).contains { keys.contains($0) }
        }
        return conflicts.isEmpty ? .available : .conflict(conflicts.map(\.id))
    }

    /// Applies a valid change, optionally clearing the commands named in a confirmed clash.
    @discardableResult
    package func set(_ keys: [MenuKeyEquivalent], for command: ShortcutCommand, movingConflicts: Bool = false) -> ShortcutBindingCheck {
        let result = check(keys, for: command)
        switch result {
        case .available: break
        case .conflict(let ids) where movingConflicts:
            for id in ids { overrides[id] = [] }
        case .conflict, .reserved, .modifierRequired: return result
        }
        overrides[command.id] = keys == command.defaultKeys && command.pointerDefault == nil ? nil : keys
        changed()
        return result
    }

    /// Restores the entire default keyboard layout.
    package func restoreDefaults() {
        overrides.removeAll()
        changed()
    }

    /// Persists a change and refreshes existing shortcut UI.
    private func changed() {
        persist()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Keeps the local override table apart from the shipped defaults.
    private func persist() {
        guard let defaults, let data = try? JSONEncoder().encode(overrides) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
