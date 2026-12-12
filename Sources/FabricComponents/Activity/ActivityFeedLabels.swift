/// The host supplies translated labels for the shared Activity controls, including compact menus.
package struct ActivityFeedLabels {
    package init() {}
    package var heading = "Activity"
    package var views = "Activity views"
    package var settings = "Activity settings"
    package var manageViews = "Add or manage Activity views"
    /// The add-view button's tooltip, shorter than its spoken name.
    package var addViewTip = "Add new view"
    package var allViews = "All Activity views"
    package var unreadOnly = "Unread only"
    package var filters = "Filters"
    package var reset = "Reset"
    package var resetFilters = "Reset filters"
    package var search = "Search activity"
    package var typeToFilter = "Type to filter"
    package var closeSearch = "Close search"
    package var more = "More Activity controls"
    package var density = "Row density"
    package var detailed = "Detailed"
    package var dense = "Dense"
    package var notifications = "Activity notifications"
    package var loading = "Loading activity…"
    package var markRead = "Mark as Read"
    package var clear = "Clear"
    package var restore = "Restore"
    package var deselect = "Deselect all"
    package var newest = "Newest first"
    package var oldest = "Oldest first"
    package var unreads = "Unreads"
    package var showAll = "Show all activity"
    package var selectOptions = "Select options"
    package var selectAllRows = "Select all"
    package var markSelectedRead = "Mark selected as read"
    package var clearSelected = "Clear selected"
    package var multiLine = "Multi-line view"
    package var singleLine = "Single-line view"
    package var markUnread = "Mark as unread"
    package var moreActions = "More actions"
    package var selectPage: (Int) -> String = { count in "Select \(count)" }
    package var filterCount: (Int) -> String = { count in "Filters (\(count))" }
    package var selected: (Int) -> String = { count in "\(count) selected" }
    package var selectedOnPage: (Int) -> String = { count in count == 1 ? "1 item selected on page." : "\(count) items selected on page." }
    package var selectAll: (Int) -> String = { "Select all \($0)" }
    package var sortOrder: (String) -> String = { order in "Sort activity (\(order))" }
    package var selectedView: (String) -> String = { view in "All Activity views (\(view) selected)" }
}
