package import AppKit
internal import SwiftUI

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
    /// The live app's settings. A test process keeps them in memory only: every test process on the Mac shares one
    /// defaults domain, so a test stopped before it put a key back left that key bound for every later run.
    package static let shared = ShortcutBindings(defaults: runsTests ? nil : .standard)
    /// Whether this process runs tests: SwiftPM's helper and Xcode's runner load the test bundles themselves.
    private static let runsTests = ["swiftpm-testing-helper", "xctest"].contains(ProcessInfo.processInfo.processName)
    /// Local preferences key.
    private static let storageKey = "FabricShortcutBindings"

    /// Only changed and cleared commands are stored. An empty array is a clear.
    private var overrides: [String: [MenuKeyEquivalent]] = [:]
    /// Mouse and keyboard assignments are mutually exclusive for a command.
    private var clicks: [String: MenuModifiers] = [:]
    private struct SavedAssignments: Codable {
        let keys: [String: [MenuKeyEquivalent]]
        let clicks: [String: MenuModifiers]
    }
    /// The registry whose command identities can be saved.
    private let commands: [ShortcutCommand]
    /// The app's local defaults database, when persistence is requested.
    private let defaults: UserDefaults?
    /// AppKit controls updating their key display.
    @ObservationIgnored private var observers: [Observer] = []

    /// One AppKit control that follows this binding table.
    private struct Observer {
        /// The control, for the lifetime of its callback.
        weak var target: AnyObject?
        /// Renders the assigned keys.
        let update: @MainActor () -> Void
    }

    /// Loads supported command choices from local settings.
    package init(defaults: UserDefaults? = nil, commands: [ShortcutCommand] = ShortcutRegistry.commands) {
        self.defaults = defaults
        self.commands = commands
        guard let data = defaults?.data(forKey: Self.storageKey) else { return }
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode(SavedAssignments.self, from: data) {
            let pointerCommands = Set(commands.filter { $0.pointerDefault != nil }.map(\.id))
            clicks = saved.clicks.filter { pointerCommands.contains($0.key) && !$0.value.isEmpty }
            overrides = recover(saved.keys.filter { clicks[$0.key] == nil })
        } else if let previous = try? decoder.decode([String: [MenuKeyEquivalent]].self, from: data) {
            overrides = recover(previous)
            if overrides != previous { persist() }
        }
    }

    /// All commands changed from their defaults.
    package var changedCount: Int { overrides.count + clicks.count }

    /// The keys in effect for this command.
    package func keys(for command: ShortcutCommand) -> [MenuKeyEquivalent] {
        clicks[command.id] != nil ? [] : overrides[command.id] ?? command.defaultKeys
    }

    /// The keys the menus and the shortcut list show for a command: its own, without the other keyboard layouts'
    /// versions it also takes (`ShortcutCommand.alternates`); a person's own assignment as they set it.
    package func shownKeys(for command: ShortcutCommand) -> [MenuKeyEquivalent] {
        let active = keys(for: command)
        // A single recorded key is the person's own choice, even when it is
        // also how another keyboard layout types one of the defaults.
        return active.count <= 1 ? active : active.filter { !command.alternates.contains($0) }
    }

    /// The keys in effect for a command identity.
    package func keys(for id: String) -> [MenuKeyEquivalent] {
        commands.first { $0.id == id }.map { keys(for: $0) } ?? []
    }

    /// The default pointer gesture applies only while this command has no override.
    package func pointerGesture(for command: ShortcutCommand) -> ShortcutPointerGesture? {
        if let modifiers = clicks[command.id] { return .click(modifiers) }
        return overrides[command.id] == nil ? command.pointerDefault : nil
    }

    /// Rebinds the existing modified click without changing ordinary primary-click navigation.
    package func setClick(_ modifiers: MenuModifiers, for command: ShortcutCommand) {
        guard let base = command.pointerDefault, !modifiers.isEmpty else { return }
        overrides[command.id] = nil
        clicks[command.id] = modifiers == base.modifiers ? nil : modifiers
        changed()
    }

    /// Restores a pointer default specifically, since an empty keyboard assignment also clears it.
    package func resetPointerGesture(for command: ShortcutCommand) {
        guard command.pointerDefault != nil else { return }
        clicks[command.id] = nil
        overrides[command.id] = nil
        changed()
    }

    /// Whether a command is customized or cleared.
    package func hasOverride(for command: ShortcutCommand) -> Bool {
        overrides[command.id] != nil || clicks[command.id] != nil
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
        if keys.contains(ComposerShortcuts.unsupportedSnippetKey) { return .reserved }
        if keys.contains(where: { key in
            !command.defaultKeys.contains(key) && (
                ReservedShortcuts.all.contains { $0.shortcut == key }
                    || ((command.scope.overlaps(.composer) || command.scope == .sheet) && key.isNativeTextEditingKey)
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

    /// Preview and apply the same transfer. Layout variants of a shortcut
    /// aren't independent assignments when its displayed key goes away.
    func remainingKeys(for command: ShortcutCommand, moving keys: [MenuKeyEquivalent]) -> [MenuKeyEquivalent] {
        let remaining = self.keys(for: command).filter { !keys.contains($0) }
        return remaining.allSatisfy(command.alternates.contains) ? [] : remaining
    }

    /// A confirmed move transfers only the requested shortcuts.
    @discardableResult
    package func set(_ keys: [MenuKeyEquivalent], for command: ShortcutCommand, movingConflicts: Bool = false) -> ShortcutBindingCheck {
        let result = check(keys, for: command)
        switch result {
        case .available: break
        case .conflict(let ids) where movingConflicts:
            for other in commands where ids.contains(other.id) {
                overrides[other.id] = remainingKeys(for: other, moving: keys)
            }
        case .conflict, .reserved, .modifierRequired: return result
        }
        clicks[command.id] = nil
        overrides[command.id] = keys == command.defaultKeys && command.pointerDefault == nil ? nil : keys
        changed()
        return result
    }

    /// Keeps an explicit clear even when this version shipped the command unbound.
    package func clear(_ command: ShortcutCommand) {
        clicks[command.id] = nil
        overrides[command.id] = []
        changed()
    }

    /// Restores the entire default keyboard layout.
    package func restoreDefaults() {
        overrides.removeAll()
        clicks.removeAll()
        changed()
    }

    /// Calls `update` after a local assignment changes for as long as `target` lives.
    package func observe(_ target: AnyObject, update: @escaping @MainActor () -> Void) {
        observers.removeAll { $0.target == nil || $0.target === target }
        observers.append(Observer(target: target, update: update))
    }

    /// Persists a change and refreshes existing shortcut UI.
    private func changed() {
        persist()
        observers.removeAll { $0.target == nil }
        observers.forEach { $0.update() }
    }

    /// Keeps the local override table apart from the shipped defaults.
    private func persist() {
        guard let defaults else { return }
        let encoder = JSONEncoder()
        let data = clicks.isEmpty ? try? encoder.encode(overrides) : try? encoder.encode(SavedAssignments(keys: overrides, clicks: clicks))
        if let data { defaults.set(data, forKey: Self.storageKey) }
    }
}
