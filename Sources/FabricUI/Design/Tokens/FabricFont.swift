package import AppKit

/// The text roles of DESIGN.md 2.2. Each role names one size, weight and design; roles marked "× s" multiply their
/// size by the `TranscriptScale` factor.
///
/// The raw value is the role's name in the spec table, so the token test reads DESIGN.md and finds each role by it.
nonisolated package enum TextRole: String, CaseIterable, Sendable {
    /// Message text inside a bubble.
    case bubbleBody
    /// One to three emoji with no bubble, three times the body.
    case bubbleEmojiOnly
    /// Code inside a bubble.
    case bubbleCode
    /// The quoted original of a reply.
    case quoteText
    /// A sender's name above a received run in a group.
    case senderName
    /// Date lines and event times.
    case timeLine
    /// The conversation header's two lines.
    case headerLine
    /// The status line under a sent bubble.
    case statusLine
    /// A system event line.
    case systemEvent
    /// "5 Replies".
    case replyCount
    /// The count beside tapback badges.
    case tapbackCount
    /// "10 Photos" above a pile.
    case photoCount
    /// The composer's text.
    case composerText
    /// A conversation row's name.
    case rowName
    /// A conversation row's preview.
    case rowPreview
    /// A conversation row's time.
    case rowTime
    /// A pinned tile's name.
    case pinnedName
    /// The centred caption at the top of a scoped list.
    case scopeCaption
    /// The title chip's name.
    case titleChipName
    /// The details panel's title.
    case detailsTitle
    /// The details panel's subtitle (address, presence).
    case detailsSubtitle
    /// An unselected details tab.
    case detailsTab
    /// The selected details tab.
    case detailsTabSelected
    /// A row of a grouped box.
    case boxRow
    /// A name in the member grid.
    case memberName
    /// A search section header ("Messages", "Conversations").
    case searchSection
    /// The conversation and time above a search result.
    case searchMeta
    /// A text-only empty state's title.
    case emptyTitle
    /// A text-only empty state's body.
    case emptyBody
    /// A sidebar symbol empty state's title ("No Results").
    case unavailableTitle
    /// A sidebar symbol empty state's text ("Check the spelling or try a new search.").
    case unavailableBody
    /// A link or file card's title.
    case cardTitle
    /// A link or file card's subtitle.
    case cardSubtitle
    /// A poll option.
    case pollOption
    /// The room intro's name.
    case introName
    /// The room intro's body.
    case introBody
    /// A setup page's title.
    case setupTitle
    /// A setup page's body.
    case setupBody
    /// A SAS emoji's name.
    case sasEmojiName
    /// A recovery key.
    case recoveryKey

    /// The size, weight and design of the role.
    package var style: TextStyle {
        switch self {
        case .bubbleBody: TextStyle(13, .regular, scaling: .transcript)
        case .bubbleEmojiOnly: TextStyle(39, .regular, scaling: .transcript)
        case .bubbleCode: TextStyle(12, .regular, design: .monospaced, scaling: .transcript)
        case .quoteText: TextStyle(12, .regular, scaling: .transcript, lines: .atMost(2))
        case .senderName: TextStyle(10, .regular, scaling: .transcript)
        case .timeLine: TextStyle(10, .semibold, scaling: .transcript, lines: .atMost(1))
        case .headerLine: TextStyle(10, .medium, lines: .atMost(2))
        case .statusLine: TextStyle(10, .semibold, scaling: .transcript)
        case .systemEvent: TextStyle(10, .regular, scaling: .transcript, lines: .atMost(2))
        case .replyCount: TextStyle(10, .semibold, scaling: .transcript)
        case .tapbackCount: TextStyle(10, .semibold, design: .monospacedDigits, scaling: .transcript)
        case .photoCount: TextStyle(10, .semibold, scaling: .transcript)
        case .composerText: TextStyle(13, .regular, scaling: .transcript)
        case .rowName: TextStyle(13, .bold, lines: .atMost(1))
        case .rowPreview: TextStyle(12, .regular, lines: .atMost(2))
        case .rowTime: TextStyle(12, .regular)
        case .pinnedName: TextStyle(11, .regular, lines: .atMost(1))
        case .scopeCaption: TextStyle(11, .regular, lines: .atMost(3))
        case .titleChipName: TextStyle(13, .bold, lines: .atMost(1))
        case .detailsTitle: TextStyle(22, .bold, lines: .atMost(2))
        case .detailsSubtitle: TextStyle(11, .regular)
        case .detailsTab: TextStyle(11, .regular)
        case .detailsTabSelected: TextStyle(11, .semibold)
        case .boxRow: TextStyle(13, .regular)
        case .memberName: TextStyle(10, .regular)
        case .searchSection: TextStyle(13, .semibold)
        case .searchMeta: TextStyle(11, .regular)
        case .emptyTitle: TextStyle(26, .bold)
        case .emptyBody: TextStyle(13, .regular)
        case .unavailableTitle: TextStyle(17, .bold)
        case .unavailableBody: TextStyle(11, .regular)
        case .cardTitle: TextStyle(11, .semibold, scaling: .transcript)
        case .cardSubtitle: TextStyle(10, .regular, scaling: .transcript)
        case .pollOption: TextStyle(13, .semibold, scaling: .transcript)
        case .introName: TextStyle(17, .semibold)
        case .introBody: TextStyle(12, .regular, lines: .atMost(3))
        case .setupTitle: TextStyle(26, .bold)
        case .setupBody: TextStyle(13, .regular)
        case .sasEmojiName: TextStyle(11, .regular)
        case .recoveryKey: TextStyle(15, .regular, design: .monospaced)
        }
    }

    /// The colour role 2.2's table gives the role: where it names two by context (a bubble's side, a quote's owner, a
    /// poll option's vote) the one of a received bubble, someone else's quote or an unvoted option; card text takes
    /// the label roles that `cardText` resolves over its footer.
    package var colour: ColourRole {
        switch self {
        case .bubbleBody, .bubbleCode: .bubbleTextReceived
        case .quoteText: .replyQuoteTextOther
        case .statusLine: .statusText
        case .replyCount, .photoCount: .statusInteractive
        case .pollOption: .pollUnvotedText
        case .senderName, .timeLine, .headerLine, .systemEvent, .rowPreview, .rowTime, .pinnedName, .scopeCaption, .detailsSubtitle,
            .detailsTab, .searchMeta, .emptyTitle, .emptyBody, .unavailableBody, .cardSubtitle, .introBody, .setupBody, .sasEmojiName:
            .secondaryLabel
        case .bubbleEmojiOnly, .tapbackCount, .composerText, .rowName, .titleChipName, .detailsTitle, .detailsTabSelected, .boxRow,
            .memberName, .searchSection, .unavailableTitle, .cardTitle, .introName, .setupTitle, .recoveryKey:
            .label
        }
    }
}

/// A role's size, weight, design, scaling and line limit.
nonisolated package struct TextStyle: Sendable, Hashable {
    /// The size at `TranscriptScale.standard`.
    package let pointSize: CGFloat
    /// The weight.
    package let weight: FontWeight
    /// The typeface design.
    package let design: FontDesign
    /// Whether the size follows the transcript scale.
    package let scaling: MetricScaling
    /// How many lines the role may take.
    package let lines: LineLimit

    /// A style; most roles are the default design, fixed size and unlimited lines.
    package init(
        _ pointSize: CGFloat, _ weight: FontWeight, design: FontDesign = .standard, scaling: MetricScaling = .fixed,
        lines: LineLimit = .unlimited
    ) {
        self.pointSize = pointSize
        self.weight = weight
        self.design = design
        self.scaling = scaling
        self.lines = lines
    }

    /// The size at `scale`.
    package func pointSize(at scale: TranscriptScale) -> CGFloat {
        scaling.apply(pointSize, scale: scale)
    }
}

/// The weights Fabric uses (DESIGN.md 2.2: no Light or thinner; Heavy only for the "HA HA" glyph).
nonisolated package enum FontWeight: String, Sendable, Hashable, CaseIterable {
    /// Regular.
    case regular
    /// Medium (the conversation header only).
    case medium
    /// Semibold: small secondary lines (times, status, header).
    case semibold
    /// Bold: names and titles.
    case bold
    /// Heavy: the "HA HA" tapback glyph only.
    case heavy

    /// The AppKit weight.
    package var appKit: NSFont.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        }
    }
}

/// The typeface designs Fabric uses; everything is SF Pro.
nonisolated package enum FontDesign: Sendable, Hashable, CaseIterable {
    /// SF Pro.
    case standard
    /// SF Mono (code, recovery keys).
    case monospaced
    /// SF Pro with monospaced digits (counts that change in place).
    case monospacedDigits
    /// SF Pro Rounded (the "HA HA" glyph).
    case rounded
}

/// How many lines a role may wrap to.
nonisolated package enum LineLimit: Sendable, Hashable {
    /// As many as the text needs.
    case unlimited
    /// At most this many; the last visible line truncates.
    case atMost(Int)
}

/// Whether a token follows the transcript scale (the "× s" column of DESIGN.md 2.2 and 2.3).
nonisolated package enum MetricScaling: Sendable, Hashable, CaseIterable {
    /// The same at every scale.
    case fixed
    /// Multiplied by the scale's factor.
    case transcript

    /// `value` at `scale`.
    package func apply(_ value: CGFloat, scale: TranscriptScale) -> CGFloat {
        switch self {
        case .fixed: value
        case .transcript: value * scale.factor
        }
    }
}

/// The fonts of the text roles (DESIGN.md 2.2), as `NSFont`s.
///
/// ```swift
/// label.font = FabricFont.font(.rowName)
/// text.font = FabricFont.font(.bubbleBody, scale: settings.transcriptScale)
/// ```
nonisolated package enum FabricFont {
    /// The font of `role` at `scale` (fixed roles ignore the scale).
    package static func font(_ role: TextRole, scale: TranscriptScale = .standard) -> NSFont {
        let style = role.style
        return font(size: style.pointSize(at: scale), weight: style.weight, design: style.design)
    }

    /// The monogram's font for an avatar of `diameter` points: 47 percent of the diameter, semibold (DESIGN.md 2.2).
    package static func monogram(diameter: CGFloat) -> NSFont {
        font(size: diameter * monogramShare, weight: .semibold, design: .standard)
    }

    /// The monogram's size as a share of the avatar's diameter: 24 pt capitals on a 72 pt pin [M 09, M73].
    package static let monogramShare: CGFloat = 0.47

    /// The "HA HA" tapback glyph's font: 7 pt SF Pro Rounded heavy (DESIGN.md 2.8).
    package static var tapbackLaugh: NSFont {
        font(size: 7, weight: .heavy, design: .rounded)
    }

    /// The system font of a size, weight and design.
    package static func font(size: CGFloat, weight: FontWeight, design: FontDesign) -> NSFont {
        switch design {
        case .standard:
            return NSFont.systemFont(ofSize: size, weight: weight.appKit)
        case .monospaced:
            return NSFont.monospacedSystemFont(ofSize: size, weight: weight.appKit)
        case .monospacedDigits:
            return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight.appKit)
        case .rounded:
            let base = NSFont.systemFont(ofSize: size, weight: weight.appKit)
            guard let rounded = base.fontDescriptor.withDesign(.rounded) else {
                return base
            }
            return NSFont(descriptor: rounded, size: size) ?? base
        }
    }
}
