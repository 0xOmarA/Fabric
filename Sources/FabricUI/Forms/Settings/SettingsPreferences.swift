internal import Observation

/// The conversation list's density (ES 1.8.4, 3.24.9): the same value as View › Use Compact Rows.
nonisolated package enum ConversationListDensity: Sendable, Hashable, CaseIterable {
    /// One line per conversation (the default, 3.4.4).
    case compact
    /// A preview of the latest message under each name.
    case standard
}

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
    /// Measured, in bytes.
    case measured(Int64)
    /// The size could not be read.
    case unreadable
}

/// The app-wide rows of Settings that live on this Mac (3.24.7, 3.24.9, 3.24.10, 3.24.12): their values, kept in the
/// app's user defaults by the composition.
nonisolated package struct SettingsPreferenceValues: Sendable, Equatable {
    /// Appearance › Text size.
    package var textScale: TranscriptScale
    /// Appearance › Conversation list.
    package var density: ConversationListDensity
    /// Messages & Media › Show Joins and Leaves.
    package var showJoinsAndLeaves: Bool
    /// Messages & Media › Send read receipts.
    package var sendReadReceipts: Bool
    /// Messages & Media › Show link previews in unencrypted conversations.
    package var linkPreviews: Bool
    /// Messages & Media › Download encrypted pictures automatically, in bytes (0: never).
    package var downloadLimit: Int64
    /// Advanced › When writing a message, press Return to.
    package var returnKey: ReturnKeySetting
    /// Advanced › Format as you type.
    package var formatAsYouType: Bool
    /// Advanced › Markdown headings.
    package var markdownHeadings: Bool
    /// Advanced › Show View Source in message menus.
    package var showViewSource: Bool
    /// Calls › Camera: the pinned camera's index in `SettingsMachineFacts.cameras`, or nil for System Default.
    package var camera: Int?

    /// Every row at its default.
    package static let standard = SettingsPreferenceValues(
        textScale: .standard, density: .compact, showJoinsAndLeaves: true, sendReadReceipts: true, linkPreviews: true,
        downloadLimit: AutomaticDownloadLimit.standardBytes, returnKey: .returnSends, formatAsYouType: true, markdownHeadings: false,
        showViewSource: false, camera: nil)

    /// Values of their parts.
    package init(
        textScale: TranscriptScale, density: ConversationListDensity, showJoinsAndLeaves: Bool, sendReadReceipts: Bool, linkPreviews: Bool,
        downloadLimit: Int64, returnKey: ReturnKeySetting, formatAsYouType: Bool, markdownHeadings: Bool, showViewSource: Bool, camera: Int?
    ) {
        self.textScale = textScale
        self.density = density
        self.showJoinsAndLeaves = showJoinsAndLeaves
        self.sendReadReceipts = sendReadReceipts
        self.linkPreviews = linkPreviews
        self.downloadLimit = downloadLimit
        self.returnKey = returnKey
        self.formatAsYouType = formatAsYouType
        self.markdownHeadings = markdownHeadings
        self.showViewSource = showViewSource
        self.camera = camera
    }
}

/// What this Mac reports that Settings shows and never writes: the cameras, the capture permissions and the media
/// cache's use.
nonisolated package struct SettingsMachineFacts: Sendable, Equatable {
    /// The connected cameras' names, in the system's order.
    package var cameras: [String]
    /// The camera permission.
    package var camera: CapturePermissionState
    /// The microphone permission.
    package var microphone: CapturePermissionState
    /// The media cache's use.
    package var mediaCache: MediaCacheUse

    /// No camera, nothing asked yet, the cache being measured.
    package static let unread = SettingsMachineFacts(cameras: [], camera: .notAsked, microphone: .notAsked, mediaCache: .measuring)

    /// Facts of their parts.
    package init(cameras: [String], camera: CapturePermissionState, microphone: CapturePermissionState, mediaCache: MediaCacheUse) {
        self.cameras = cameras
        self.camera = camera
        self.microphone = microphone
        self.mediaCache = mediaCache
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
    /// Writes the values; every change is applied when it is made (3.24, `settingsWritesApplyAtOnce`).
    package let write: (SettingsPreferenceValues) -> Void
    /// Clear Media Cache…: asks first, then clears.
    package let clearMediaCache: () -> Void
    /// Open Privacy Settings… for a capture permission.
    package let openPrivacySettings: (CapturePrivacyPane) -> Void

    /// Actions of their parts.
    package init(
        write: @escaping (SettingsPreferenceValues) -> Void, clearMediaCache: @escaping () -> Void,
        openPrivacySettings: @escaping (CapturePrivacyPane) -> Void
    ) {
        self.write = write
        self.clearMediaCache = clearMediaCache
        self.openPrivacySettings = openPrivacySettings
    }

    /// Actions that write nothing and open nothing, for a window without a composition.
    package static let inert = SettingsLocalActions(write: { _ in }, clearMediaCache: {}, openPrivacySettings: { _ in })
}

/// The app-wide rows' model: the values the panes show and the facts of this Mac. A change writes through the
/// composition at once and shows at once; the composition reports new facts as it reads them.
///
/// ```swift
/// let local = SettingsLocalModel(values: stored, actions: actions)
/// local.change { $0.showViewSource = true }
/// ```
package final class SettingsLocalModel: Observable {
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

    /// Changes the values with `edit` and writes them when they changed.
    package func change(_ edit: (inout SettingsPreferenceValues) -> Void) {
        var next = storedValues
        edit(&next)
        guard next != storedValues else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.values) {
            storedValues = next
        }
        actions.write(next)
    }

    /// The values changed elsewhere (View › Bigger, View › Use Compact Rows): the panes follow without writing.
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
