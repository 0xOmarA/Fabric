package import AppKit
internal import FabricCore

/// A drawn transcript body with a native selection and a copy operation on a caller-owned pasteboard.
@MainActor
package protocol SuiteSelectableBody: AnyObject {
    func suiteSelect(_ range: NSRange) -> Bool
    func writeSelection(to board: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool
}

/// Clipboard and input-method operations for an isolated GUI suite. No system input source or general pasteboard changes.
@MainActor
package enum SuiteTextInput {
    package static let pasteboard: NSPasteboard? = {
        guard SuiteMark(bundle: .main) == .suite("gui"),
              ProcessInfo.processInfo.environment["FABRIC_SUITE_PRIVATE_PASTEBOARD"] == "1" else { return nil }
        return NSPasteboard.withUniqueName()
    }()

    static func perform(_ arguments: ArraySlice<String>, on view: NSTextView, in window: NSWindow) -> SuiteDriverCommands.Answer {
        let words = Array(arguments)
        switch words.first {
        case "paste", "paste-html":
            guard words.count == 2, let pasteboard else { return .failed(64, "paste requires an isolated pasteboard") }
            pasteboard.clearContents()
            pasteboard.setString(words[1], forType: words.first == "paste-html" ? .html : .string)
            // AppKit field editors have no composer pasteboard override. Give
            // them the private board explicitly, never the session clipboard.
            if view.isFieldEditor {
                guard view.readSelection(from: pasteboard) else { return .failed(4, "the field refused the paste") }
            } else {
                view.paste(nil)
            }
        case "paste-png":
            guard words.count == 2, let pasteboard, let data = FileManager.default.contents(atPath: words[1]) else {
                return .failed(64, "paste-png requires an isolated pasteboard and a readable PNG")
            }
            pasteboard.clearContents()
            pasteboard.setData(data, forType: .png)
            view.paste(nil)
        case "paste-files":
            let paths = Array(words.dropFirst())
            guard !paths.isEmpty, let pasteboard, paths.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else {
                return .failed(64, "paste-files requires an isolated pasteboard and existing files")
            }
            pasteboard.clearContents()
            pasteboard.writeObjects(paths.map { URL(fileURLWithPath: $0) as NSURL })
            view.paste(nil)
        case "select":
            guard words.count == 3, let start = Int(words[1]), let length = Int(words[2]),
                  start >= 0, length >= 0, start <= view.string.utf16.count, length <= view.string.utf16.count - start
            else { return .failed(64, "selection outside the text") }
            view.setSelectedRange(NSRange(location: start, length: length))
        case "mark":
            guard words.count == 2, view.isEditable else { return .failed(64, "mark needs editable text") }
            view.setMarkedText(words[1], selectedRange: NSRange(location: words[1].utf16.count, length: 0),
                               replacementRange: NSRange(location: NSNotFound, length: 0))
        case "state": break
        default: return .failed(64, "text-input takes state, select, mark, paste, paste-png or paste-files")
        }
        let selection = view.selectedRange()
        let marked = view.markedRange()
        let font = selection.length > 0 ? view.attributedString().fontAttributes(in: selection)[.font] as? NSFont : nil
        let bounds = view.visibleRect
        let top = view.characterIndexForInsertion(at: CGPoint(x: bounds.minX + view.textContainerInset.width, y: bounds.minY + 1))
        let details: [String: Any] = ["text": view.string, "marked": view.hasMarkedText(), "markedLength": marked.length,
                                      "selection": [selection.location, selection.length], "firstVisible": top,
                                      "undoGroups": view.undoManager?.groupingLevel ?? -1, "canUndo": view.undoManager?.canUndo ?? false,
                                      "canRedo": view.undoManager?.canRedo ?? false, "focused": window.firstResponder === view, "bold": font?.fontDescriptor.symbolicTraits.contains(.bold) == true]
        return .done(SuiteDriverCommands.json(details) + "\n")
    }
}
