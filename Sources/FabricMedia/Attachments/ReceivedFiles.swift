package import FabricCore
package import FabricProtocol
package import Foundation
internal import ImageIO
internal import UniformTypeIdentifiers

/// The quarantine mark of a received file (hostile-input audit A5): the `com.apple.quarantine` attribute a browser writes
/// on what it downloads, so Gatekeeper and the file's opener check the file before it is opened or run. Every path that
/// writes a received file where the person or another app can open it goes through `apply(to:)`, the one function that
/// writes the mark: the file Quick Look and the player read (which Quick Look's Open With hands to another app), Save…,
/// a file dragged out and a file shared.
///
/// The attribute is `0081;<seconds since 1970 in hex>;Fabric;`: quarantined and downloaded, the time it was written,
/// Fabric as the agent, and no event identifier. The origin a browser adds lives only in the person's quarantine events
/// database, which Launch Services writes when a mark goes through it; Fabric writes the attribute itself instead
/// (`QuarantineAttributeIsland`), so tests never add rows to that database, and no origin is recorded.
///
/// ```swift
/// let mark = ReceivedFileMark(now: { Date() })
/// try mark.apply(to: destination)
/// ```
package struct ReceivedFileMark: Sendable {
    /// The name the mark gives as the agent that wrote the file.
    package static let agentName = "Fabric"
    /// The attribute's flags: quarantined (0x0001) by a download (0x0080).
    static let flags = "0081"

    /// The wall time the mark is dated with.
    private let now: @Sendable () -> Date

    /// A mark dated by `now`.
    package init(now: @escaping @Sendable () -> Date) {
        self.now = now
    }

    /// The mark dated by the wall clock `clock` reads (the account's Mac clock).
    package init(clock: @escaping @Sendable () -> ServerInstant) {
        self.init { Date(timeIntervalSince1970: Double(clock().milliseconds) / 1_000) }
    }

    /// The attribute's text for a file written now.
    package var attribute: String {
        let seconds = UInt64(max(now().timeIntervalSince1970, 0))
        return "\(Self.flags);\(String(seconds, radix: 16));\(Self.agentName);"
    }

    /// Writes the mark on the file at `url`, replacing any mark it had; a file that cannot take it fails, and the caller
    /// then hands the file to nobody.
    package func apply(to url: URL) throws(MediaStorageFailure) {
        guard QuarantineAttributeIsland.write(Array(attribute.utf8), to: url.path(percentEncoded: false)) else {
            throw .io
        }
    }
}

/// The name a received file is handed to the system under (a viewer, Quick Look, Open With, a save or a share): the
/// message's file name, with the extension of the type its bytes are when the name has none or names another type, so
/// the system reads a picture as the picture it is and never as unknown data (the owner's report of 2026-11-16: a click
/// on a picture showed a blank document with a question mark, the cache file it was handed having no extension).
package enum OpenedFileName {
    /// `name` for the bytes at `url`: the type of the bytes decides (a picture ImageIO recognises, or a PDF by its
    /// signature); a name with no extension, or one that names no particular type (".dat", an unknown one), takes the
    /// bytes' extension; a name whose extension names another particular type keeps it and takes the bytes' after it; a
    /// name whose extension already fits the bytes, and the name of bytes recognised as neither, stay as they are.
    package static func name(_ name: SafeFileName, contentsOf url: URL) -> SafeFileName {
        guard let sniffed = sniffedType(at: url) else {
            return name
        }
        return typed(name, as: sniffed)
    }

    /// The name Save offers for a file named `name` whose message declares `declared`, before any byte is fetched: the
    /// same rule with the declared type, never an extension macOS would run, install or mount, and `name` as it is
    /// without a declared type.
    package static func suggested(_ name: SafeFileName, declared: DeclaredMimeType) -> SafeFileName {
        guard case .hint(let mimeType) = declared, let type = UTType(mimeType: mimeType.rawValue), !type.isDynamic,
            let pathExtension = type.preferredFilenameExtension, !ReceivedFileWarning.runnableExtensions.contains(pathExtension.lowercased()),
            ReceivedFileWarning.of(name: SafeFileName(untrusted: "file." + pathExtension, sniffedExtension: .known(pathExtension)), declared: .absent) == nil
        else {
            return name
        }
        return typed(name, as: type)
    }

    /// `name` with the extension of `type` by the rule of `name(_:contentsOf:)`.
    static func typed(_ name: SafeFileName, as type: UTType) -> SafeFileName {
        guard let typeExtension = type.preferredFilenameExtension else {
            return name
        }
        let current = (name.value as NSString).pathExtension
        guard !current.isEmpty else {
            return SafeFileName(untrusted: name.value + "." + typeExtension, sniffedExtension: .known(typeExtension))
        }
        guard let named = UTType(filenameExtension: current), !named.isDynamic, named != .data else {
            let stem = (name.value as NSString).deletingPathExtension
            return SafeFileName(untrusted: stem + "." + typeExtension, sniffedExtension: .known(typeExtension))
        }
        if named.conforms(to: type) {
            return name
        }
        return SafeFileName(untrusted: name.value + "." + typeExtension, sniffedExtension: .known(typeExtension))
    }

    /// The type the bytes at `url` are: a picture ImageIO recognises, or a PDF by its `%PDF-` signature; nil otherwise.
    static func sniffedType(at url: URL) -> UTType? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), let identifier = CGImageSourceGetType(source) as String?,
            let type = UTType(identifier), type.conforms(to: .image)
        {
            return type
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 5)) ?? Data()
        return head == Data("%PDF-".utf8) ? .pdf : nil
    }
}

/// The uniform type a received file named `name` is handed on as (a drag's promise, a share's item): its extension's,
/// or plain data without a known one.
package enum ReceivedFileType {
    /// The type identifier of a file named `name`.
    package static func identifier(of name: SafeFileName) -> String {
        (UTType(filenameExtension: (name.value as NSString).pathExtension) ?? .data).identifier
    }
}

/// What a received file's name and declared type say about it, which its card shows and which makes Open ask first
/// (hostile-input audit A5): nothing, a file macOS would run, install or mount (an app, a script, Terminal settings, a
/// disk image, a shortcut, an installer package), or a file whose declared type and name disagree.
package enum ReceivedFileWarning: Sendable, Equatable {
    /// The name's extension is one macOS runs, installs or mounts; `kind` is the system's name for it.
    case runs(kind: String)
    /// The declared type and the name's extension disagree; `kind` is the system's name for the extension's type and
    /// `declared` for the declared one.
    case typeDiffers(kind: String, declared: String)

    /// The warning for a file named `name` whose message declares `declared`, or nil when the name is an ordinary file's
    /// and agrees with the declared type.
    package static func of(name: SafeFileName, declared: DeclaredMimeType) -> ReceivedFileWarning? {
        let pathExtension = (name.value as NSString).pathExtension.lowercased()
        guard !pathExtension.isEmpty else {
            return nil
        }
        let named = UTType(filenameExtension: pathExtension)
        let kind = named?.localizedDescription ?? pathExtension.uppercased()
        if runnableExtensions.contains(pathExtension) || named.map(isRunnable) == true {
            return .runs(kind: kind)
        }
        guard case .hint(let mimeType) = declared, let declaredType = UTType(mimeType: mimeType.rawValue), let named, !named.isDynamic,
            !declaredType.isDynamic
        else {
            return nil
        }
        guard named.conforms(to: declaredType) || declaredType.conforms(to: named) || declaredType == .data || declaredType == .item else {
            return .typeDiffers(kind: kind, declared: declaredType.localizedDescription ?? mimeType.rawValue)
        }
        return nil
    }

    /// Whether the system counts `type` as something it runs, installs or mounts.
    private static func isRunnable(_ type: UTType) -> Bool {
        [UTType.application, .applicationBundle, .executable, .script, .shellScript, .diskImage, .unixExecutable, .appleScript, .osaScript]
            .contains { type.conforms(to: $0) }
    }

    /// Extensions macOS runs, installs, mounts or follows on a double click, whatever type the system names them: apps
    /// and their parts, scripts and Terminal files, installer packages and profiles, disk images, shortcuts and
    /// workflows, internet locations, and Java launchers.
    static let runnableExtensions: Set<String> = [
        "app", "appex", "xpc", "prefpane", "saver", "qlgenerator", "mdimporter", "plugin", "bundle", "kext", "osax", "action", "definition",
        "command", "terminal", "tool", "sh", "bash", "zsh", "csh", "tcsh", "ksh", "fish", "py", "pl", "rb", "php", "js", "jxa",
        "scpt", "scptd", "applescript", "workflow", "shortcut", "pkg", "mpkg", "mobileconfig", "configprofile",
        "dmg", "iso", "img", "sparseimage", "sparsebundle", "cdr", "toast",
        "webloc", "inetloc", "fileloc", "url", "afploc", "ftploc", "jar", "jnlp", "exe", "msi", "bat", "cmd", "vbs", "ps1",
    ]
}

/// Whether a received file is web content (SVG, HTML, XHTML, XML or a web archive) that a viewer would render with a web
/// engine (hostile-input audit, media): its declared type, its name's extension, or its first bytes say so. Such a file
/// is never handed to Quick Look or the player; it can still be saved, dragged out or shared, marked.
package enum WebContentCheck {
    /// Whether the file at `url` named `name`, declared `declared`, is web content.
    package static func isWebContent(_ url: URL, name: SafeFileName, declared: DeclaredMimeType) -> Bool {
        if case .hint(let mimeType) = declared, webTypes.contains(mimeType.rawValue.lowercased()) {
            return true
        }
        if webExtensions.contains((name.value as NSString).pathExtension.lowercased()) {
            return true
        }
        return startsAsMarkup(url)
    }

    /// Whether the file's first bytes, past a byte order mark and white space, open markup a browser renders: an XML
    /// declaration, a document type, `<svg` or `<html` (any case), or SVG's or HTML's root anywhere in the first 4 KiB.
    static func startsAsMarkup(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4_096), !head.isEmpty else {
            return false
        }
        let text = String(decoding: head, as: UTF8.self).lowercased()
        let trimmed = text.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        guard trimmed.hasPrefix("<") else {
            return false
        }
        return ["<?xml", "<!doctype", "<svg", "<html", "<!--"].contains { trimmed.hasPrefix($0) } || text.contains("<svg") || text.contains("<html")
            || text.contains("<script")
    }

    /// Declared types of web content.
    static let webTypes: Set<String> = [
        "image/svg+xml", "text/html", "application/xhtml+xml", "text/xml", "application/xml", "application/x-webarchive", "message/rfc822",
        "multipart/related", "text/javascript", "application/javascript",
    ]

    /// Extensions of web content.
    static let webExtensions: Set<String> = ["svg", "svgz", "html", "htm", "xhtml", "xht", "shtml", "xml", "webarchive", "mht", "mhtml", "eml"]
}
