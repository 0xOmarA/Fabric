package import AppKit
internal import Foundation

/// The in-app driver's `picture` read: the window's own drawing, never the screen. The copy draws its first window at
/// the normal level (the one the driver's tree calls `w0`), frame view and all, so with its titlebar and toolbar, into
/// a bitmap with `cacheDisplay(in:to:)`, as the design renders draw a window that is never on screen. Nothing reads the
/// screen or asks for Screen Recording, the window need not be in front or even shown on a display, and nothing of
/// the Mac's own settings is read or written: the picture is what this process draws in the appearance and layout
/// direction it was given (row K7, its own `-Key value` launch arguments).
///
/// The picture is a 32-bit BMP, its rows top to bottom, each pixel blue, green, red and alpha in sRGB:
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

    /// Draws the requested window or the first normal one and writes it as `<folder>/<name>.bmp`; answers one JSON line with the file's path, its size in
    /// pixels, the window's frame in points (top left, as the driver's tree gives frames), its backing scale, the
    /// appearance it drew in and its layout direction. Fails 64 on a bad name, 2 with no window, 4 when drawing or
    /// writing failed.
    static func write(
        named name: String?, of application: NSApplication, into folder: URL, includingSheets: Bool = false, target: NSWindow? = nil
    ) -> SuiteDriverCommands.Answer {
        guard let name, isName(name) else {
            return .failed(64, "usage: axdrive picture <pid> <name> (1 to \(longestName) of a-z, 0-9 and -)")
        }
        guard var window = target ?? application.orderedWindows.first(where: { $0.isVisible && $0.level == .normal }) else {
            return .failed(2, "no windows")
        }
        if includingSheets {
            while let parent = window.sheetParent { window = parent }
        }
        let drawing = includingSheets ? drawingWithSheets(of: window) : drawing(of: window)
        guard let view = frameView(of: window), let image = drawing, let bmp = bmp(of: image) else {
            return .failed(4, "the window's drawing could not be read back")
        }
        let file = folder.appending(path: name + ".bmp")
        do {
            try bmp.write(to: file, options: .atomic)
        } catch {
            return .failed(4, "the picture could not be written")
        }
        let frame = window.frame
        // Accessibility uses the top of the primary display for every window on the desktop.
        let top = NSScreen.screens.first.map { $0.frame.maxY - frame.maxY } ?? 0
        let line: [String: Any] = [
            "path": file.path(percentEncoded: false), "width": image.width, "height": image.height,
            "frame": [Double(frame.minX), Double(top), Double(frame.width), Double(frame.height)],
            "scale": Double(window.backingScaleFactor), "appearance": window.effectiveAppearance.name.rawValue,
            "direction": view.userInterfaceLayoutDirection == .rightToLeft ? "right-to-left" : "left-to-right",
        ]
        return .done(SuiteDriverCommands.json(line) + "\n")
    }

    /// Draws the window and its sheets at their actual positions, including the dim drawn by the parent.
    private static func drawingWithSheets(of window: NSWindow) -> CGImage? {
        guard let base = drawing(of: window) else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: base)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap)?.cgContext else { return nil }
        let scale = window.backingScaleFactor
        var child = window.attachedSheet
        while let sheet = child, sheet.isVisible {
            if sheet.alphaValue > 0, let image = drawing(of: sheet) {
                let frame = sheet.frame
                let placed = CGRect(x: (frame.minX - window.frame.minX) * scale, y: (frame.minY - window.frame.minY) * scale,
                                    width: frame.width * scale, height: frame.height * scale)
                context.draw(image, in: placed)
            }
            child = sheet.attachedSheet
        }
        return context.makeImage()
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
        // The display's colour space AppKit caches in, converted to sRGB, the space the row's colour checks read.
        guard let converted = cached.converting(to: .sRGB, renderingIntent: .default) else {
            return nil
        }
        return converted.cgImage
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

    /// `image` as a 32-bit top-down BMP, each pixel blue, green, red, alpha, its bytes as `image` holds them (sRGB once
    /// `drawing(of:)` converted them); nil for an image that is not 8 bits a channel in four bytes a pixel.
    package static func bmp(of image: CGImage) -> Data? {
        let width = image.width, height = image.height, stride = image.bytesPerRow
        guard width > 0, height > 0, image.bitsPerComponent == 8, image.bitsPerPixel == 32, stride >= width * 4,
            let order = channels(of: image), let data = image.dataProvider?.data as Data?, data.count >= stride * (height - 1) + width * 4
        else {
            return nil
        }
        let source = [UInt8](data)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let from = y * stride + x * 4, to = (y * width + x) * 4
                pixels[to] = source[from + order.blue]
                pixels[to + 1] = source[from + order.green]
                pixels[to + 2] = source[from + order.red]
                if let alpha = order.alpha {
                    pixels[to + 3] = source[from + alpha]
                }
            }
        }
        var file = Data()
        let headers = 14 + 40
        let size = pixels.count
        file.append(contentsOf: Array("BM".utf8))
        append(UInt32(headers + size), to: &file)
        append(UInt32(0), to: &file)
        append(UInt32(headers), to: &file)
        append(UInt32(40), to: &file)
        append(UInt32(bitPattern: Int32(width)), to: &file)
        // A negative height: the rows run top to bottom, as a `CGImage`'s do.
        append(UInt32(bitPattern: -Int32(height)), to: &file)
        append(UInt16(1), to: &file)
        append(UInt16(32), to: &file)
        append(UInt32(0), to: &file)
        append(UInt32(size), to: &file)
        append(UInt32(2835), to: &file)
        append(UInt32(2835), to: &file)
        append(UInt32(0), to: &file)
        append(UInt32(0), to: &file)
        file.append(contentsOf: pixels)
        return file
    }

    /// Where red, green, blue and alpha (none when skipped) lie among a pixel's four bytes of `image`; nil for a layout
    /// other than one byte a channel in a 32-bit pixel.
    static func channels(of image: CGImage) -> (red: Int, green: Int, blue: Int, alpha: Int?)? {
        let alphaFirst: Bool, hasAlpha: Bool
        switch image.alphaInfo {
        case .premultipliedFirst, .first: (alphaFirst, hasAlpha) = (true, true)
        case .noneSkipFirst: (alphaFirst, hasAlpha) = (true, false)
        case .premultipliedLast, .last: (alphaFirst, hasAlpha) = (false, true)
        case .noneSkipLast: (alphaFirst, hasAlpha) = (false, false)
        case .none, .alphaOnly: return nil
        @unknown default: return nil
        }
        let little: Bool
        switch image.byteOrderInfo {
        case .order32Little: little = true
        case .orderDefault, .order32Big: little = false
        case .order16Little, .order16Big, .orderMask: return nil
        @unknown default: return nil
        }
        // In memory: ARGB or RGBA for the default and big-endian orders, BGRA or ABGR for little-endian.
        let (red, green, blue, alpha) =
            switch (little, alphaFirst) {
            case (false, true): (1, 2, 3, 0)
            case (false, false): (0, 1, 2, 3)
            case (true, true): (2, 1, 0, 3)
            case (true, false): (3, 2, 1, 0)
            }
        return (red, green, blue, hasAlpha ? alpha : nil)
    }

    /// Appends `value` little-endian.
    private static func append<Value: FixedWidthInteger>(_ value: Value, to data: inout Data) {
        for shift in stride(from: 0, to: Value.bitWidth, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }
}
