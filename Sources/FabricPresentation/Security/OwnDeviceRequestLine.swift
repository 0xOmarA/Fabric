/// The words and the one action of the health line for a verification request from another of the user's own devices
/// (DESIGN.md 3.14.8): a tier-2 [C36] line of that account at the bottom of the list pane, the device's glyph in place
/// of the triangle, "“Work iPhone” wants to verify." with Verify…, or the unsupported form with Ignore. The device name
/// is its own part so the view truncates only the name, in the middle and inside its quotes; the rest of the sentence
/// never truncates, and `help` holds the whole sentence for the tooltip and VoiceOver.
///
/// ```swift
/// let line = OwnDeviceRequestLine(deviceName: "Work iPhone", methods: .supported)
/// Text(line.quotedName + line.rest)   // “Work iPhone” wants to verify.
/// ```
nonisolated package struct OwnDeviceRequestLine: Sendable, Equatable {
    /// The device's name in curly quotes, or "Your other device" when it has none: the only part that truncates.
    package let quotedName: String
    /// The name as typed, when the device has one (the view truncates it inside its quotes).
    package let name: String?
    /// The rest of the sentence after the name, which never truncates.
    package let rest: String
    /// The line's one button.
    package let action: OwnDeviceRequestAction
    /// The device's glyph.
    package let glyph: DeviceGlyph
    /// The whole sentence of 3.14.7, for the tooltip and VoiceOver's help.
    package let help: String

    /// The line for a request from the device named `deviceName` (nil when it has no display name) whose methods
    /// Fabric does or does not support.
    package init(deviceName: String?, deviceID: String? = nil, methods: RequestMethodSupport) {
        let name = deviceName.flatMap { $0.isEmpty ? nil : $0 }
        self.name = name
        quotedName = name.map { "“\($0)”" } ?? deviceID.map { "Device \($0)" } ?? "Your other device"
        glyph = DeviceGlyph(name: name)
        switch methods {
        case .supported:
            rest = " wants to verify."
            action = .verify
            help = "\(quotedName) wants to verify."
        case .unsupported:
            rest = " wants to verify, but Fabric doesn't support its methods."
            action = .ignore
            help =
                name.map { "Your other device “\($0)” wants to verify, but it doesn't offer a method Fabric supports." }
                ?? "\(quotedName) wants to verify, but it doesn't offer a method Fabric supports."
        }
    }

    /// The rest as the line shows it when the pane is too narrow for even a truncated name: from the verb, capitalised.
    package var restWithoutName: String {
        let trimmed = rest.drop { $0 == " " }
        return trimmed.prefix(1).uppercased() + trimmed.dropFirst()
    }

    /// The rests the line tries after the quoted name, widest first: the whole rest, then for the unsupported form a
    /// shorter one that still says Fabric can't, so the name stays on a narrower pane. The last is also tried with the
    /// name truncated.
    package var namedRests: [String] {
        switch action {
        case .verify: [rest]
        case .ignore: [rest, " wants to verify, but Fabric can't."]
        }
    }

    /// The sentences the line falls back to, widest first, when not even a truncated name fits: the rest from the verb,
    /// then for the unsupported form shorter sentences that still say Fabric can't verify, so the line fits the 200 pt
    /// minimum pane beside Ignore. The tooltip and VoiceOver keep the whole sentence.
    package var namelessForms: [String] {
        switch action {
        case .verify: [restWithoutName]
        case .ignore: ["Wants to verify, but Fabric can't.", "Fabric can't verify it.", "Can't verify."]
        }
    }

    /// The sentence as the line shows it when nothing truncates.
    package var sentence: String {
        quotedName + rest
    }
}

/// Whether the request's `methods` include one Fabric offers (`end_to_end_encryption.md`: with none, tell the user and
/// let them reject it manually, without cancelling).
nonisolated package enum RequestMethodSupport: Sendable, Equatable {
    /// At least one method Fabric supports: Verify….
    case supported
    /// None: Ignore only, which sends `m.key.verification.cancel` with `m.user`.
    case unsupported
}

/// The own-device line's button.
nonisolated package enum OwnDeviceRequestAction: Sendable, Equatable {
    /// Verify…, which opens the verification sheet at the request's accept step.
    case verify
    /// Ignore, which sends the cancel with `m.user`.
    case ignore

    /// The button's title.
    package var title: String {
        switch self {
        case .verify: "Verify…"
        case .ignore: "Ignore"
        }
    }
}

/// The symbol of one of the user's devices (DESIGN.md 3.14.1: `laptopcomputer`, `desktopcomputer`, `iphone`). Matrix
/// devices carry no kind, only a display name, so the glyph is read from the words a client puts in that name: phone
/// and tablet names take the phone, Mac laptops and "laptop" the laptop, and everything else, unnamed devices included,
/// the desktop.
nonisolated package enum DeviceGlyph: Sendable, Equatable, CaseIterable {
    /// `laptopcomputer`.
    case laptop
    /// `desktopcomputer`.
    case desktop
    /// `iphone`.
    case phone

    /// The glyph for a device named `name`.
    package init(name: String?) {
        let words = (name ?? "").lowercased()
        if Self.phoneWords.contains(where: words.contains) {
            self = .phone
        } else if Self.laptopWords.contains(where: words.contains) {
            self = .laptop
        } else {
            self = .desktop
        }
    }

    /// Words in the names clients give phones and tablets.
    private static let phoneWords = ["iphone", "ipad", "android", "pixel", "galaxy", "phone", "mobile"]
    /// Words in the names clients give laptops.
    private static let laptopWords = ["macbook", "laptop", "notebook"]
}
