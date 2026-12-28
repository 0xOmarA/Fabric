internal import AppKit
internal import FabricComponents
internal import Foundation
internal import SwiftUI

/// The sentences of Appearance › Theme (DESIGN.md 2.7.6, 3.24.9).
nonisolated package enum ThemePaneCopy {
    /// The initial read, including while retrying.
    package static let readingCatalogue = "Reading saved themes…"
    /// The fallback appearance is distinct from the unread saved catalogue.
    package static let unreadableCatalogue = "Fabric couldn’t read the saved themes. The current appearance is unchanged."

    /// The operation in progress.
    static func saving(_ change: ThemeChange) -> String {
        switch change {
        case .keep: "Saving the theme…"
        case .choose: "Changing the appearance…"
        case .remove: "Removing the theme…"
        }
    }

    /// The one refusal attributed to the change that was requested.
    static func couldNotSave(_ change: ThemeChange) -> String {
        switch change {
        case .keep: "Fabric couldn’t save the theme."
        case .choose: "Fabric couldn’t change the selected theme."
        case .remove: "Fabric couldn’t remove the theme."
        }
    }

    package static let section = "Theme"
    package static let description = "The colors of the window frame and conversation list."
    package static let builtIn = "Aubergine"
    /// Import Theme….
    package static let importTheme = "Import Theme…"
    static let importHelp = "Choose a Fabric theme file (.json) to add it to this Mac."
    static let schemaHelp = "Making your own theme? The JSON schema describes the colors and fields your file can use."
    /// Export….
    package static let export = "Export…"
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
    package static let add = "Add Theme"
    package static let cancel = "Cancel"
    package static let done = "OK"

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

    /// The lines under the cards for the chosen theme, `chosen` (nil: Aubergine), at `contrast`: under Increase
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

/// Appearance › Theme: the cards of Aubergine and the themes the person brought in, the lines that say what the chosen
/// theme does not change, Import Theme… and, for a brought-in theme, Export… and Remove. A file that does not pass opens
/// the review sheet and changes nothing on screen.
struct ThemeRows: View {
    let model: ThemeSettingsModel
    /// The display options' contrast: under Increase Contrast Fabric shows its own colours.
    @Environment(\.fabricContrast) private var contrast

    var body: some View {
        let listings = model.listings
        let chosen = model.chosenListing
        let write = model.write
        PrefsSection(ThemePaneCopy.section, description: ThemePaneCopy.description) {
            // Leave room for the swatch and Aubergine even when the dialog narrows to two cards per row.
            let chosenIndex = chosen.flatMap { listing in listings.firstIndex { $0.id == listing.id } }.map { $0 + 1 } ?? 0
            let cards = [(ThemePaneCopy.builtIn, FabricTheme.aubergine)] + listings.map { ($0.theme.name, $0.applied.theme) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: AppearancePane.tileGap, alignment: .top)], spacing: AppearancePane.tileGap) {
                ForEach(Array(cards.enumerated()), id: \.offset) { index, card in
                    PrefsChoiceTile(card.0, chosen: index == chosenIndex, layout: .leading) {
                        model.choose(index: index)
                    } mark: {
                        ThemeSwatch(theme: card.1)
                    }
                }
            }
            .disabled(write.isSaving)
            if write.belongsToChoice {
                writeFeedback(write)
            }
            switch model.catalogue {
            case .ready: EmptyView()
            case .reading:
                ThemeProgress(ThemePaneCopy.readingCatalogue)
            case .unreadable:
                PrefsStatusLine(ThemePaneCopy.unreadableCatalogue, button: PrefsButton(AccountFormCopy.tryAgain, action: model.retryCatalogue))
            }
            let lines = ThemePaneCopy.lines(under: chosen, contrast: contrast)
            if !lines.isEmpty {
                // The lines about the chosen theme keep the status line's gap above the buttons they sat on (C-355).
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines, id: \.self) { line in
                        PrefsText(line, role: .prefsHelp, colour: .fixed(.metaText))
                    }
                }
                .padding(.bottom, PrefsStatusLine.buttonGap)
            }
            if let notice = model.notice {
                PrefsErrorLine(notice)
            }
            DisclosureGroup("Theme Tools") {
                VStack(alignment: .leading, spacing: 8) {
                    PrefsText(ThemePaneCopy.importHelp, role: .prefsHelp, colour: .fixed(.metaText))
                    PrefsButtonRow(
                        [PrefsButton(ThemePaneCopy.importTheme, action: model.importTheme)]
                            + (chosen == nil ? [] : [PrefsButton(ThemePaneCopy.export, action: model.exportChosen),
                                                     PrefsButton(ThemePaneCopy.remove, action: model.removeChosen)]))
                        .disabled(write.isSaving)
                    PrefsText(ThemePaneCopy.schemaHelp, role: .prefsHelp, colour: .fixed(.metaText))
                    PrefsButtonRow([
                        PrefsButton(ThemePaneCopy.copySchema, action: model.copySchema),
                        PrefsButton(ThemePaneCopy.saveSchema, action: model.saveSchema),
                    ])
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
            if !write.belongsToChoice && !write.belongsToReview {
                writeFeedback(write)
            }
        }
        .sheet(isPresented: Binding(get: { model.review != nil }, set: { if !$0 { model.closeReview() } })) {
            ThemeReviewSheet(model: model)
        }
    }

    /// One progress or refusal line alongside the controls that started the change.
    @ViewBuilder
    private func writeFeedback(_ write: ThemeWriteState) -> some View {
        switch write {
        case .idle: EmptyView()
        case .saving(let change):
            ThemeProgress(ThemePaneCopy.saving(change))
        case .failed(let change):
            PrefsStatusLine(ThemePaneCopy.couldNotSave(change), button: PrefsButton(AccountFormCopy.tryAgain, action: model.retryWrite))
        }
    }
}

/// A theme card's swatch: a circle of the theme's first two field colours on a diagonal, in a faint ring, as Slack's.
private struct ThemeSwatch: View {
    let theme: FabricTheme
    /// The display options' contrast.
    @Environment(\.fabricContrast) private var contrast
    /// The light or dark appearance.
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let base: DesignAppearance = scheme == .dark ? .dark : .light
        let stops = theme.field.base.value(in: contrast == .increased ? base.highContrast : base).stops.map(\.colour)
        let first = stops.first ?? SRGBValue(hex: 0)
        let second = stops.first { $0 != first } ?? first
        Circle()
            .fill(LinearGradient(
                stops: [.init(color: Color(nsColor: first.color), location: 0.2), .init(color: Color(nsColor: second.color), location: 0.8)],
                startPoint: .topLeading, endPoint: .bottomTrailing))
            .padding(1)
            .overlay(Circle().strokeBorder(contrast.colour(.searchCardEdge), lineWidth: 1))
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
    }
}

/// A short notice using the common form progress line.
private struct ThemeProgress: View {
    /// The request in progress.
    let sentence: String

    /// The progress mark beside its sentence.
    var body: some View {
        FormFeedbackLine(.progress) {
            SlackSpinner().frame(width: FormFeedbackStyle.progressSide, height: FormFeedbackStyle.progressSide)
        } words: {
            PrefsText(sentence, role: .prefsHelp, colour: .fixed(.metaText))
        } action: {
            EmptyView()
        }
    }

    /// A progress line for the current theme operation.
    init(_ sentence: String) { self.sentence = sentence }
}

/// The import sheet: a refused file's problems, each by line; or the pairs under their floor, each with its nearest
/// passing colour to take, and Add Theme once every pair passes.
struct ThemeReviewSheet: View {
    let model: ThemeSettingsModel

    var body: some View {
        switch model.review {
        case .refused(let file, let problems):
            FormSheet(ThemePaneCopy.refusedTitle(file), bodyFit: .settingsReview, close: model.closeReview, shortcuts: [
                SheetShortcutAction(SearchCallFileShortcuts.closeThemeReview, perform: model.closeReview)
            ]) {
                SheetReviewRows(.diagnostics) {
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
            let write = model.write
            let saving = write.isSaving && write.belongsToReview
            let retry = if case .failed = write { write.belongsToReview } else { false }
            FormSheet(
                ThemePaneCopy.contrastTitle(review.theme),
                leading: saving ? AnyView(ThemeProgress(ThemePaneCopy.saving(.keep(review.adjusted, reviewed: true)))) : nil,
                allowsClose: !saving, bodyFit: .settingsReview, close: model.closeReview, shortcuts: [
                    SheetShortcutAction(SearchCallFileShortcuts.closeThemeReview, enabled: !saving, perform: model.closeReview),
                    SheetShortcutAction(
                        SearchCallFileShortcuts.addReviewedTheme, enabled: !saving && review.remaining.isEmpty, perform: model.addReviewed),
                ]
            ) {
                SheetReviewRows(.diagnostics) {
                    PrefsText(ThemePaneCopy.contrastIntro, role: .prefsBody, colour: .fixed(.bodyText))
                    if review.remaining.isEmpty {
                        PrefsText(ThemePaneCopy.allPass, role: .prefsHelp, colour: .fixed(.bodyText))
                    }
                    if case .failed(let change) = write, change.belongsToReview {
                        PrefsStatusLine(ThemePaneCopy.couldNotSave(change))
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
                .disabled(saving)
            } footer: {
                Button(ThemePaneCopy.cancel, action: model.closeReview).buttonStyle(PrefsButtonStyle()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(ThemePaneCopy.cancel).disabled(saving)
                let add = retry ? AccountFormCopy.tryAgain : ThemePaneCopy.add
                Button(add, action: model.addReviewed).buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                    .keyboardShortcut(.defaultAction).accessibilityLabel(add).disabled(saving || !review.remaining.isEmpty)
            }
        case nil:
            EmptyView()
        }
    }
}
