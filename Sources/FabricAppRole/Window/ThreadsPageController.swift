package import AppKit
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
package final class ThreadsPageController: NSViewController {
    /// The page's header.
    package let header = PageHeaderView(title: L10n.threadsPageTitle())
    /// The cards.
    package let threads: ThreadListViewController

    /// A page showing `threads` under its header.
    package init(threads: ThreadListViewController) {
        self.threads = threads
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header over the cards.
    override package func loadView() {
        let root = ThreadsPageView(header: header)
        addChild(threads)
        root.cards = threads.view
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.threadsPageTitle())
        view = root
    }

    /// The view taking the keyboard: the cards' table.
    package var keyboardTarget: NSView {
        threads.table
    }

    /// Puts the keyboard in the cards.
    package func focus() {
        _ = view
        FormKit.window(of: view)?.makeFirstResponder(keyboardTarget)
    }
}

/// The page's view: the header along the top and the cards under it.
private final class ThreadsPageView: NSView {
    /// The page's header.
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

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The header at its height along the top; the cards fill the rest.
    override func layout() {
        super.layout()
        let height = min(PageHeaderView.height, bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
        cards?.frame = NSRect(x: 0, y: height, width: bounds.width, height: max(bounds.height - height, 0))
    }
}
