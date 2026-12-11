internal import AppKit
internal import FabricComponents
package import FabricMedia
internal import SwiftUI

/// A capture permission as Settings › Calls reads it, without ever asking (E5).
nonisolated package enum CapturePermissionState: Sendable, Hashable {
    /// Allowed.
    case allowed
    /// Refused or restricted.
    case notAllowed
    /// Not asked yet: macOS asks when a call first needs it.
    case notAsked
}

/// The media cache's use on this Mac (3.24.7).
nonisolated package enum MediaCacheUse: Sendable, Hashable {
    /// Being measured.
    case measuring
    /// The user confirmed a clear that is still in progress.
    case clearing
    /// Measured, in bytes.
    case measured(Int64)
    /// The size could not be read.
    case unreadable
}

/// The color mode of Fabric's interface.
nonisolated package enum AppAppearancePreference: String, Sendable, CaseIterable {
    /// Follow the Mac's current appearance.
    case auto
    /// Keep Fabric dark.
    case dark
    /// Keep Fabric light.
    case light
}

/// The app-wide rows of Settings that live on this Mac and work today (3.24.7, 3.24.9, 3.24.10): their values, kept in
/// the app's user defaults by the composition. The rows of the documents that nothing in the app follows yet (read
/// receipts, joins and leaves, the Return key, formatting, View Source) are left out until they work, by the window's
/// own rule (owner decision 15). Spelling correction is one: every message box follows it.
nonisolated package struct SettingsPreferenceValues: Sendable, Equatable {
    /// Accessibility › Allow animated images and emoji.
    package var animatedImagePreference: AnimatedImagePreference
    /// Appearance › Color mode.
    package var appearance: AppAppearancePreference
    /// Appearance › Text size: the step nearest the window's text size.
    package var textScale: TranscriptScale
    /// Messages & Media › Download pictures automatically, in bytes (0: never), for originals in every kind of room.
    package var downloadLimit: Int64
    /// Calls › Camera: the pinned camera's `uniqueID`, or nil for System Default.
    package var camera: String?
    /// Messages & Media › Link previews: "Show link previews" and "Also in encrypted conversations".
    package var linkPreviews: LinkPreviewSettings
    /// Messages & Media › Typing › Correct spelling automatically: whether the message boxes correct and replace what was
    /// typed (`ComposerSpellingChoices.correctsAutomatically`).
    package var correctsSpelling: Bool
    /// Messages & Media › Show one-click reactions on messages: whether the hover bar draws the recent emoji before Add
    /// Reaction (`RecentReactions.oneClick`).
    package var showsOneClickReactions: Bool
    /// Shows the delivery and read indicator beside the newest message you sent.
    package var showsMessageReceipts: Bool

    /// Every row at its default.
    package static let standard = SettingsPreferenceValues(textScale: .standard, downloadLimit: AutomaticDownloadLimit.standardBytes, camera: nil)

    /// Values of their parts, with optional settings at their shipped choices.
    package init(
        textScale: TranscriptScale, downloadLimit: Int64, camera: String?, linkPreviews: LinkPreviewSettings = .standard, correctsSpelling: Bool = ComposerSpellingChoices.standard.correctsAutomatically,
        animatedImagePreference: AnimatedImagePreference = .system, appearance: AppAppearancePreference = .auto, showsOneClickReactions: Bool = false,
        showsMessageReceipts: Bool = true
    ) {
        self.textScale = textScale
        self.downloadLimit = downloadLimit
        self.camera = camera
        self.linkPreviews = linkPreviews
        self.correctsSpelling = correctsSpelling
        self.showsOneClickReactions = showsOneClickReactions
        self.showsMessageReceipts = showsMessageReceipts
        self.animatedImagePreference = animatedImagePreference
        self.appearance = appearance
    }
}

/// What this Mac reports that Settings shows and never writes: the cameras, the capture permissions and the media
/// cache's use.
nonisolated package struct SettingsMachineFacts: Sendable, Equatable {
    /// The connected cameras, in the system's order.
    package var cameras: [CameraDescription]
    /// The camera permission.
    package var camera: CapturePermissionState
    /// The microphone permission.
    package var microphone: CapturePermissionState
    /// The media cache's use.
    package var mediaCache: MediaCacheUse
    /// Whether the last Clear Media Cache… left part of the cache on this Mac: the row says so with Try Again.
    package var mediaCacheNotCleared = false
    /// Whether the link preview rows have anything to set: not when every signed-in account is a guest or every full
    /// account's server is known to offer no previews.
    package var linkPreviews: LinkPreviewReach

    /// No camera, nothing asked yet, the cache being measured.
    package static let unread = SettingsMachineFacts(cameras: [], camera: .notAsked, microphone: .notAsked, mediaCache: .measuring)

    /// Facts of their parts; the link preview rows offered unless `linkPreviews` says otherwise.
    package init(
        cameras: [CameraDescription], camera: CapturePermissionState, microphone: CapturePermissionState, mediaCache: MediaCacheUse,
        linkPreviews: LinkPreviewReach = .offered
    ) {
        self.cameras = cameras
        self.camera = camera
        self.microphone = microphone
        self.mediaCache = mediaCache
        self.linkPreviews = linkPreviews
    }
}

/// A capture permission's pane in System Settings › Privacy & Security.
nonisolated package enum CapturePrivacyPane: Sendable, Hashable {
    /// Camera.
    case camera
    /// Microphone.
    case microphone
}

/// What the app-wide panes do beyond writing a value: the composition supplies each.
@MainActor
package struct SettingsLocalActions {
    /// Writes a change to the rows whose values changed.
    package let write: (SettingsPreferenceValues, SettingsPreferenceValues) -> Void
    /// Clear Media Cache…: asks first, then clears.
    package let clearMediaCache: () -> Void
    /// Open Privacy Settings… for a capture permission.
    package let openPrivacySettings: (CapturePrivacyPane) -> Void

    /// Actions of their parts.
    package init(
        write: @escaping (SettingsPreferenceValues, SettingsPreferenceValues) -> Void, clearMediaCache: @escaping () -> Void,
        openPrivacySettings: @escaping (CapturePrivacyPane) -> Void
    ) {
        self.write = write
        self.clearMediaCache = clearMediaCache
        self.openPrivacySettings = openPrivacySettings
    }

    /// Actions that write nothing and open nothing, for a window without a composition.
    package static let inert = SettingsLocalActions(write: { _, _ in }, clearMediaCache: {}, openPrivacySettings: { _ in })
}

/// The app-wide rows' model: the values the panes show and the facts of this Mac. A change writes through the
/// composition at once and shows at once; the composition reports new facts as it reads them.
///
/// ```swift
/// let local = SettingsLocalModel(values: stored, actions: actions)
/// local.change { $0.downloadLimit = 5_242_880 }
/// ```
package final class SettingsLocalModel: Observable {
    /// The action of the same visible local preference button or option, with its availability.
    package func shortcutAction(_ action: LocalSettingsShortcut, themes: ThemeSettingsModel) -> (() -> Void)? {
        switch action {
        case .toggleLinkPreviews:
            guard case .offered = self.facts.linkPreviews else { return nil }
            return { self.change { $0.linkPreviews.shown = $0.linkPreviews.shown == .on ? .off : .on } }
        case .toggleAutomaticSpelling:
            return { self.change { $0.correctsSpelling.toggle() } }
        case .clearMediaCache:
            return self.actions.clearMediaCache
        case .downloadNever:
            return { self.change { $0.downloadLimit = SettingsLocalPanes.limits[0] } }
        case .downloadOneMB:
            return { self.change { $0.downloadLimit = SettingsLocalPanes.limits[1] } }
        case .downloadFiveMB:
            return { self.change { $0.downloadLimit = SettingsLocalPanes.limits[2] } }
        case .downloadTwentyMB:
            return { self.change { $0.downloadLimit = SettingsLocalPanes.limits[3] } }
        case .useBuiltInTheme:
            return { themes.choose(index: 0) }
        case .importTheme:
            return themes.importTheme
        case .exportTheme:
            guard themes.chosenListing != nil else { return nil }
            return { themes.exportChosen() }
        case .removeTheme:
            guard themes.chosenListing != nil else { return nil }
            return { themes.removeChosen() }
        case .copyThemeSchema:
            return themes.copySchema
        case .saveThemeSchema:
            return themes.saveSchema
        case .useDefaultCamera:
            return { self.change { $0.camera = nil } }
        case .microphonePrivacy:
            guard self.facts.microphone == .notAllowed else { return nil }
            return { self.actions.openPrivacySettings(.microphone) }
        case .cameraPrivacy:
            guard self.facts.camera == .notAllowed else { return nil }
            return { self.actions.openPrivacySettings(.camera) }
        }
    }

    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The values.
    private var storedValues: SettingsPreferenceValues
    /// The facts.
    private var storedFacts: SettingsMachineFacts
    /// The actions.
    package let actions: SettingsLocalActions

    /// A model over `values` acting through `actions`.
    package init(values: SettingsPreferenceValues, facts: SettingsMachineFacts = .unread, actions: SettingsLocalActions) {
        storedValues = values
        storedFacts = facts
        self.actions = actions
    }

    /// The values the panes show.
    package var values: SettingsPreferenceValues {
        registrar.access(self, keyPath: \.values)
        return storedValues
    }

    /// This Mac's facts.
    package var facts: SettingsMachineFacts {
        registrar.access(self, keyPath: \.facts)
        return storedFacts
    }

    /// Changes only the cache measurement, preserving dedicated permission and camera facts.
    package func showMediaCache(_ measurement: MediaCacheUse) {
        var next = facts
        next.mediaCache = measurement
        show(next)
    }

    /// Changes the values with `edit` and writes them when they changed.
    package func change(_ edit: (inout SettingsPreferenceValues) -> Void) {
        let previous = storedValues
        var next = previous
        edit(&next)
        guard next != previous else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.values) {
            storedValues = next
        }
        actions.write(previous, next)
    }

    /// The values changed elsewhere (View › Bigger): the panes follow without writing.
    package func show(_ values: SettingsPreferenceValues) {
        guard values != storedValues else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.values) {
            storedValues = values
        }
    }

    /// The composition read new facts.
    package func show(_ facts: SettingsMachineFacts) {
        guard facts != storedFacts else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.facts) {
            storedFacts = facts
        }
    }
}

/// The inline error line (2.11 part 1) under a Settings row whose read or write failed, drawn as 3.21.1's weather line:
/// an outline `exclamationmark.triangle` at 13 pt in `metaText`, 6 pt, one sentence in 13 pt `metaText` ending with a
/// period, and Try Again where asking again can help: a system push button at the regular size (24 pt) with
/// `arrow.clockwise` leading its title, 8 pt after the sentence when it fits, else under the sentence's leading edge.
struct PrefsErrorLine: View {
    /// The sentence.
    let sentence: String
    /// Try Again's action, where the failure can be retried.
    let retry: (() -> Void)?
    /// The remedy's measured native size.
    let retrySize: ControlSize
    /// The display options' contrast, for the glyph.
    @Environment(\.fabricContrast) private var contrast

    /// A line saying `sentence`, with Try Again when the read or write can be repeated.
    init(_ sentence: String, retry: (() -> Void)? = nil, retrySize: ControlSize = .regular) {
        self.sentence = sentence
        self.retry = retry
        self.retrySize = retrySize
    }

    /// Applies the Settings notice's copy, measured symbol and optional native retry.
    var body: some View {
        InlineNoticeField(
            tint: Color(nsColor: FabricColor.color(.fixed(.metaText), contrast: contrast)),
            symbol: FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13)) ?? NSImage(), retry: retryButton
        ) {
            PrefsText(sentence, role: .prefsCaption, colour: .fixed(.metaText))
        }
    }

    /// The native Settings retry control with its original image and accessible name.
    private var retryButton: FormFeedbackRetry? {
        retry.map { action in
            FormFeedbackRetry(
                AccountFormCopy.tryAgain, symbol: FabricSymbol.image(SymbolUse(.arrowClockwise, 12)) ?? NSImage(), size: retrySize, retry: action)
        }
    }
}
