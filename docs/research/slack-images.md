# Images in Slack messages: size, loading, groups, collapse and animation

Marks as in `search-slack.md`: **documented** when Slack says it (help centre, developer documentation, a capture from
Slack's own pages); **inferred** when it comes from a third party's test or capture, or from my measurement or reading.
Measurements from captures are in points at 1x and are rounded; a 2x capture's pixels were halved.

Sources cited by short name:

| Short name | What it is | Link |
|---|---|---|
| Help: Add files | Slack Help Centre, "Add files to Slack" | https://slack.com/help/articles/201330736-Add-files-to-Slack |
| Help: Animations | Slack Help Centre, "Manage animated images and emoji" | https://slack.com/intl/en-ca/help/articles/228023907-Manage-animated-images-and-emoji |
| API: File object | Slack developer docs, the file object | https://docs.slack.dev/reference/objects/file-object |
| Test: compress | slack.green, uploads compared byte for byte, 2026-10-09 | https://slack.green/en/blog/does-slack-compress-images |
| Test: not showing | slack.green, image display settings tested, 2026-10-10 | https://slack.green/en/blog/slack-images-not-showing |
| Test: GIF | slack.green, animation setting and GIF loops tested, 2026-10-04 | https://slack.green/en/blog/slack-gif-not-playing |

## 1. How big Slack draws an image

- **Uploaded images are drawn from a thumbnail whose longest side is at most 360.** Slack makes a ladder of thumbnails
  for every upload: `thumb_64`, `thumb_80`, `thumb_160`, `thumb_360` ("its longest size no bigger than 360 pixels
  (although it may be smaller depending on the source size)"), and, depending on the original's size, `thumb_480`,
  `thumb_720`, `thumb_800`, `thumb_960`, `thumb_1024`, each with its `_w` and `_h` (**documented**, API: File object).
  In the channel a 6000 × 4000 PNG was drawn 352 px wide from the 1024 px preview (**inferred**, Test: compress), which
  is a 360-point box drawn sharp on a 2x screen.
- **Measured from captures:** a 3:2 image 352 × 234 pt (`rich-content/041`, **inferred**, third-party 2026 capture); the
  same capture's 16:9 video poster 417 × 235 pt; a linked image in a frame "at max ~360pt wide" (`rich-content/029`,
  **inferred**); a Block Kit image about 256 pt square (`rich-content/048`, **documented**, Slack's developer docs). A
  linked 11 MB square image was drawn about 400 × 400 pt (`rich-content/044`, **inferred**), and one of Slack's own
  marketing renders shows a wide image 456 × 141 pt (`rich-content/035`, **documented** but stylised). So the rule for
  uploads is **fit inside a 360 × 360 pt box, keeping the aspect ratio** (**inferred** from the thumbnail rule and the
  352 × 234 measurement); linked images and app blocks follow looser, larger boxes.
- **Very wide:** fitted to the box's width, so a 10:1 banner is 360 × 36 pt (**inferred** from the rule; no capture).
- **Very tall:** fitted to the box's height, so a 1:3 screenshot is 120 × 360 pt (**inferred**; no capture).
- **Very small:** never enlarged. The documented example's `thumb_360_w` and `_h` equal the original's 176 × 226
  (**documented**, API: File object: "may be smaller depending on the source size"); a small image is drawn at its own
  size (**inferred**).
- **Limits on a preview at all:** "the preview will only display inline if it's smaller than 25,000 pixels on the
  longest side" and "less than 45 million pixels total"; Microsoft Office files over 50 MB show no preview
  (**documented**, Help: Add files).
- **The frame:** corners radius 8, a 1 pt border at about 10% black, no background (`rich-content/041`,
  `messages/038`, **inferred**); an "ALT" badge at the bottom left inviting alt text (`rich-content/042`, **inferred**);
  on hover a white action pill inside the image's top right with download, forward and more, 28 pt buttons
  (`rich-content/043`, **inferred**).
- **In the thread pane and a narrow window:** not seen. No public capture shows an image in Slack's thread pane, and no
  source states the rule. A 360 pt box fits Slack's thread pane at its usual widths, which is likely why nobody shows
  the case; for a pane narrower than the box plus the message's insets, the only sound rule is to scale the image down
  to the width available, keeping the aspect ratio, never clipping it (**inferred**; this is the rule Fabric needs for
  its narrow thread card whatever Slack does).

## 2. Before the image arrives, and while it loads

- **The size is known before any pixel.** The message's file object carries `original_w`, `original_h` and each
  thumbnail's `_w` and `_h` (**documented**, API: File object). A client can therefore lay out the image's box at its
  final size before downloading anything, so the row never changes height when the image arrives (**inferred**: that
  Slack does so is not stated; no capture shows a row growing).
- **Something shows at once.** The file object carries `thumb_tiny`, a "Tiny inline thumbnail (base64-encoded)"
  (**documented**, API: File object): a few hundred bytes inside the message itself, which a client can draw blurred in
  the box with no request while the real thumbnail loads (**inferred**: what Slack draws while loading is not
  documented and not captured).
- **Then a small file, not the original.** Inline, Slack loads a preview sized for the box (the 1024 px preview, 126 KB
  for a 12 MP JPEG), and only the viewer loads the original (the 720 px preview first, then the original)
  (**inferred**, Test: compress). A 47 MB PNG is therefore never downloaded to show it in the channel.
- **Failure:** no public source shows what Slack draws when an image cannot be loaded. Slack's troubleshooting advice
  ("Clear Cache and Restart", a firewall blocking the image host) implies the box stays empty or broken
  (**inferred**, Test: GIF). For a linked image that cannot be fetched, the link stays a plain blue link and no image is
  drawn (**inferred**, Test: not showing).

## 3. Several images in one message

- **Up to ten files per message:** "Drag and drop up to 10 files into the Slack message field", reorderable before
  sending (**documented**, Help: Add files).
- **The group's header row:** "2 attachments" in 13 pt grey with a caret that collapses the group, a 1 pt divider, then
  a cloud-download glyph and "Download all" (`rich-content/046`, **inferred**, third-party 2026 capture).
- **The tiles:** equal squares about 240 × 240 pt, 8 pt apart, each a white tile with a 1 pt light border and radius 8,
  the image fitted inside the square without cropping (`rich-content/046`, **inferred**). Two images sit side by side;
  how the tiles wrap for three to ten, and whether Slack ever shows "+N", is **not seen** in any public capture or
  source.
- **A click on one** opens Slack's viewer on that image, with the message's other files reachable from it
  (**inferred**; the viewer itself is the other helper's).

## 4. The caret, "too large", and the size above which Slack does not expand

- **The caret:** above every file, its name in 13 pt grey (`#616061`) and a 10 pt caret, pointing down while shown and
  right while collapsed (`rich-content/041`, `rich-content/045`, **inferred**). One click collapses that file to the
  name and caret alone; the choice is the person's own and survives a reload; its label for assistive tools is "Toggle
  attachment" (**inferred**, Test: not showing). Slack's help says "you can hide any image by clicking the arrow icon
  next to the image name" (**documented**, Help: Animations). For a picker GIF the label is "GIF ▾" instead of a file
  name (`rich-content/047`, **inferred**).
- **Channel-wide:** `/collapse` ("I've collapsed all files in this channel for you.") and `/expand` collapse and expand
  every uploaded file in the channel for that person only; link previews stay open (**inferred**, Test: not showing).
- **The preferences** (Preferences > Messages & media > Inline media & links): "Show images and files uploaded to
  Slack", "Show images and files from linked websites", "Even if they're larger than 20MB" (under the second), "Show
  text previews of linked websites"; a change applies at once (**inferred**, Test: not showing; older guides gave the
  limit as 2 MB).
- **Too large:** a linked image over the limit is not expanded; in its place one 13 pt grey line: "(Not automatically
  expanded because 21 MB is too large. You can expand it anyway or open it in a new window.) ▸", with "expand it anyway"
  and "open it in a new window" as links (`rich-content/044`, **inferred**, third-party 2026 capture). So the size above
  which Slack does not expand an image by itself is **20 MB, for images from linked websites**; uploads are always
  previewed from their thumbnails within the pixel limits of section 1.

## 5. Animated images

- **They play by themselves by default.** The setting is Preferences > Accessibility > "Other display options" >
  "Automatically play animations in Slack" (**documented**, Help: Animations); a third party's test in October 2026 saw
  it named "Allow animations", one box for GIFs, animated custom emoji and huddle effects (**inferred**, Test: GIF).
- **With it off:** each GIF shows its first frame with a black play button in its centre; a click plays that one GIF in
  place, the others stay still (**inferred**, Test: GIF; `rich-content/046`). Slack serves a still PNG of the first frame
  for this (`_deanimate.png`), and the file object has a `deanimate` field (**documented**, API: File object).
- **Animated thumbnails:** for a GIF larger than 360 px Slack also makes an animated 360 thumbnail, `thumb_360_gif`
  (**documented**, API: File object); inline GIFs load as `_360.gif` (**inferred**, Test: GIF).
- **Loops:** a GIF loops as its file says: one with a loop block kept counting after ten seconds, one without stopped
  on its last frame (**inferred**, Test: GIF).
- Profile photos never animate (**inferred**, Test: GIF).

## The five findings that change what Fabric builds

1. **Draw inline images from a small image sized for the box, never from the original.** Slack draws uploads from a
   thumbnail of at most 360 on the longest side (a 1024 px preview on a 2x screen: 126 KB for a 12 MP JPEG, 1.7 MB for
   a HEIC's PNG preview) and loads the original only in the viewer, so a 47 MB PNG is never fetched for the channel. In Matrix that is the event's `info.thumbnail_url` or
   `info.thumbnail_file` (the sender's thumbnail, the only one in an encrypted room) or, in an unencrypted room, the
   server's thumbnail endpoint at the drawn size. A slow or empty image is most often the original being fetched for a
   360-point box.
2. **Lay the box out at its final size before any pixel, and fill it at once.** Slack's message carries the dimensions
   and a tiny base64 preview. Matrix's `info.w` and `info.h` give the size; a blurhash in the event, where the sender
   put one, gives the instant fill; otherwise a flat placeholder of the box's size. The row's height must not change
   when the image arrives.
3. **Fit inside a 360 × 360 pt box, keep the aspect ratio, never enlarge, and never wider than the space the message
   has.** In a thread card narrower than 360 pt plus the message's insets, the image scales down to the width
   available; it is never clipped. That is the owner's third report.
4. **Give every image a collapse caret and a size limit for linked images.** The file name and a caret above each image
   (one click collapses it to the name, remembered per person), a group header "N attachments ▾ · Download all" over
   several images in 240 pt square tiles, and for images Fabric would have to fetch from elsewhere (link previews) a
   size above which it shows Slack's "Not automatically expanded because … is too large" line instead of fetching.
5. **Animated images play by themselves unless a setting says not to,** with a first-frame still and a play button
   when it is off; Fabric's setting should also follow the system's Reduce Motion, since Slack's own setting lives in
   its Accessibility preferences.

## Not found

- How Slack's tiles wrap for three to ten images, and whether it shows "+N".
- What Slack draws while an image loads and when one fails.
- Any capture of an image in Slack's thread pane or in a window narrower than the image.
- Whether the 360 box is points or pixels on a 1x screen (every measurement here is from 2x captures halved).
