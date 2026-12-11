package import FabricCore
package import FabricMedia
package import FabricTextLayout
package import FabricPresentation
package import FabricUI
package import Foundation
internal import Synchronization

/// View › Bigger, Smaller and Actual Size (ES 1.8.8, 1.8.10 DESKTOP-08: the text size is a setting of its own,
/// independent of the appearance): the steps the commands move through, from 9 pt to 40 pt with 15 pt, Slack's body
/// size, as Actual Size.
///
/// A size between two steps (set by an older build, or a future Settings slider) moves to the nearest step in the
/// direction asked, so a command always changes the size when it is enabled.
///
/// ```swift
/// if case .size(let bigger) = TextSizeSteps.step(from: current, .bigger) { apply(bigger) }
/// ```
nonisolated package enum TextSizeSteps {
    /// The sizes the commands offer, in points, smallest first.
    package static let points: [Double] = [9, 10, 11, 12, 13, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 40]

    /// The size one step from `current` in `direction`, or that none lies that way.
    package static func step(from current: TextSize, _ direction: TextSizeDirection) -> TextSizeStep {
        let next: Double? =
            switch direction {
            case .bigger: points.first { $0 > current.points }
            case .smaller: points.last { $0 < current.points }
            }
        guard let next, let size = try? TextSize(points: next) else {
            return .atLimit
        }
        return .size(size)
    }
}

/// A direction of the text size commands.
nonisolated package enum TextSizeDirection: Sendable, Equatable {
    /// View › Bigger.
    case bigger
    /// View › Smaller.
    case smaller
}

/// Where a text size step lands.
nonisolated package enum TextSizeStep: Sendable, Equatable {
    /// This size.
    case size(TextSize)
    /// The size is already the largest or smallest step.
    case atLimit
}

/// Settings shared by the main window across accounts. They live in the app's user defaults
/// beside the window's autosaved frame, so they survive a damaged `ui.sqlite`; tests keep them in memory.
@MainActor
package protocol WindowPreferences: HiddenLinkPreviewStore, LinkPreviewSupportStore {
    /// Settings › Accessibility's autoplay choice.
    var animatedImagePreference: AnimatedImagePreference { get set }
    /// The color mode used by the app across accounts.
    var appearance: AppAppearancePreference { get set }
    /// The body text size of timelines.
    var textSize: TextSize { get set }
    /// Collapsed sidebar sections by account and scope, kept across launch.
    var sidebarCollapsedSections: [String: [String: [String]]] { get set }
    /// The last width chosen for the right card, in points and excluding the gutter.
    var rightCardWidth: CGFloat? { get set }
    /// The quit sheet's reasons the user chose not to be asked about again (PN 1.10.4): UI state only, it decides
    /// whether a sheet is shown, never whether anything is delivered.
    var quitSuppression: any QuitPromptSuppression { get }
    /// The encryption reminders each account closed along the window's foot, kept until their state changes (the lead's
    /// decision of 2026-11-17 on the owner's report): UI state only.
    var closedReminders: any ClosedReminders { get }
    /// The automatic download limit in bytes (Settings › Media, ES 1.5.6): a display setting, so it lives beside the text
    /// size and survives a damaged `ui.sqlite`.
    var automaticDownloadLimit: Int64 { get set }
    /// Whether the message boxes show the formatting bar (Aa, DESIGN.md 3.11.7), shown until the person hides it, as
    /// Slack's is; one choice for every box, kept across launches.
    var formattingBarShown: Bool { get set }
    /// Settings › Messages & Media › Show one-click reactions on messages (`RecentReactions.oneClick`): off until the
    /// person turns it on, as Slack ships it; one choice for every account, kept across launches.
    var showsOneClickReactions: Bool { get set }
    /// Whether conversation and thread timelines show the inline delivery and read indicator.
    var showsMessageReceipts: Bool { get set }
    /// Whether the person closed the Directories Rooms tab's banner, as Slack keeps its Channels banner closed; one choice
    /// for every account, kept across launches.
    var roomsBannerDismissed: Bool { get set }
    /// The emoji picker's default skin tone (DESIGN.md C50), `EmojiSkinTone`'s raw value: 0, no tone, until the person
    /// picks one, as Slack starts; one choice for every box, kept across launches.
    var emojiSkinTone: Int { get set }
    /// The message boxes' spelling choices (Settings › Messages & Media › Typing, Edit › Spelling and Grammar): automatic
    /// correction off and the marks on until the person changes one; one choice for every box, kept across launches.
    var composerSpelling: ComposerSpellingChoices { get set }
    /// The sticker picker's Recents (DESIGN.md C57): the last stickers sent from this Mac, newest first, each its pack's
    /// room, the pack's state key and the image's shortcode (`StickerKey.stored`); kept across launches.
    var recentStickers: [[String]] { get set }

    /// The camera every account's next call uses (Settings › Calls, ES 1.6.6): the pinned camera's `uniqueID`, or nil for
    /// the system's default. It is kept beside the text size and applies to every account, also one opened later.
    var pinnedCamera: String? { get set }
    /// Where Settings keeps its chosen row and each account's last tab, so they come back after a relaunch (3.24).
    var settingsMemory: any SettingsMemory { get }
    /// Settings › Messages & Media › Link previews (ES 1.5.8): shown by default, and in encrypted conversations only when
    /// the person turns that on; one choice for every account, kept beside the text size.
    var linkPreviewSettings: LinkPreviewSettings { get set }
    /// The keys of the link previews the person hid (`HiddenLinkPreviews`), oldest first: digests, never a URL.
    var hiddenLinkPreviewKeys: [String] { get set }
    /// What each account's server showed of URL previews (`LinkPreviewServerSupport`), by account key.
    var linkPreviewSupport: [String: LinkPreviewSupport] { get set }
}

/// Binds only the current account's sidebar to this window's preference store.
extension WindowPreferences {
    /// Access to that account's disclosure choices, one scope at a time.
    package func sidebarDisclosure(for account: AccountKey) -> SidebarDisclosureMemory {
        let key = account.rawValue
        return SidebarDisclosureMemory(load: { self.sidebarCollapsedSections[key]?[$0] }, save: { scope, sections in
            var accounts = self.sidebarCollapsedSections
            accounts[key, default: [:]][scope] = sections
            self.sidebarCollapsedSections = accounts
        })
    }
}

/// The running app's preferences in its user defaults.
package final class DefaultsWindowPreferences: WindowPreferences {
    /// The defaults file's account and scope disclosure map.
    private static let sidebarDisclosureKey = "FabricSidebarCollapsedSections"
    /// The durable disclosure map for the sidebar.
    package var sidebarCollapsedSections: [String: [String: [String]]] {
        get { defaults.dictionary(forKey: Self.sidebarDisclosureKey) as? [String: [String: [String]]] ?? [:] }
        set { defaults.set(newValue, forKey: Self.sidebarDisclosureKey) }
    }

    /// The local animation choice, absent while it follows the system.
    package var animatedImagePreference: AnimatedImagePreference {
        get {
            defaults.string(forKey: Self.animatedImageKey).flatMap(AnimatedImagePreference.init(rawValue:)) ?? .system
        }
        set {
            defaults.set(newValue == .system ? nil : newValue.rawValue, forKey: Self.animatedImageKey)
        }
    }

    /// The key of Settings › Accessibility's autoplay choice.
    private static let animatedImageKey = "FabricAnimatedImagePreference"

    /// The key of Settings › Appearance's color mode.
    private static let appearanceKey = "FabricAppearance"

    /// The stored color mode, with Auto as the default for existing preferences.
    package var appearance: AppAppearancePreference {
        get { defaults.string(forKey: Self.appearanceKey).flatMap(AppAppearancePreference.init(rawValue:)) ?? .auto }
        set { defaults.set(newValue.rawValue, forKey: Self.appearanceKey) }
    }

    /// The key of the text size, in points.
    private static let textSizeKey = "FabricTextSize"
    /// The key of the right card's preferred width, in points.
    private static let rightCardWidthKey = "FabricRightCardWidth"
    /// The defaults.
    private let defaults: UserDefaults

    /// Preferences in `defaults`. The value an older build kept for "Also in encrypted conversations" is dropped:
    /// encrypted conversations never preview, whatever it said.
    package init(defaults: UserDefaults) {
        self.defaults = defaults
        if defaults.object(forKey: Self.encryptedLinkPreviewsKey) != nil {
            defaults.removeObject(forKey: Self.encryptedLinkPreviewsKey)
        }
    }

    /// The key of the automatic download limit, in bytes.
    private static let downloadLimitKey = "FabricAutomaticDownloadLimit"
    /// The key of the formatting bar's choice: true while the bar shows.
    private static let formattingBarKey = "FabricFormattingBarShown"

    /// The stored formatting bar choice, shown when none is stored.
    package var formattingBarShown: Bool {
        get {
            defaults.object(forKey: Self.formattingBarKey) == nil ? true : defaults.bool(forKey: Self.formattingBarKey)
        }
        set {
            defaults.set(newValue, forKey: Self.formattingBarKey)
        }
    }

    /// The key of the one-click reactions choice: true while the hover bar draws them.
    private static let oneClickReactionsKey = "FabricShowsOneClickReactions"

    /// The stored one-click reactions choice, off when none is stored.
    package var showsOneClickReactions: Bool {
        get { defaults.bool(forKey: Self.oneClickReactionsKey) }
        set { defaults.set(newValue, forKey: Self.oneClickReactionsKey) }
    }

    private static let messageReceiptsKey = "FabricShowsMessageReceipts"

    package var showsMessageReceipts: Bool {
        get { defaults.object(forKey: Self.messageReceiptsKey) == nil || defaults.bool(forKey: Self.messageReceiptsKey) }
        set { defaults.set(newValue, forKey: Self.messageReceiptsKey) }
    }

    /// The key of the Rooms tab's closed banner.
    private static let roomsBannerKey = "FabricRoomsBannerDismissed"

    /// Whether the Rooms tab's banner was closed, shown when nothing is stored.
    package var roomsBannerDismissed: Bool {
        get { defaults.bool(forKey: Self.roomsBannerKey) }
        set { defaults.set(newValue, forKey: Self.roomsBannerKey) }
    }

    /// The key of the emoji picker's default skin tone.
    private static let skinToneKey = "FabricEmojiSkinTone"
    /// The keys of the message boxes' spelling choices: automatic correction, the underline, grammar.
    private static let spellingKeys = (correct: "FabricComposerCorrectsSpelling", underline: "FabricComposerUnderlinesMisspellings", grammar: "FabricComposerChecksGrammar")

    /// The stored spelling choices; each one not stored is as `ComposerSpellingChoices.standard` has it, so correction is
    /// off until the person turns it on and a stored choice, on or off, is kept.
    package var composerSpelling: ComposerSpellingChoices {
        get {
            let standard = ComposerSpellingChoices.standard
            let stored = { (key: String, fallback: Bool) in self.defaults.object(forKey: key) == nil ? fallback : self.defaults.bool(forKey: key) }
            return ComposerSpellingChoices(
                correctsAutomatically: stored(Self.spellingKeys.correct, standard.correctsAutomatically),
                underlinesMisspellings: stored(Self.spellingKeys.underline, standard.underlinesMisspellings),
                checksGrammar: stored(Self.spellingKeys.grammar, standard.checksGrammar))
        }
        set {
            defaults.set(newValue.correctsAutomatically, forKey: Self.spellingKeys.correct)
            defaults.set(newValue.underlinesMisspellings, forKey: Self.spellingKeys.underline)
            defaults.set(newValue.checksGrammar, forKey: Self.spellingKeys.grammar)
        }
    }

    /// The stored skin tone, none when none or an unknown one is stored.
    package var emojiSkinTone: Int {
        get {
            let stored = defaults.integer(forKey: Self.skinToneKey)
            return (0...5).contains(stored) ? stored : 0
        }
        set {
            defaults.set(newValue, forKey: Self.skinToneKey)
        }
    }

    /// The key of the sticker picker's Recents.
    private static let recentStickersKey = "FabricRecentStickers"

    /// The stored Recents, entries that are not three strings left out.
    package var recentStickers: [[String]] {
        get {
            (defaults.array(forKey: Self.recentStickersKey) ?? []).compactMap { entry in
                (entry as? [String]).flatMap { $0.count == 3 ? $0 : nil }
            }
        }
        set {
            defaults.set(newValue, forKey: Self.recentStickersKey)
        }
    }

    /// The key of the pinned camera's `uniqueID`.
    private static let cameraKey = "FabricPinnedCamera"
    /// The key of "Show link previews".
    private static let linkPreviewsKey = "FabricLinkPreviewsShown"
    /// The key an older build kept "Also in encrypted conversations" under, which the preferences drop when they open.
    static let encryptedLinkPreviewsKey = "FabricLinkPreviewsInEncryptedRooms"
    /// The key of the hidden link previews' digests.
    private static let hiddenLinkPreviewsKey = "FabricHiddenLinkPreviews"

    /// The stored link preview settings: shown unless the person turned them off.
    package var linkPreviewSettings: LinkPreviewSettings {
        get {
            LinkPreviewSettings(storedShown: defaults.object(forKey: Self.linkPreviewsKey))
        }
        set {
            defaults.set(newValue.shown == .on, forKey: Self.linkPreviewsKey)
        }
    }

    /// The hidden link previews' digests.
    package var hiddenLinkPreviewKeys: [String] {
        get {
            defaults.stringArray(forKey: Self.hiddenLinkPreviewsKey) ?? []
        }
        set {
            defaults.set(newValue, forKey: Self.hiddenLinkPreviewsKey)
        }
    }

    /// The key of the accounts whose servers refused previews in a row, with the count.
    private static let previewRefusalsKey = "FabricLinkPreviewRefusals"
    /// The key of the accounts whose servers offer no previews, with the instant it was learnt in milliseconds.
    private static let previewsNotOfferedKey = "FabricLinkPreviewsNotOffered"

    /// What each account's server showed of previews, kept as two dictionaries by account key.
    package var linkPreviewSupport: [String: LinkPreviewSupport] {
        get {
            var all: [String: LinkPreviewSupport] = [:]
            for (account, count) in (defaults.dictionary(forKey: Self.previewRefusalsKey) as? [String: Int]) ?? [:] where count > 0 {
                all[account] = .refused(count)
            }
            for (account, since) in (defaults.dictionary(forKey: Self.previewsNotOfferedKey) as? [String: Int64]) ?? [:] {
                all[account] = .notOffered(since: ServerInstant(milliseconds: since))
            }
            return all
        }
        set {
            var refusals: [String: Int] = [:]
            var notOffered: [String: Int64] = [:]
            for (account, support) in newValue {
                switch support {
                case .unknown: break
                case .refused(let count): refusals[account] = count
                case .notOffered(let since): notOffered[account] = since.milliseconds
                }
            }
            defaults.set(refusals, forKey: Self.previewRefusalsKey)
            defaults.set(notOffered, forKey: Self.previewsNotOfferedKey)
        }
    }

    /// The pinned camera, or nil for the system's default.
    package var pinnedCamera: String? {
        get {
            defaults.string(forKey: Self.cameraKey)
        }
        set {
            defaults.set(newValue, forKey: Self.cameraKey)
        }
    }

    /// Settings' chosen row and tabs, in the same defaults.
    package var settingsMemory: any SettingsMemory {
        DefaultsSettingsMemory(defaults: defaults)
    }

    /// The stored automatic download limit, or 1 MiB when none or a negative one is stored.
    package var automaticDownloadLimit: Int64 {
        get {
            guard defaults.object(forKey: Self.downloadLimitKey) != nil else {
                return AutomaticDownloadLimit.standardBytes
            }
            let stored = Int64(defaults.integer(forKey: Self.downloadLimitKey))
            return stored >= 0 ? stored : AutomaticDownloadLimit.standardBytes
        }
        set {
            defaults.set(Int(newValue), forKey: Self.downloadLimitKey)
        }
    }

    /// The quit sheet's silenced reasons, in the app's standard defaults.
    package var quitSuppression: any QuitPromptSuppression {
        DefaultsQuitSuppression()
    }

    /// The closed encryption reminders, in the app's standard defaults.
    package var closedReminders: any ClosedReminders {
        DefaultsClosedReminders()
    }

    /// The stored size, or Actual Size when none or an invalid one is stored.
    package var textSize: TextSize {
        get {
            guard defaults.object(forKey: Self.textSizeKey) != nil, let size = try? TextSize(points: defaults.double(forKey: Self.textSizeKey)) else {
                return .standard
            }
            return size
        }
        set {
            defaults.set(newValue.points, forKey: Self.textSizeKey)
        }
    }

    /// The stored card width, or the default when the preference is missing or invalid.
    package var rightCardWidth: CGFloat? {
        get {
            let width = CGFloat(defaults.double(forKey: Self.rightCardWidthKey))
            return width.isFinite && width >= MainSplitViewController.rightCardMinimum ? width : nil
        }
        set {
            if let newValue {
                defaults.set(Double(newValue), forKey: Self.rightCardWidthKey)
            } else {
                defaults.removeObject(forKey: Self.rightCardWidthKey)
            }
        }
    }
}

/// Preferences in memory, for in-process tests.
package final class MemoryWindowPreferences: WindowPreferences {
    /// The test window's scoped disclosure choices.
    package var sidebarCollapsedSections: [String: [String: [String]]] = [:]
    /// Settings › Accessibility's autoplay choice.
    package var animatedImagePreference = AnimatedImagePreference.system
    /// Settings › Appearance's color mode.
    package var appearance = AppAppearancePreference.auto
    /// The size.
    package var textSize: TextSize
    /// The right card's preferred width.
    package var rightCardWidth: CGFloat?
    /// The quit sheet's silenced reasons (a test may put a store in its place).
    package var quitSuppression: any QuitPromptSuppression = MemoryQuitSuppression()
    /// The closed encryption reminders, kept as long as these preferences.
    package let closedReminders: any ClosedReminders = MemoryClosedReminders()
    /// The automatic download limit.
    package var automaticDownloadLimit = AutomaticDownloadLimit.standardBytes
    /// Whether the formatting bar shows.
    package var formattingBarShown = true
    /// Whether the hover bar draws one-click reactions.
    package var showsOneClickReactions = false
    package var showsMessageReceipts = true
    /// Whether the Rooms tab's banner was closed.
    package var roomsBannerDismissed = false
    /// The emoji picker's default skin tone.
    package var emojiSkinTone = 0
    /// The message boxes' spelling choices.
    package var composerSpelling = ComposerSpellingChoices.standard
    /// The sticker picker's Recents.
    package var recentStickers: [[String]] = []

    /// The pinned camera.
    package var pinnedCamera: String?
    /// The link preview settings.
    package var linkPreviewSettings = LinkPreviewSettings.standard
    /// The hidden link previews' digests.
    package var hiddenLinkPreviewKeys: [String] = []
    /// What each account's server showed of previews.
    package var linkPreviewSupport: [String: LinkPreviewSupport] = [:]
    /// Settings' chosen row and tabs, kept as long as these preferences, so a relaunch over the same preferences finds them.
    package let settingsMemory: any SettingsMemory = MemorySettingsMemory()

    /// Preferences starting at `textSize`.
    package init(textSize: TextSize = .standard) {
        self.textSize = textSize
    }
}

/// The quit sheet's silenced reasons in the app's standard user defaults, beside the window's other settings.
nonisolated package struct DefaultsQuitSuppression: QuitPromptSuppression {
    /// The key of the silenced codes.
    private static let key = "FabricQuitSheetSilenced"

    /// Reasons kept in the standard defaults.
    package init() {}

    /// The silenced codes.
    package func suppressedCodes() async -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? [])
    }

    /// Adds `codes` to the silenced ones.
    package func suppress(_ codes: Set<String>) async {
        guard !codes.isEmpty else {
            return
        }
        let silenced = Set(UserDefaults.standard.stringArray(forKey: Self.key) ?? []).union(codes)
        UserDefaults.standard.set(silenced.sorted(), forKey: Self.key)
    }
}

/// The closed encryption reminders in the app's standard user defaults, beside the window's other settings: one list of
/// names per account key.
nonisolated package struct DefaultsClosedReminders: ClosedReminders {
    /// The key of the lists.
    private static let key = "FabricClosedReminders"

    /// Reminders kept in the standard defaults.
    package init() {}

    /// The names of the reminders `account` closed.
    package func closed(of account: String) -> Set<String> {
        let all = UserDefaults.standard.dictionary(forKey: Self.key) ?? [:]
        return Set(all[account] as? [String] ?? [])
    }

    /// Keeps `names` as the reminders `account` closed.
    package func setClosed(_ names: Set<String>, of account: String) {
        var all = UserDefaults.standard.dictionary(forKey: Self.key) ?? [:]
        all[account] = names.isEmpty ? nil : names.sorted()
        UserDefaults.standard.set(all, forKey: Self.key)
    }
}

/// The quit sheet's silenced reasons in memory, for in-process tests.
nonisolated package final class MemoryQuitSuppression: QuitPromptSuppression {
    /// The silenced codes.
    private let codes = Mutex<Set<String>>([])

    /// None silenced.
    package init() {}

    /// The silenced codes.
    package func suppressedCodes() async -> Set<String> {
        codes.withLock { $0 }
    }

    /// Adds `codes` to the silenced ones.
    package func suppress(_ added: Set<String>) async {
        codes.withLock { $0.formUnion(added) }
    }
}
