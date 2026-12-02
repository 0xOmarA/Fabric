# Activity for Fabric

Desktop product and implementation specification · 2 December 2026 · baseline `591ec27a59`

Give the bell in Fabric's left rail one job. After a day away, a person should be able to open it, find who spoke to them, answer in context, and get the number back to zero without visiting every busy room. In a room with 400 ordinary posts and one direct mention, the default result is **one Activity notification**. The 400 posts are still available in All Unreads. A later reaction to your answer appears in Activity without increasing the bell number.

**Merge the existing Mentions window into Activity.** The sidebar has one bell labelled **Activity**. Inside it, select **Mentions** to see messages that mentioned you, or choose **All → Filters → Mentions** to combine mentions with other filters. The bell, page heading and window stay Activity. A mention in a DM can appear in All, DMs and Mentions. Reading or clearing it in any one of them updates the others and changes the bell once. Slack describes this as one inbox and explicitly lists Mentions as a filter. [Slack’s Activity announcement](https://slack.com/blog/news/slack-activity-triage-for-notifications) · [Slack’s Activity guide](https://slack.com/help/articles/19693583638803-Get-your-work-done-from-the-Activity-view)

![Fabric design mockup. Three unread notifications in Activity with a previously read reaction open beside the feed.](detailed.png)

The bell reads three in all four drawings. Checkboxes, filters and opening an already-read reaction leave that number alone. [Mentions selected inside Activity](mentions.png) · [Dense selection](dense-selection.png) · [Filter popover](filters.png)

## Read in this order

| Document | What to implement from it |
| --- | --- |
| [Inbox rules](inbox-rules.md) | Which events qualify, what each badge counts, how grouping works, and what opening, reading, clearing, replying, muting and changing a preference do. |
| [Interface](interface.md) | Rail, hover preview, full feed, split window, detached window, controls, copy, keyboard, VoiceOver and reusable components. |
| [Keyboard parity](keyboard.md) | Ownership of every Slack Mac shortcut in Fabric’s 126-row census, extra Activity and accessibility bindings, conflict migration and real-window tests. |
| [Implementation and acceptance](implementation.md) | Source-file map, projection, storage, cross-device commands, migration, delivery order, fixtures and release checks. |
| [Worked examples](examples.json) | Four ordered scenarios with exact badge values, group counts, individual message IDs and command effects. |

Rules and tests in these pages are the proposed Fabric contract. Names marked *proposed* describe work to build. Existing types and paths are named separately. A milestone is independently testable. Delivering the first one does not complete the feature.

## The experience to build

1. **Enter.** Click Activity below DMs or press Control-3 or Command-Shift-M. The ordinary room list gives way to a neutral inbox. The first visit shows All, newest first, Detailed. Returning restores the last view. Merely entering, scrolling, or opening a filter never consumes a notification.
2. **Find the work.** Seed All, DMs, Mentions and Threads in the Activity tab strip for a fresh account. Preserve the user’s saved tab order and visibility. Mentions is always available in Filters. Turn on Unreads, filter by source or space, search this feed, or make a saved tab. A saved “Release” view can show unread mentions and followed threads in the Release space. Its count can fall to zero while the bell still has work from other rooms.
3. **Act.** Click a row. Fabric shows the actual message or thread beside the list, with the actual composer. Reply, check a reaction, or handle an invitation in place. Closing the detail returns to the same place. A person can leave this inbox open in its own window.
4. **Finish or defer.** Read keeps an item in the feed. Clear files the selected notification in Cleared and reads it. A reminder brings a task back at its due time. Completing a reminder, declining an invite and clearing a notification are three distinct commands.

## Reference and parity decisions

Target Slack's **current desktop Activity**, introduced as Activity 2.0. Use the macOS interaction model and the current Help Center. The repository has reference material from several generations, including design experiments. The review references for this feature are `activity/001–024` and `059` under the local Slack capture collection. Use 001–007 for the controls changing state, 008–015 for real rows, 019–024 for split layout and selection. The illustrated prototypes 025–028 and the legacy feed 029–034 are historical. Use fictional content in new renders. The interface chapter includes enough geometry and sample copy to work without the captures. [Slack Activity guide](https://slack.com/help/articles/19693583638803-Get-your-work-done-from-the-Activity-view) · [Slack Design's account and illustrations](https://slack.design/articles/no-small-task-evolving-the-way-millions-catch-up-in-slack/)

| Evidence | Consequence for Fabric |
| --- | --- |
| Slack documents DMs, mentions, followed threads, explicitly selected room posts, reactions, invitations, apps, reminders, VIPs, cleared history, filters, saved views and two densities. | Build each source with a real producer and each control with a working command. Map channels to Fabric rooms and sections to Fabric sidebar sections, tags and spaces. Offer VIP and scope filtering to Fabric accounts without a Slack plan concept. [Activity guide](https://slack.com/help/articles/19693583638803-Get-your-work-done-from-the-Activity-view) |
| Slack's current notification settings distinguish permanent feed categories from optional ones. Its keyword rules also distinguish followed and unrelated threads. | Put optional inputs in account Notifications settings. Keep personal filters in Activity. Offer the optional suggested-unreads source as a separate, initially off choice. [Notification settings](https://slack.com/help/articles/201355156-Configure-your-Slack-notifications) |
| A current first-hand test saw individual reactions appear without increasing the rail number. A separate room test saw direct mentions survive a mute. The short Activity overview does not spell out either exception. | Reactions are visible and quiet. Direct addressing survives a room mute in the inbox. Preserve the user's system alert settings. [Reaction observations](https://slack.green/en/blog/slack-reaction-notifications) · [Room notification observations](https://slack.green/en/blog/slack-channel-notification-settings) · [Slack's mute rules](https://slack.com/help/articles/204411433-Mute-channels-and-direct-messages) |
| Slack documents automatic thread participation, manual follow/unfollow and the one-to-one DM exception. | Implement all three. A thread receipt and a main-timeline receipt have different coverage. [Thread notifications](https://slack.com/help/articles/115000769927-Use-threads-to-organize-discussions) · [Matrix read receipts](https://spec.matrix.org/latest/client-server-api/#receipts) |
| The desktop UI exposes page selection and expansion to all matching items, per-row actions, in-feed reply, and a separate window. | Implement the large-account operation and both window arrangements. Use the same data in both windows. [Slack Design](https://slack.design/articles/no-small-task-evolving-the-way-millions-catch-up-in-slack/) · [Keyboard commands](https://slack.com/help/articles/115003340723-Navigate-Slack-with-your-keyboard) · [Separate windows](https://slack.com/help/articles/4403608802963-Open-separate-windows-in-Slack) |
| In October 2026 Slack split saved references from to-dos with reminders. Some captures still use “Later”. | A saved reference can be retrieved. A due reminder creates Activity. Provide those actions and a way back to their records. The feature does not require another permanent rail tile. [To-dos and Saved](https://slack.com/help/articles/55757634348435-Later-is-now-To-dos) · [Reminders](https://slack.com/help/articles/208423427-Set-a-reminder) |

**Limits of an exact match.** Slack does not publish its grouping keys, cross-device merge protocol, ranking weights, retention guarantees for every plan, or every auto-read transition. The other chapters make these deterministic Fabric decisions. Matrix has no universal Slack Connect, canvas, workspace user group, app directory, or Slackbot endpoint. A Matrix invitation, a trusted bridge's addressed notification or a supported group mention can supply the equivalent event. An unknown sender or a matching string in a message cannot. Providers and capability conditions are specified in the inbox rules. No Slack service or credential is needed.

## Changes to existing Fabric decisions

The request supersedes the highlight-only restriction of owner decision 16 answer 17 for this destination, and the corresponding Activity exclusions in [DESIGN.md](../DESIGN.md) §§1.4 and 3.5.6. Replace the old Mentions tile with the bell. Retire the standalone Mentions screen, its View menu item, the Dock’s Mentions block and its factory shortcut Control-Command-9. Both Slack Activity shortcuts open Activity. Restore an old Mentions route or an explicitly assigned shortcut into Activity with its Mentions filter selected. [Entry points and migration](interface.md#1-enter-leave-and-keep-a-place)

The Home Unread filter, View → All Unreads, unread mentions jump, room badges, Dock badge policy, desktop notification delivery, search and Settings → Agents → Activity retain their own meanings. The per-conversation “Activity” sheet controls timeline service lines and has its own settings key.

During implementation, reconcile the specific lines in [the surface map](../surface-map.md), [owner decisions](../owner-decisions.md), [shortcuts](../SHORTCUTS.md), [the component catalogue](../COMPONENTS.md), the design exclusions and their acceptance checks. The new exceptions belong to the Activity feature and its actual entry points. An audit should still catch an unrelated screen exposing an unsupported action.

## First release acceptance story

Use one account, a second account with a room of the same name, and two windows. In the first account receive 400 ordinary posts in a default room, one personal mention, one DM, one followed-thread reply and one reaction to your message. The bell reads **3**. All shows four rows in this fixture. Read the mention in Home and the bell becomes **2**. Open Activity and reply to the DM. The thread reply is now the only numbered item. Clear it. The bell has no number, the reaction is still available, and Cleared contains the thread notification. The second account's bell and the 400 ordinary posts are unaffected. Restart Fabric and repeat the inspection while offline.
