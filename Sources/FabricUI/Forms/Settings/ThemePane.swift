internal import AppKit
internal import Foundation
internal import SwiftUI

/// The sentences of Appearance › Theme (DESIGN.md 2.7.6, 3.24.9).
nonisolated package enum ThemePaneCopy {
    /// The section.
    package static let section = "Theme"
    /// Its description.
    package static let description = "The colours of the window's frame and conversation list. Bring in a theme as a JSON file."
    /// The pop-up's label.
    package static let label = "Theme"
    /// The built-in theme's item.
    package static let builtIn = "Aubergine (default)"
    /// Import Theme….
    package static let importTheme = "Import Theme…"
    /// Export….
    package static let export = "Export…"
    /// Remove.
    package static let remove = "Remove"
    /// Copy Schema.
    package static let copySchema = "Copy Schema"
    /// Save Schema….
    package static let saveSchema = "Save Schema…"
    /// The line while Increase Contrast is on and a brought-in theme is chosen.
    package static let increasedContrast = "Increase Contrast is on, so Fabric is showing its own high-contrast colours."
    /// A file that could not be read.
    package static let unreadable = "Fabric couldn't read that file."
    /// A file that could not be written.
    package static let unwritable = "Fabric couldn't write the theme file there."
    /// A schema file that could not be written.
    package static let schemaUnwritable = "Fabric couldn't write the schema file there."
    /// The refusal sheet's title.
    package static func refusedTitle(_ file: String) -> String {
        "“\(file)” can't be brought in"
    }
    /// The refusal sheet's first line.
    package static let refusedIntro = "Fabric didn't change anything. Fix these lines in the file and import it again:"
    /// The contrast sheet's title.
    package static func contrastTitle(_ theme: ImportedTheme) -> String {
        "Some colours of “\(theme.name)” are hard to read"
    }
    /// The contrast sheet's first line.
    package static let contrastIntro =
        "Fabric offers a theme only when its text and marks stay readable. Use the nearest colour that passes for each pair, or fix the file and import it again."
    /// A pair's button: the nearest passing colour.
    package static func useNearest(_ colour: SRGBValue) -> String {
        "Use \(ThemeColourText.text(colour))"
    }
    /// A pair no lightness rescues.
    package static let noNearest = "No lightness of this colour passes; change it in the file."
    /// Every pair passes now.
    package static let allPass = "Every pair passes now. Fabric keeps a note of the colours it moved."
    /// Add Theme.
    package static let add = "Add Theme"
    /// Cancel.
    package static let cancel = "Cancel"
    /// OK.
    package static let done = "OK"

    /// The pop-up's item of a brought-in theme: its name, with its author when the file gives one.
    package static func item(_ theme: ImportedTheme) -> String {
        theme.author.map { "\(theme.name) by \($0)" } ?? theme.name
    }

    /// The line of a theme with one palette: the other appearance keeps Aubergine.
    package static func onePalette(_ theme: ImportedTheme) -> String? {
        switch (theme.palettes[.light] != nil, theme.palettes[.dark] != nil) {
        case (true, false): "This theme gives colours for Light only; in Dark the window keeps Aubergine."
        case (false, true): "This theme gives colours for Dark only; in Light the window keeps Aubergine."
        default: nil
        }
    }

    /// The line naming the colours of a theme Fabric does not draw from a theme yet.
    package static func notApplied(_ roles: [String]) -> String? {
        guard !roles.isEmpty else {
            return nil
        }
        let shown = roles.prefix(4).map { "“\($0)”" }.joined(separator: ", ")
        let more = roles.count > 4 ? " and \(roles.count - 4) more" : ""
        let colours = roles.count == 1 ? "colour" : "colours"
        return "Fabric doesn't apply \(roles.count) \(colours) of this theme yet: \(shown)\(more)."
    }

    /// The lines under the pop-up for the chosen theme, `chosen` (nil: Aubergine), at `contrast`: under Increase
    /// Contrast that Fabric shows its own colours, so nobody thinks their theme vanished; the appearance a one-palette
    /// theme leaves to Aubergine; the colours this Fabric does not apply yet. Aubergine has none.
    package static func lines(under chosen: ThemeListing?, contrast: ContrastSetting) -> [String] {
        guard let chosen else {
            return []
        }
        return [contrast == .increased ? increasedContrast : nil, onePalette(chosen.theme), notApplied(chosen.applied.notApplied)].compactMap { $0 }
    }

    /// The name Export… offers: the theme's name with the extension.
    package static func fileName(of theme: ImportedTheme) -> String {
        let safe = theme.name.map { "/:\\".contains($0) ? "-" : $0 }
        return String(safe) + ".json"
    }
}

/// Appearance › Theme: the pop-up of Aubergine and the themes the person brought in, the lines that say what the chosen
/// theme does not change, Import Theme… and, for a brought-in theme, Export… and Remove. A file that does not pass opens
/// the review sheet and changes nothing on screen.
struct ThemeRows: View {
    /// The model.
    let model: ThemeSettingsModel
    /// The display options' contrast: under Increase Contrast Fabric shows its own colours.
    @Environment(\.fabricContrast) private var contrast

    /// The rows.
    var body: some View {
        let listings = model.listings
        let chosen = model.chosenListing
        PrefsSection(ThemePaneCopy.section, description: ThemePaneCopy.description) {
            PrefsPopUpRow(
                ThemePaneCopy.label, items: [ThemePaneCopy.builtIn] + listings.map { ThemePaneCopy.item($0.theme) },
                selection: Binding(
                    get: { chosen.flatMap { listing in listings.firstIndex { $0.id == listing.id } }.map { $0 + 1 } ?? 0 },
                    set: { index in model.choose(index: index) }))
            ForEach(ThemePaneCopy.lines(under: chosen, contrast: contrast), id: \.self) { line in
                PrefsText(line, role: .prefsHelp, colour: .fixed(.metaText))
            }
            if let notice = model.notice {
                PrefsErrorLine(notice)
            }
            PrefsButtonRow(
                [PrefsButton(ThemePaneCopy.importTheme, action: model.importTheme)]
                    + (chosen == nil ? [] : [PrefsButton(ThemePaneCopy.export, action: model.exportChosen), PrefsButton(ThemePaneCopy.remove, action: model.removeChosen)]))
            PrefsButtonRow([
                PrefsButton(ThemePaneCopy.copySchema, action: model.copySchema),
                PrefsButton(ThemePaneCopy.saveSchema, action: model.saveSchema),
            ])
        }
        .sheet(isPresented: Binding(get: { model.review != nil }, set: { if !$0 { model.closeReview() } })) {
            ThemeReviewSheet(model: model)
        }
    }
}

/// The import sheet: a refused file's problems, each by line; or the pairs under their floor, each with its nearest
/// passing colour to take, and Add Theme once every pair passes.
struct ThemeReviewSheet: View {
    /// The model.
    let model: ThemeSettingsModel

    /// The sheet.
    var body: some View {
        switch model.review {
        case .refused(let file, let problems):
            FormSheet(ThemePaneCopy.refusedTitle(file), close: model.closeReview, shortcuts: [
                SheetShortcutAction(SearchCallFileShortcuts.closeThemeReview, perform: model.closeReview)
            ]) {
                VStack(alignment: .leading, spacing: 8) {
                    PrefsText(ThemePaneCopy.refusedIntro, role: .prefsBody, colour: .fixed(.bodyText))
                    ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                        PrefsText(problem.description, role: .prefsHelp, colour: .fixed(.bodyText))
                    }
                }
            } footer: {
                Button(ThemePaneCopy.done, action: model.closeReview).buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(ThemePaneCopy.done)
            }
        case .contrast(let review):
            FormSheet(ThemePaneCopy.contrastTitle(review.theme), close: model.closeReview, shortcuts: [
                SheetShortcutAction(SearchCallFileShortcuts.closeThemeReview, perform: model.closeReview),
                SheetShortcutAction(SearchCallFileShortcuts.addReviewedTheme, enabled: review.remaining.isEmpty, perform: model.addReviewed),
            ]) {
                VStack(alignment: .leading, spacing: 8) {
                    PrefsText(ThemePaneCopy.contrastIntro, role: .prefsBody, colour: .fixed(.bodyText))
                    if review.remaining.isEmpty {
                        PrefsText(ThemePaneCopy.allPass, role: .prefsHelp, colour: .fixed(.bodyText))
                    }
                    ForEach(Array(review.remaining.enumerated()), id: \.offset) { _, failure in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            PrefsText(failure.description, role: .prefsHelp, colour: .fixed(.bodyText))
                            Spacer(minLength: 0)
                            if let nearest = failure.nearest {
                                Button(ThemePaneCopy.useNearest(nearest)) { model.takeNearest(failure) }.buttonStyle(PrefsButtonStyle()).fixedSize()
                                    .accessibilityLabel(ThemePaneCopy.useNearest(nearest))
                            } else {
                                PrefsText(ThemePaneCopy.noNearest, role: .prefsHelp, colour: .fixed(.metaText))
                            }
                        }
                    }
                }
            } footer: {
                Button(ThemePaneCopy.cancel, action: model.closeReview).buttonStyle(PrefsButtonStyle()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(ThemePaneCopy.cancel)
                Button(ThemePaneCopy.add, action: model.addReviewed).buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(ThemePaneCopy.add).disabled(!review.remaining.isEmpty)
            }
        case nil:
            EmptyView()
        }
    }
}
