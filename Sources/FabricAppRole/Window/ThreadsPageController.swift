package import FabricComponents
package import AppKit
internal import FabricPresentation
internal import FabricTextLayout
internal import FabricStrings
package import FabricUI

/// The Threads page (DESIGN.md 3.4.3), which the Home list's Threads link opens in the conversation card's place, as
/// Slack's Threads view: the page header titled Threads over the cards of every thread the account took part in, across
/// its conversations, the most recently active first (`ThreadListModel` over `.participated`). Each card is headed by its
/// conversation's name and mark; its rows, its reply box and its menu work as the Threads tab's do.
///
/// ```swift
/// let page = ThreadsPageController(threads: ThreadListViewController(...))
/// page.threads.show(ThreadListModel(scope: .participated, ...))
/// ```
package final class ThreadsPageController: ProgrammaticViewController {
    package let header = PageHeaderView(title: L10n.threadsPageTitle())
    /// The cards.
    package let threads: ThreadListViewController

    /// A page showing `threads` under its header.
    package init(threads: ThreadListViewController) {
        self.threads = threads
        super.init()
    }

    /// The header over the cards.
    override package func loadView() {
        let root = ThreadsPageView(header: header)
        addChild(threads)
        root.cards = threads.view
        threads.onNewReplies = { [weak self] in self?.header.threadJump = $0 }
        threads.readingContextChanged = { [weak self] in self?.showContext($0) }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.threadsPageTitle())
        view = root
    }

    /// Reuse the reply preview so a spoiler, deletion or unavailable original is
    /// treated exactly as it is in the composer. No overlay covers the transcript.
    private func showContext(_ thread: ThreadListItem?) {
        let heading = L10n.threadsPageTitle()
        let title = NSMutableAttributedString(string: heading, attributes: [
            .font: FabricFont.font(.headerTitle), .foregroundColor: FabricColor.color(.bodyText),
        ])
        if let thread {
            let room = threads.conversationTitle(of: thread.id)
            let preview: String
            if case .shown(let content) = thread.root, let quote = ComposerReplyPreview(content: content) {
                preview = quote.quote
            } else {
                preview = AppCopy.threadRootHidden
            }
            title.append(NSAttributedString(string: "    \u{2068}\(room)\u{2069}", attributes: [
                .font: FabricFont.font(size: 14, weight: .bold, design: .standard), .foregroundColor: FabricColor.color(.nameText),
            ]))
            let status = thread.conversation.notEncrypted ? "  ·  " + L10n.headerNotEncrypted() : ""
            title.append(NSAttributedString(string: status + "  ·  \u{2068}\(preview)\u{2069}", attributes: [
                .font: FabricFont.font(size: 14, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.metaText),
            ]))
        }
        header.title.attributedStringValue = title
        header.title.setVoiceOverLabel(title.string)
        header.setAccessibilityLabel(title.string)
    }

    /// The view taking the keyboard: the cards' table.
    package var keyboardTarget: NSView {
        threads.table
    }

    /// Puts the keyboard in the cards.
    package func focus() {
        _ = view
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
        threads.finishOpening()
    }
}

/// The page's view: the header along the top and the cards under it.
private final class ThreadsPageView: FlippedProgrammaticView {
    private let header: PageHeaderView
    /// The cards' view, under the header.
    var cards: NSView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let cards {
                addSubview(cards, positioned: .below, relativeTo: header)
            }
            needsLayout = true
        }
    }

    /// A page view with `header` along its top.
    init(header: PageHeaderView) {
        self.header = header
        super.init(frame: .zero)
        addSubview(header)
    }

    /// The header at its height along the top; the cards fill the rest.
    override func layout() {
        super.layout()
        let height = min(PageHeaderView.height, bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        cards?.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(bounds.height - height, 0))
    }
}
