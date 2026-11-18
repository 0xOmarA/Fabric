package import AppKit
internal import Foundation

/// The in-app driver's `picture` read: the window's own drawing, never the screen. The copy draws its first window at
/// the normal level (the one the driver's tree calls `w0`), frame view and all, so with its titlebar and toolbar, into
/// a bitmap with `cacheDisplay(in:to:)`, as the design renders draw a window that is never on screen. Nothing reads the
/// screen or asks for Screen Recording, the window need not be in front or even shown on a display, and nothing of
/// the Mac's own settings is read or written: the picture is what this process draws in the appearance and layout
/// direction it was given (row K7, its own `-Key value` launch arguments).
///
/// The picture is a 32-bit BMP, its rows top to bottom, each pixel blue, green, red and alpha (premultiplied) in sRGB:
/// the layout `screencapture -t bmp` writes, so a row reads either alike. It is written beside the driver's socket,
/// strictly inside the copy's data root, under a name of lowercase letters, digits and hyphens with `.bmp` added.
///
/// ```swift
/// let answer = SuitePicture.write(named: "dark", of: NSApplication.shared, into: socket.deletingLastPathComponent())
/// ```
@MainActor
package enum SuitePicture {
    /// The longest picture name.
    static let longestName = 40

    /// Draws the window and writes it as `<folder>/<name>.bmp`; answers one JSON line with the file's path, its size in
    /// pixels, the window's frame in points (top left, as the driver's tree gives frames), its backing scale, the
    /// appearance it drew in and its layout direction. Fails 64 on a bad name, 2 with no window, 4 when drawing or
    /// writing failed.
    static func write(named name: String?, of application: NSApplication, into folder: URL) -> SuiteDriverCommands.Answer {
        guard let name, isName(name) else {
            return .failed(64, "usage: axdrive picture <pid> <name> (1 to \(longestName) of a-z, 0-9 and -)")
        }
        guard let window = application.orderedWindows.first(where: { $0.isVisible && $0.level == .normal }) else {
            return .failed(2, "no windows")
        }
        guard let view = frameView(of: window), let image = drawing(of: window), let bmp = bmp(of: image) else {
            return .failed(4, "the window's drawing could not be read back")
        }
        let file = folder.appending(path: name + ".bmp")
        do {
            try bmp.write(to: file, options: .atomic)
        } catch {
            return .failed(4, "the picture could not be written")
        }
        let frame = window.frame
        let top = (window.screen ?? NSScreen.screens.first).map { $0.frame.maxY - frame.maxY } ?? 0
        let line: [String: Any] = [
            "path": file.path(percentEncoded: false), "width": image.width, "height": image.height,
            "frame": [Double(frame.minX), Double(top), Double(frame.width), Double(frame.height)],
            "scale": Double(window.backingScaleFactor), "appearance": window.effectiveAppearance.name.rawValue,
            "direction": view.userInterfaceLayoutDirection == .rightToLeft ? "right-to-left" : "left-to-right",
        ]
        return .done(SuiteDriverCommands.json(line) + "\n")
    }

    /// What `window` draws, frame view and all, at its backing scale: laid out, displayed and cached; nil for a window
    /// without a view or a bitmap. The window need not be shown.
    package static func drawing(of window: NSWindow) -> CGImage? {
        guard let view = frameView(of: window) else {
            return nil
        }
        window.layoutIfNeeded()
        view.displayIfNeeded()
        guard let cached = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: cached)
        return cached.cgImage
    }

    /// Whether `name` is 1 to `longestName` of lowercase letters, digits and hyphens: never a path.
    package static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= longestName && name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    /// The window's frame view, which holds the titlebar and toolbar beside the content view, or its content view for a
    /// window without a titlebar. `NSView.superview` is an `unowned(unsafe)` reference the strict memory checks refuse,
    /// so it is found as the nearest view the content view shares with the window's close button.
    static func frameView(of window: NSWindow) -> NSView? {
        guard let content = window.contentView else {
            return nil
        }
        if let close = window.standardWindowButton(.closeButton), let root = content.ancestorShared(with: close) {
            return root
        }
        return content
    }

    /// `image` as a 32-bit top-down BMP in sRGB, each pixel blue, green, red, alpha; nil when it cannot be redrawn so.
    package static func bmp(of image: CGImage) -> Data? {
        let width = image.width, height = image.height
        let rowBytes = width * 4
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else {
            return nil
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let drawn = context.makeImage(), drawn.bytesPerRow == rowBytes, let pixels = drawn.dataProvider?.data as Data?,
            pixels.count >= rowBytes * height
        else {
            return nil
        }
        var file = Data()
        let headers = 14 + 40
        let size = rowBytes * height
        file.append(contentsOf: Array("BM".utf8))
        append(UInt32(headers + size), to: &file)
        append(UInt32(0), to: &file)
        append(UInt32(headers), to: &file)
        append(UInt32(40), to: &file)
        append(UInt32(bitPattern: Int32(width)), to: &file)
        // A negative height: the rows run top to bottom.
        append(UInt32(bitPattern: -Int32(height)), to: &file)
        append(UInt16(1), to: &file)
        append(UInt16(32), to: &file)
        append(UInt32(0), to: &file)
        append(UInt32(size), to: &file)
        append(UInt32(2835), to: &file)
        append(UInt32(2835), to: &file)
        append(UInt32(0), to: &file)
        append(UInt32(0), to: &file)
        file.append(pixels.prefix(size))
        return file
    }

    /// Appends `value` little-endian.
    private static func append<Value: FixedWidthInteger>(_ value: Value, to data: inout Data) {
        for shift in stride(from: 0, to: Value.bitWidth, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }
}
