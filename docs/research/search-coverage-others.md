# How Signal, WhatsApp and iMessage tell a person what a new device does not hold

Written 2026-11-16 for the search effort (part A, for part D's coverage note). The question: when encrypted history
is not yet, or never, on a new device, how do these three products tell the person, in their own words, where do they
show it, and what do they offer to do about it? Fabric's coverage note (search spec C4 to C6, DESIGN.md 3.6.8.3) faces
the same problem.

## Sources and marks

- **documented**: the product's own words, from its help pages, its blog, or the interface text it ships:
  - Signal Desktop's English interface file, `_locales/en/messages.json` on the `main` branch of
    https://github.com/signalapp/Signal-Desktop, downloaded 2026-11-16;
  - Apple's interface text as macOS 27.2 (build 26B123) ships it on this Mac, read from the system's string tables
    (`IMCoreLocalizable`, `ChatKit`, `iCloudMessagesSettings`);
  - WhatsApp for Mac 26.45.13's English string table, read from the installed app's bundle. Only the app's own
    shipped text was read: no WhatsApp data, account or window, and the app was not opened.
- **inferred**: a third party's report, or where in the window a string appears when no first-party source says so.

A shipped string proves the words exist, not when they show. Where the moment is not documented, it says so.

## Signal Desktop

**The choice at linking.** The phone's "Finish Linking" screen offers "Transfer Message History" or "Don't
Transfer". Transfer brings all text history and the last 45 days of media, because "The Signal servers automatically
delete encrypted attachments 45 days after they are uploaded" (documented, https://signal.org/blog/a-synchronized-start-for-linked-devices/,
2025-01-27). Paid backups lift the media limit: "If you have paid Signal Secure Backups, all of your media will be
transferred. Otherwise, your last 45 days of media will be included." (documented, `MaybeTransferModal__media`).

**While it runs** (documented strings): "Syncing messages", with "Messages and chat info are protected by end-to-end
encryption, including the sync process."; then "Syncing media", "Syncing paused", "Cancel syncing". Cancelling media:
"Your media has not completed syncing. If you choose to cancel, you can sync again by re-linking this device." A failed
transfer: "Error transferring your messages" and "Your messages could not be transferred. Check your internet
connection and try again."

**Without the transfer:** "Syncing contacts and groups" with "Note: Your chat history will not be synced to this
device" (documented strings; that this is the screen shown after "Don't Transfer" is inferred).

**Media it does not hold** (documented strings): "File not available", "This media is not available", "Voice message
not available", "Sticker not available", "This message is incomplete". Since 2026 Desktop can ask the phone for a
missing file, and when the phone has lost it too: "Can’t download media" and "This media is no longer available on
your phone and can’t be downloaded." An earlier wording, quoted by a user in 2025: "This file was not transferred from
your phone when this device was linked. Media and files older than 45 days at the time of device linking cannot be
synced." (inferred, https://github.com/signalapp/Signal-Desktop/issues/7253; not in today's file).

**In search:** nothing about missing history. An empty search reads "No results for "{searchTerm}"", in one chat 'No
results for "{searchTerm}" in {conversationName}' (documented strings).

**What it offers:** only re-linking, which replaces what Desktop holds: "Transfer your phone’s message history to this
desktop?", "When you re-link this desktop, you can transfer your phone’s message history to this device.", "This will
replace the message history on this desktop.", "You’ll need to relink by scanning a QR code." (documented strings).

## WhatsApp (Mac app, linked device)

**What is synced:** "your primary phone sends an end-to-end encrypted copy of your most recent message history to your
newly linked device"; "Not all messages and chats are synced to linked devices from your phone."; "WhatsApp Desktop
syncs more message history than WhatsApp Web."; "It can take a few minutes for your message history to appear on
linked devices" (documented, https://faq.whatsapp.com/653480766448040). WhatsApp gives no number of days or messages.

**While it runs** (documented strings, 26.45.13): "Downloading recent messages...", "Recent messages are syncing while
WhatsApp is open on both devices.", "Finished syncing recent messages.", "Recent messages synced.", "Recent messages
couldn't finish syncing.", "Couldn't finish syncing.", "Check your internet connection, or open WhatsApp on your phone
to sync. Then try again on this device." For one kind of chat: "History may be incomplete because messages sent while
restricted chat was on are not synced to this device."

**Older messages:** the help page's sentence is the whole answer: "To see or search your full history, check your
phone." (documented). On WhatsApp Web a chat shows "Use WhatsApp on your phone to see older messages" at its top
(inferred: a third-party client's issue, https://github.com/gabrielhhaber/WinZapp_Python/issues/580; TechRadar's
report of the same; the Mac app's English table does not hold this sentence). The Mac app has "Load more messages".

**In search:** an empty search reads "No search results for" and the query (documented string); nothing about history
the device lacks.

**What it offers:** nothing that fetches older history; the person is sent to the phone.

## iMessage (Messages on macOS 27.2, Messages in iCloud)

**While it downloads** (documented strings): "Preparing to Sync Messages with iCloud…", "Downloading Messages from
iCloud…", "Downloading Chats from iCloud…", "Downloading Attachments from iCloud…", "Finishing Sync with iCloud…",
"Syncing with iCloud", "Syncing with iCloud Paused", "Plug in your device and connect to Wi-Fi", "iCloud storage is
full.", "Device storage is full.", "An error occurred." with "Learn More…", "Manage Storage…", "Repair Account". The
download line sits at the bottom of the conversation list, with a progress bar, until it is done (inferred: Apple
Community and MacRumors reports, e.g. https://discussions.apple.com/thread/8411832; macReports).

**In Settings** (documented strings): "Sync Now"; "Synced just now"; "Synced %@, %@"; "Last synced %@, %@."; "Syncing %@
messages"; "Not synced"; "Not syncing"; "Sync failed"; "Syncing paused"; "Download Attachments", "Download All", "All
Downloaded", "Waiting to download attachments…". Apple's guide: "if you want to make sure you're seeing the most
up-to-date messages on your Mac—for example, if you just switched to a new Mac—you can click Sync Now" (documented,
https://support.apple.com/guide/messages/icht39422/mac).

**In search, while it indexes** (documented strings, ChatKit): an empty search reads "No Results" with "More results will
be shown once Messages finishes indexing."; the suggestions read "No Suggestions" with "More suggestions will be shown
once Messages finishes indexing."; a conversation's details read "Shared links, photos, and more will be shown once
Messages finishes indexing."; each kind has its own ("More photos will be shown once Messages finishes indexing.", the
same for links, locations, pins, attachments). The same table holds lines that look internal ("Missing something? File
a radar.", "%@ messages to index. Index version %@.", "Indexing is throttled until %@."): they are Apple's internal-build
diagnostics (inferred from "radar" and "INTERNAL" in their keys) and not what a customer sees.

**What it offers:** Sync Now and Download Attachments; nothing that says which conversations or dates are missing.

## Side by side

| | Signal Desktop | WhatsApp (Mac) | iMessage (Mac) |
|---|---|---|---|
| Old text history on a new device | all of it, if chosen at linking | "recent" only, amount unstated | all of it, downloaded from iCloud |
| Says while it arrives | "Syncing messages", "Syncing media" | "Downloading recent messages...", "Recent messages synced." | "Downloading Messages from iCloud…" under the conversation list |
| Says in search | nothing about it | nothing about it | "No Results" + "More results will be shown once Messages finishes indexing." |
| Says which chats or dates are missing | no | no | no |
| Says why something is missing | per file: "File not available", "no longer available on your phone" | per chat type: "History may be incomplete because …" | storage or network: "iCloud storage is full.", "Plug in your device and connect to Wi-Fi" |
| Offers | re-link and transfer again (replaces Desktop's history) | "check your phone" | Sync Now, Download Attachments |

## What part D's coverage note can take from this

1. **None of the three says, in search, which conversations or back to which date it searched.** Apple comes closest,
   and only while indexing, and only when nothing was found. Fabric's C4 to C6 (the date, the conversations, "Show
   Conversations") go further than any of them; nothing here argues for saying less.
2. **Apple's form is the one to follow for an empty result while history is still arriving:** a plain title and a
   sentence that says more will come and when, in the future tense. Fabric today shows "Nothing turned up" under the
   coverage note (C5). A sentence in Apple's form would read better where the note says history is still downloading:
   "Nothing turned up yet. More results will appear as older messages finish downloading." This is a change of words
   for the lead to decide, not made here; it would replace the empty state's title and sentence only while the note
   holds the downloading state.
3. **Progress belongs where the person looks while it runs, not only in search.** Apple and WhatsApp both show the
   download in the main window (the conversation list's foot, a sync line), and Apple adds a settings row with "Last
   synced". Part D's design should say where Fabric shows history download outside search; DESIGN 3.6 covers only the
   search side.
4. **Say why, in the person's terms, per cause.** Signal names the cause per file ("not available", "no longer
   available on your phone"), Apple per condition ("iCloud storage is full.", "Plug in your device and connect to
   Wi-Fi"). Fabric's note already separates "still downloading", "can't be read yet" and "can't be decrypted"; part D
   should keep a cause for each conversation in "Show Conversations", and add the conditions that pause a download
   (offline, the server refusing, the disk full), each with its own words.
5. **Offer the one action that helps.** Apple offers Sync Now, Signal re-linking, WhatsApp only "check your phone".
   Fabric's equivalent is fetching older history and asking for missing keys; part D decides whether "Show
   Conversations" offers "Download Older Messages" for a conversation, bounded by the rule that a request is retried
   at a bounded pace and never floods.
6. **Do not copy WhatsApp's silence on amounts** ("recent", with no number) or Signal's silence in search: both leave a
   person trusting "No results" when the device simply does not hold the message, the failure the spec's C5 forbids.

## Not found

- The exact screen Signal Desktop shows after "Don't Transfer" today, and WhatsApp's in-chat wording on the Mac app
  for older messages (its English table holds "Load more messages" but not Web's banner).
- Where Apple shows "Downloading Messages from iCloud…" on macOS 27 (the string is shipped; its place comes from older
  user reports).
