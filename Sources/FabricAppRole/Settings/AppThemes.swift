package import AppKit
internal import FabricCore
package import FabricPresentation
internal import FabricStore
package import FabricUI
internal import os

/// The themes of this Mac as the app holds them (DESIGN.md 2.7.6): the ones the person brought in, read from
/// `ui.sqlite`, the one chosen, and the theme every open window draws with. Choosing, adding and removing write the file
/// first and then switch the running theme, so a relaunch draws what the window showed; a theme whose stored file a later
/// Fabric no longer reads is not listed, and the window keeps Aubergine.
///
/// ```swift
/// await themes.open(ThemeStore(database: process.uiState.database))   // before the first frame
/// themes.model.choose(index: 1)
/// ```
@MainActor
package final class AppThemes {
    /// The pane's model, which every Settings window shows.
    package private(set) lazy var model = ThemeSettingsModel(actions: actions)
    /// The open store, once the process opened `ui.sqlite`.
    private var store: ThemeStore?
    /// Only the latest read can replace the confirmed catalogue and appearance.
    private var catalogueRead = 0
    /// The open windows, every one of which follows a change.
    private let windows: () -> [NSWindow]
    /// The panels Import Theme… and Export… ask with.
    private let chooser: () -> (any FileChoosing)?
    /// The window the panels show on.
    private let host: () -> NSWindow?
    /// The background writes, counted in the window's activity.
    private let tasks: ModelTasks
    /// The running theme.
    private let running: RunningTheme
    /// Puts text on the window's pasteboard (Copy Schema): the window's own seam, which a test gives a pasteboard of
    /// its own, never the general one.
    private let copyText: (String) -> Void

    /// Themes over the windows `windows` returns, asking with `chooser` on `host`, writing in `tasks`.
    package init(
        windows: @escaping () -> [NSWindow], chooser: @escaping () -> (any FileChoosing)?, host: @escaping () -> NSWindow?, tasks: ModelTasks,
        running: RunningTheme = .shared, copyText: @escaping (String) -> Void
    ) {
        self.copyText = copyText
        self.windows = windows
        self.chooser = chooser
        self.host = host
        self.tasks = tasks
        self.running = running
    }

    /// Reads the stored themes from `store` and draws the confirmed choice, retaining the existing look if unreadable.
    package func open(_ store: ThemeStore) async {
        self.store = store
        await reload()
    }

    /// The pane's actions.
    private var actions: ThemeSettingsActions {
        ThemeSettingsActions(
            chooseFile: { [weak self] chosen in
                guard let self, let chooser = chooser() else {
                    chosen(nil)
                    return
                }
                chooser.chooseImportSource(on: host(), chosen: chosen)
            },
            chooseDestination: { [weak self] name, chosen in
                guard let self, let chooser = chooser() else {
                    chosen(nil)
                    return
                }
                chooser.chooseExportDestination(suggestedName: name, on: host(), chosen: chosen)
            },
            write: { [weak self] change, done in
                guard let self else {
                    done(false)
                    return
                }
                write(change, done: done)
            },
            readCatalogue: { [weak self] in
                self?.tasks.spawn { [weak self] in await self?.reload() }
            },
            chooseSchemaDestination: { [weak self] name, chosen in
                guard let self, let chooser = chooser() else {
                    chosen(nil)
                    return
                }
                chooser.chooseJSONExportDestination(suggestedName: name, on: host(), chosen: chosen)
            },
            copyText: { [weak self] text in self?.copyText(text) })
    }

    /// Persists the confirmed change, then reads the catalogue to update the visible data and running appearance.
    private func write(_ change: ThemeChange, done: @escaping @MainActor (Bool) -> Void) {
        guard let store else {
            done(false)
            return
        }
        tasks.spawn { [weak self] in
            do throws(StoreFailure) {
                switch change {
                case .keep(let theme, _): _ = try await store.add(file: theme.json(), choosing: true)
                case .choose(let id): try await store.choose(id)
                case .remove(let id): try await store.remove(id)
                }
            } catch {
                Log.ui.error("a theme change could not be kept: \(cases: error)")
                done(false)
                return
            }
            await self?.reload()
            done(true)
        }
    }

    /// Applies a new catalogue only after a successful read from the current store.
    private func reload() async {
        catalogueRead &+= 1
        let read = catalogueRead
        guard let store else {
            model.catalogueUnavailable()
            return
        }
        let stored: StoredThemes
        do {
            stored = try await store.contents()
        } catch {
            Log.ui.error("the themes could not be read: \(cases: error)")
            if catalogueRead == read, self.store === store {
                model.catalogueUnavailable()
            }
            return
        }
        guard catalogueRead == read, self.store === store else { return }
        let listings = stored.themes.compactMap { row -> ThemeListing? in
            guard let theme = ThemeFile.read(Array(row.file.utf8)).theme else {
                Log.ui.error("a stored theme no longer reads; it is not listed")
                return nil
            }
            return ThemeListing(id: row.id, theme: theme)
        }
        let chosen = listings.first { $0.id == stored.chosen }
        // Views read the process's running theme only; a test composition's own (`InterfaceParts.runningTheme`) is read
        // by no view, so its switch redraws nothing, and above all no other composition's window.
        running.switchTo(chosen?.applied.theme ?? .aubergine, windows: running === RunningTheme.shared ? windows() : [])
        model.show(listings, chosen: chosen?.id)
    }
}
