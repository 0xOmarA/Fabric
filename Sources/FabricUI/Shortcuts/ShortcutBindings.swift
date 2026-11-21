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
            overrides = recover(saved)
            if overrides != saved { persist() }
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

    /// Whether a command is customized or cleared.
    package func hasOverride(for command: ShortcutCommand) -> Bool {
        overrides[command.id] != nil
    }

    /// Checks the scope, macOS reservations and other current assignments.
    package func check(_ keys: [MenuKeyEquivalent], for command: ShortcutCommand) -> ShortcutBindingCheck {
        let restriction = restriction(for: keys, command: command)
        guard restriction == .available else { return restriction }
        let conflicts = commands.filter { other in
            other.id != command.id && command.scope.overlaps(other.scope) && self.keys(for: other).contains { keys.contains($0) }
        }
        return conflicts.isEmpty ? .available : .conflict(conflicts.map(\.id))
    }

    /// Checks restrictions that also apply when restoring an older app version's choices.
    private func restriction(for keys: [MenuKeyEquivalent], command: ShortcutCommand) -> ShortcutBindingCheck {
        if keys.contains(where: { key in
            !command.defaultKeys.contains(key) && (
                ReservedShortcuts.all.contains { $0.shortcut == key } || (command.scope.overlaps(.composer) && key.isNativeTextEditingKey)
            )
        }) {
            return .reserved
        }
        if command.scope != .message && keys.contains(where: { $0.modifiers.isEmpty && !command.defaultKeys.contains($0) }) {
            return .modifierRequired
        }
        return .available
    }

    /// Preserves user choices when an update adds a conflicting default or retires a command.
    private func recover(_ saved: [String: [MenuKeyEquivalent]]) -> [String: [MenuKeyEquivalent]] {
        var recovered: [String: [MenuKeyEquivalent]] = [:]
        let written = commands.sorted { $0.id < $1.id }
        for command in written {
            guard let keys = saved[command.id] else { continue }
            let free = keys.filter { !isUsed($0, byOtherThan: command, in: recovered) }
            recovered[command.id] = restriction(for: free, command: command) == .available ? free : []
        }
        for command in written where recovered[command.id] == nil {
            let free = command.defaultKeys.filter { !isUsed($0, byOtherThan: command, in: recovered) }
            if free != command.defaultKeys { recovered[command.id] = free }
        }
        return recovered
    }

    /// Whether an overlapping choice owns this key.
    private func isUsed(
        _ key: MenuKeyEquivalent, byOtherThan command: ShortcutCommand, in choices: [String: [MenuKeyEquivalent]]
    ) -> Bool {
        commands.contains { other in
            other.id != command.id && command.scope.overlaps(other.scope) && choices[other.id]?.contains(key) == true
        }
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
        overrides[command.id] = keys == command.defaultKeys ? nil : keys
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
