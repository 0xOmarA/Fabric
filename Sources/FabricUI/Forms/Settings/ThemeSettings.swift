package import Foundation
internal import SwiftUI

/// One theme the person brought in, as Settings › Appearance lists it (DESIGN.md 2.7.6, 3.24.9).
nonisolated package struct ThemeListing: Sendable, Equatable {
    /// Its id in `ui.sqlite`.
    package let id: Int64
    /// The theme, as its stored file reads.
    package let theme: ImportedTheme
    /// The theme as the window draws it.
    package let applied: AppliedTheme

    /// A listing of a stored theme.
    package init(id: Int64, theme: ImportedTheme) {
        self.id = id
        self.theme = theme
        applied = theme.applied
    }
}

/// What the import sheet shows: the problems that refuse a file, each by line, or the pairs under their contrast floor
/// with the nearest passing colour of each, which the person may take before the theme is offered.
nonisolated package enum ThemeReview: Sendable, Equatable {
    /// The file is refused: its name and every problem, by line.
    case refused(file: String, problems: [ThemeProblem])
    /// The file reads, but pairs are under their floor.
    case contrast(ThemeContrastReview)
}

/// A theme whose pairs are under their floor, and the nearest colours the person took so far.
nonisolated package struct ThemeContrastReview: Sendable, Equatable {
    /// The theme as the file reads.
    package let theme: ImportedTheme
    /// Each role's line in the file.
    package let lines: [ThemeAppearance: [String: Int]]
    /// The failures whose nearest colour the person took.
    package private(set) var taken: [ThemeContrastFailure] = []
    /// The theme with the taken colours applied, each recorded with the colour the file gave.
    package private(set) var adjusted: ImportedTheme
    /// The pairs still under their floor in `adjusted`.
    package private(set) var remaining: [ThemeContrastFailure]

    /// A review of `theme`, read with `lines`, whose pairs `failures` are under their floor.
    package init(theme: ImportedTheme, lines: [ThemeAppearance: [String: Int]], failures: [ThemeContrastFailure]) {
        self.theme = theme
        self.lines = lines
        adjusted = theme
        remaining = failures
    }

    /// Takes the nearest passing colour `failure` offers: the role moves, and every pair is checked again.
    package mutating func take(_ failure: ThemeContrastFailure) {
        guard failure.nearest != nil, !taken.contains(failure) else {
            return
        }
        taken.append(failure)
        adjusted = ThemeContrast.adjusting(theme, taken)
        remaining = ThemeContrast.failures(of: adjusted, lines: lines)
    }
}

/// A change confirmed in Appearance.
nonisolated package enum ThemeChange: Sendable, Equatable {
    /// Keeps and selects the imported draft, with its review where one was required.
    case keep(ImportedTheme, reviewed: Bool)
    /// Selects an imported theme or the default appearance.
    case choose(Int64?)
    /// Removes one imported theme.
    case remove(Int64)

    /// Whether the change originated within the review sheet.
    package var belongsToReview: Bool {
        if case .keep(_, let reviewed) = self { return reviewed }
        return false
    }
}

/// Feedback belonging to the one change currently being made or retried.
nonisolated package enum ThemeWriteState: Sendable, Equatable {
    /// No change is pending or failed.
    case idle
    /// The exact change being persisted.
    case saving(ThemeChange)
    /// The exact change offered for retry.
    case failed(ThemeChange)

    /// Whether other writes must wait for the current change.
    package var isSaving: Bool {
        if case .saving = self { return true }
        return false
    }

    /// Whether the feedback belongs under the selection pop-up.
    package var belongsToChoice: Bool {
        switch self {
        case .saving(.choose), .failed(.choose): true
        default: false
        }
    }

    /// Whether the feedback belongs inside the review sheet.
    package var belongsToReview: Bool {
        switch self {
        case .idle: false
        case .saving(let change), .failed(let change): change.belongsToReview
        }
    }
}

/// What the theme catalogue confirmed after a read.
nonisolated package enum ThemeCatalogueState: Sendable, Equatable {
    /// The catalogue has not finished reading.
    case reading
    /// The listed themes and selected appearance are confirmed.
    case ready
    /// The saved catalogue is unavailable. The last available appearance is retained.
    case unreadable
}

/// What the theme rows do beyond showing: the composition supplies each.
@MainActor
package struct ThemeSettingsActions {
    /// Asks for the theme file to read, as a sheet on the Settings window; nil when the person cancelled.
    package let chooseFile: (@escaping @MainActor (URL?) -> Void) -> Void
    /// Asks where to write a theme's file, offering a name; nil when the person cancelled.
    package let chooseDestination: (String, @escaping @MainActor (URL?) -> Void) -> Void
    /// Persists the change and reports whether it was kept.
    package let write: (ThemeChange, @escaping @MainActor (Bool) -> Void) -> Void
    /// Reads the saved catalogue again.
    package let readCatalogue: () -> Void
    /// Asks where to write the schema as JSON.
    package let chooseSchemaDestination: (String, @escaping @MainActor (URL?) -> Void) -> Void
    /// Copies text to the pasteboard.
    package let copyText: (String) -> Void

    /// Actions of their parts.
    package init(
        chooseFile: @escaping (@escaping @MainActor (URL?) -> Void) -> Void, chooseDestination: @escaping (String, @escaping @MainActor (URL?) -> Void) -> Void,
        write: @escaping (ThemeChange, @escaping @MainActor (Bool) -> Void) -> Void, readCatalogue: @escaping () -> Void = {},
        chooseSchemaDestination: ((String, @escaping @MainActor (URL?) -> Void) -> Void)? = nil, copyText: @escaping (String) -> Void = { _ in }
    ) {
        self.chooseFile = chooseFile
        self.chooseDestination = chooseDestination
        self.write = write
        self.readCatalogue = readCatalogue
        self.chooseSchemaDestination = chooseSchemaDestination ?? chooseDestination
        self.copyText = copyText
    }

    /// Actions that keep nothing and open nothing, for a window without a composition.
    package static let inert = ThemeSettingsActions(chooseFile: { _ in }, chooseDestination: { _, _ in }, write: { _, done in done(false) })
}

/// The theme rows' model (DESIGN.md 2.7.6, 3.24.9): the themes brought in, the one chosen, and the import sheet. A file
/// is read, checked and reviewed here; nothing is kept or drawn until it passes, and a refused file changes nothing on
/// screen.
///
/// ```swift
/// let themes = ThemeSettingsModel(actions: actions)
/// themes.review(bytes, file: "harbour.json")   // refused, under review, or kept and chosen
/// ```
package final class ThemeSettingsModel: Observable {
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The listed themes.
    private var storedListings: [ThemeListing] = []
    /// The chosen theme's id.
    private var storedChosen: Int64?
    /// The sheet.
    private var storedReview: ThemeReview?
    /// The line under the rows after a file could not be read or written.
    private var storedNotice: String?
    /// The last catalogue read state.
    private var storedCatalogue: ThemeCatalogueState = .reading
    /// The write state and retained request, if any.
    private var storedWrite: ThemeWriteState = .idle
    /// Identifies the completion that still owns the current write.
    private var writeGeneration = 0
    /// The actions.
    package let actions: ThemeSettingsActions

    /// A model acting through `actions`, listing nothing until the composition shows the stored themes.
    package init(actions: ThemeSettingsActions) {
        self.actions = actions
    }

    /// The themes brought in, in the order they were.
    package var listings: [ThemeListing] {
        registrar.access(self, keyPath: \.listings)
        return storedListings
    }

    /// The chosen theme's id, or nil for Aubergine.
    package var chosen: Int64? {
        registrar.access(self, keyPath: \.chosen)
        return storedChosen
    }

    /// The chosen theme, when one the person brought in is chosen.
    package var chosenListing: ThemeListing? {
        let chosen = chosen
        return listings.first { $0.id == chosen }
    }

    /// The import sheet, while it shows.
    package var review: ThemeReview? {
        registrar.access(self, keyPath: \.review)
        return storedReview
    }

    /// The line after a file could not be read or written.
    package var notice: String? {
        registrar.access(self, keyPath: \.notice)
        return storedNotice
    }

    /// The catalogue's current availability, including when last-known themes still show.
    package var catalogue: ThemeCatalogueState {
        registrar.access(self, keyPath: \.catalogue)
        return storedCatalogue
    }

    /// The current change and its own feedback.
    package var write: ThemeWriteState {
        registrar.access(self, keyPath: \.write)
        return storedWrite
    }

    /// Reads the catalogue again without replacing the last usable values.
    package func retryCatalogue() {
        guard storedCatalogue == .unreadable else { return }
        setCatalogue(.reading)
        actions.readCatalogue()
    }

    /// Records that the current catalogue could not be obtained.
    package func catalogueUnavailable() { setCatalogue(.unreadable) }

    /// The composition read the stored themes, or kept a change.
    package func show(_ listings: [ThemeListing], chosen: Int64?) {
        if listings != storedListings {
            registrar.withMutation(of: self, keyPath: \.listings) { storedListings = listings }
        }
        if chosen != storedChosen {
            registrar.withMutation(of: self, keyPath: \.chosen) { storedChosen = chosen }
        }
        setCatalogue(.ready)
    }

    /// Chooses the theme at `index` of the pop-up: 0 is Aubergine, then the listings in order.
    package func choose(index: Int) {
        let id = index == 0 ? nil : listings.indices.contains(index - 1) ? listings[index - 1].id : chosen
        guard id != chosen else {
            return
        }
        persist(.choose(id))
    }

    /// Import Theme…: asks for a file, then reviews it.
    package func importTheme() {
        guard !storedWrite.isSaving else { return }
        actions.chooseFile { [weak self] url in
            if let url {
                self?.bringIn(url)
            }
        }
    }

    /// Reads the file at `url` (the chosen file), at most one byte past the format's limit, and reviews it.
    package func bringIn(_ url: URL) {
        let bytes: [UInt8]
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            bytes = [UInt8](try handle.read(upToCount: ThemeFile.maximumBytes + 1) ?? Data())
        } catch {
            setNotice(ThemePaneCopy.unreadable)
            return
        }
        review(bytes, file: url.lastPathComponent)
    }

    /// Checks `bytes`, the file named `file`: a refused file opens the sheet with each problem by line; a theme with
    /// pairs under their floor opens it with each pair; a theme that passes is kept and chosen.
    package func review(_ bytes: [UInt8], file: String) {
        guard !storedWrite.isSaving else { return }
        setWrite(.idle)
        setNotice(nil)
        let reading = ThemeFile.read(bytes)
        guard let theme = reading.theme else {
            setReview(.refused(file: file, problems: reading.problems))
            return
        }
        let failures = ThemeContrast.failures(of: theme, lines: reading.lines)
        guard failures.isEmpty else {
            setReview(.contrast(ThemeContrastReview(theme: theme, lines: reading.lines, failures: failures)))
            return
        }
        setReview(nil)
        persist(.keep(theme, reviewed: false))
    }

    /// Takes the nearest passing colour of `failure` in the sheet.
    package func takeNearest(_ failure: ThemeContrastFailure) {
        guard !storedWrite.isSaving, case .contrast(var review) = storedReview else {
            return
        }
        review.take(failure)
        setReview(.contrast(review))
    }

    /// Add Theme: keeps and chooses the reviewed theme once every pair passes.
    package func addReviewed() {
        guard case .contrast(let review) = storedReview, review.remaining.isEmpty else {
            return
        }
        persist(.keep(review.adjusted, reviewed: true))
    }

    /// Closes the sheet; nothing is kept.
    package func closeReview() {
        guard !storedWrite.isSaving else { return }
        setReview(nil)
        if storedWrite.belongsToReview {
            setWrite(.idle)
        }
    }

    /// Export…: writes the chosen theme's file where the person says.
    package func exportChosen() {
        guard let listing = chosenListing else {
            return
        }
        save(listing.theme.json(), unwritable: ThemePaneCopy.unwritable) { chosen in
            actions.chooseDestination(ThemePaneCopy.fileName(of: listing.theme), chosen)
        }
    }

    /// Copy Schema: puts the theme file's JSON schema on the pasteboard.
    package func copySchema() {
        actions.copyText(ThemeSchema.document())
    }

    /// Save Schema…: writes the theme file's JSON schema where the person says.
    package func saveSchema() {
        save(ThemeSchema.document(), unwritable: ThemePaneCopy.schemaUnwritable) { chosen in
            actions.chooseSchemaDestination("\(ImportedTheme.schemaIdentifier).schema.json", chosen)
        }
    }

    /// Asks for a destination, then writes the text and shows any failure.
    private func save(_ text: String, unwritable: String, chooseDestination: (@escaping @MainActor (URL?) -> Void) -> Void) {
        chooseDestination { [weak self] url in
            guard let url else {
                return
            }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
                self?.setNotice(nil)
            } catch {
                self?.setNotice(unwritable)
            }
        }
    }

    /// Remove: removes the chosen theme; the window goes back to Aubergine.
    package func removeChosen() {
        guard let listing = chosenListing else {
            return
        }
        persist(.remove(listing.id))
    }

    /// Retries the captured request without taking values from a later pane or cleared draft.
    package func retryWrite() {
        guard case .failed(let change) = storedWrite else { return }
        persist(change)
    }

    /// Holds the initiating control and its draft until the composition says what was kept.
    private func persist(_ change: ThemeChange) {
        guard !storedWrite.isSaving else { return }
        writeGeneration &+= 1
        let generation = writeGeneration
        setWrite(.saving(change))
        actions.write(change) { [weak self] kept in
            guard let self, writeGeneration == generation, storedWrite == .saving(change) else { return }
            setWrite(kept ? .idle : .failed(change))
            if kept, change.belongsToReview {
                setReview(nil)
            }
        }
    }

    /// Publishes a read result without clearing any confirmed listings.
    private func setCatalogue(_ state: ThemeCatalogueState) {
        guard state != storedCatalogue else { return }
        registrar.withMutation(of: self, keyPath: \.catalogue) { storedCatalogue = state }
    }

    /// Publishes the initiating request's current outcome.
    private func setWrite(_ state: ThemeWriteState) {
        guard state != storedWrite else { return }
        registrar.withMutation(of: self, keyPath: \.write) { storedWrite = state }
    }

    /// Shows `review`.
    private func setReview(_ review: ThemeReview?) {
        registrar.withMutation(of: self, keyPath: \.review) { storedReview = review }
    }

    /// Shows `notice`.
    private func setNotice(_ notice: String?) {
        guard notice != storedNotice else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.notice) { storedNotice = notice }
    }
}
