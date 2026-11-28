package import AppKit

/// Sign-in and onboarding geometry from DESIGN 3.22.1, 3.22.2 and 3.23.
nonisolated package enum SetupPageMetrics {
    /// The column's width: Slack's 400 pt sign-in column.
    package static let columnWidth: CGFloat = 400
    /// The widest the title runs: Slack's headline overhangs the column.
    package static let titleWidth: CGFloat = 600
    /// Where the header's centre sits under the page's top: Slack's brand mark (`states/001`: rows 24 to 53 at 1x).
    package static let headerCentre: CGFloat = 38
    /// Where the title's line starts under the page's top, so its capitals start 95 pt down as Slack's headline does
    /// (`states/001`, gallery `02-desktop-onboarding/01`).
    package static let titleTop: CGFloat = 90
    /// Where an onboarding step's title line starts, so its capitals start 125 pt down and the kicker's 79 pt down as
    /// Slack's desktop onboarding step's (gallery `02-desktop-onboarding/05`, measured at its 1.39 px per pt).
    package static let stepTitleTop: CGFloat = 120
    /// An onboarding step's column: Slack's step measure (`states/012` at 1x: the field 660 pt wide).
    package static let stepColumnWidth: CGFloat = 660
    /// An onboarding step's column's leading inset.
    package static let stepLeadingInset: CGFloat = 77
    /// The least space under the column's last row.
    package static let columnMargin: CGFloat = 32
    /// A sheet page's inset on every side, as every Settings sheet's (`sheetPadding`, V1N-2).
    package static let sheetInset: CGFloat = 24
    /// The clearance below device sign-in's visible Cancel action.
    package static let deviceGrantBottomMargin: CGFloat = 16
    /// The smallest readable QR plate in a short device sign-in page.
    package static let minimumDeviceGrantSide: CGFloat = 128
    /// The visible continuation line when an unusually short device sign-in scrolls.
    package static let deviceGrantScrollHintHeight: CGFloat = 22
    /// The space from the device sign-in instruction to the QR plate.
    private static let deviceGrantPictureGap: CGFloat = 12
    /// The space on either side of the manual code.
    private static let deviceGrantCodeGap: CGFloat = 6
    /// The clearance between the entry address, status and Cancel.
    private static let deviceGrantStatusGap: CGFloat = 8
    /// The native stage and reauthentication sheet with 60 pt beside the form.
    package static let authenticationSheetWidth: CGFloat = 520
    /// Enough room for the registration title and the first field above pinned actions.
    package static let minimumRegistrationViewport: CGFloat = 240
    /// The least space beside the column on a page narrower than the column and these margins.
    package static let sideMargin: CGFloat = 20
    /// The gap below a field or select before an error or status line (DESIGN 3.22.2).
    private static let fieldLineGap: CGFloat = 7
    /// The height of the callout pointer beneath an input.
    package static let calloutPointerHeight: CGFloat = 10
    /// The gap from a field to the start of the callout body.
    private static let fieldCalloutBodyGap: CGFloat = 20
    /// The initial sidebar container size before the window lays out the full-page sign-in view.
    package static let containerSize = CGSize(width: 440, height: 600)

    /// The space above a row of this kind under a row of `previous`, measured on Slack's sign-in pages (`states/002` at
    /// 2x): 19 pt from a field's 46 pt box to the primary, 20 pt from a link, 16 pt between stacked fields and between
    /// provider buttons, the "OR" divider's hairline 31 pt under the primary and 35 pt over the first provider; and on
    /// "Sign in to Slack" (`preferences/072` at 1x), whose providers come first: the hairline 35 pt under the last
    /// provider and 35 pt over the field.
    package static func gap(before kind: SetupRowKind, after previous: SetupRowKind?) -> CGFloat {
        switch (previous, kind) {
        case (nil, _): 0
        case (.header, .kicker), (.header, .title): 24
        case (.kicker, .title): 8
        case (.title, .body): 5
        case (.field, .fieldLine), (.popUp, .fieldLine): fieldLineGap
        case (.title, .spinner): 16
        case (.body, .spinner): 24
        case (.title, .centredLink), (.body, .centredLink): 16
        case (.body, .field): 34
        case (.field, .callout): fieldCalloutBodyGap - calloutPointerHeight
        case (.callout, .primary): 18
        case (.field, .primary): 19
        case (.title, _), (.body, _), (.kicker, _): 32
        case (.field, .popUp): 12
        case (_, .trailingLink): 8
        case (.trailingLink, .line): 2
        case (_, .primary): 20
        case (.primary, .divider): 21
        case (.divider, .method): 25
        case (.method, .divider): 25
        case (.divider, .field): 26
        case (_, .divider), (.divider, _): 24
        case (.method, .method): 16
        case (_, .createAccount): 24
        case (.createAccount, .line): 4
        case (_, .other): 12
        case (_, .leading): 16
        case (_, .notice), (.notice, _): 12
        case (_, .fieldLine), (.fieldLine, _): 16
        case (.field, .field): 16
        case (.field, .line): 8
        case (.qrCode, .grantCode): 16
        case (.grantCode, _): 16
        case (.recoveryKey, _): 16
        case (_, .checkbox), (.checkbox, _): 16
        default: 16
        }
    }

    /// Keeps the device picture, manual code, address and actions close together.
    package static func deviceGrantGap(before kind: SetupRowKind, after previous: SetupRowKind?) -> CGFloat {
        switch (previous, kind) {
        case (.title, .qrCode), (.body, .qrCode): deviceGrantPictureGap
        case (.qrCode, .grantCode), (.grantCode, .line): deviceGrantCodeGap
        case (.line, .notice), (.notice, .leading): deviceGrantStatusGap
        default: gap(before: kind, after: previous)
        }
    }

    /// The space above a row of this kind under a row of `previous` on an onboarding step, measured on Slack's step
    /// (`states/012` at 1x): the kicker's capitals 46 pt over the title's, the lead's capitals 29 pt under the title's
    /// baseline, and the next part 30 pt under the lead's baseline.
    package static func stepGap(before kind: SetupRowKind, after previous: SetupRowKind?) -> CGFloat {
        stepGapOnStep(before: kind, after: previous)
    }

    /// The space above a row of this kind under a row of `previous` on a sheet page, as the Settings sheets space their
    /// title, body, fields and buttons (`FormSheet`): 8 pt under the title, 16 pt between parts, 20 pt over the buttons.
    package static func sheetGap(before kind: SetupRowKind, after previous: SetupRowKind?) -> CGFloat {
        switch (previous, kind) {
        case (nil, _): 0
        case (.title, .body): 8
        case (_, .buttons): 20
        default: 16
        }
    }

    /// `stepGap`'s measures.
    private static func stepGapOnStep(before kind: SetupRowKind, after previous: SetupRowKind?) -> CGFloat {
        switch (previous, kind) {
        case (nil, _): 0
        case (.kicker, .title): 28
        case (.title, .body): 11
        case (.body, _): 27
        case (.title, _): 32
        case (_, .buttons): 32
        default: 16
        }
    }
}
