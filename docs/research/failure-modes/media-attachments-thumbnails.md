# Failure modes: media, attachments and thumbnails

Scope: sending and receiving images, video, audio/voice, files, stickers and
avatars; thumbnails (server and client generated); encrypted attachments;
authenticated media (spec v1.11); URL previews; media galleries; media
caching and retry. Memory effects of media are summarised here and detailed
in memory-and-resource-usage.md (MEM-02, MEM-05).

## Overview

The digest matched 3,200 complaint items.

| Repo | Items | Repo | Items |
|---|---|---|---|
| element-web | 1214 | element-call | 75 |
| element-ios | 360 | matrix-js-sdk | 56 |
| element-android | 326 | element-desktop | 49 |
| element-x-android | 203 | hydrogen-web | 39 |
| element-x-ios | 178 | element-meta | 32 |
| synapse | 152 | sygnal | 12 |
| matrix-react-sdk | 145 | MAS 8, sydent 5, sliding-sync 1 | |
| riot-android | 129 | | |
| matrix-ios-sdk | 115 | | |
| matrix-rust-sdk | 101 | | |

By year: 2015=34, 2016=212, 2017=237, 2018=191, 2019=230, 2020=352,
2021=411, 2022=327, 2023=375, 2024=278, 2025=292, 2026=261.

(The digest pattern also matches VoIP "video calls" failures; those belong
to voip-calls and were excluded.)

How it evolved:

- 2016-2018: uploads failed silently or with stuck progress bars
  (element-web#232, #1663, #3044), images in E2E rooms were thumbnailed by
  the client with poor quality (#2769), the Files panel didn't show
  encrypted files (#4959), large videos were sent as plain files (#6426), and
  slow uploads turned images into files with no preview (#7069).
- 2019-2022: metadata problems became visible as more clients and bridges
  sent media: non-integer dimensions (element-web#9690, element-android#363),
  zero or missing dimensions (element-android#1628), EXIF orientation
  (#18616); timeline layout jumped when images loaded (#9016, #6742); Element
  Android OOMed encrypting a 20 MB video (element-android#1862).
- 2023-2026: Element X rebuilt uploads and local echo (element-x-ios#1283,
  #1288, #954) and hit the same issues (uploads hanging indefinitely,
  element-x-android#4685; OOM on 134 MB, #5256; malformed image crashes,
  #6163). The authenticated-media migration (2024) broke media wherever a
  code path still built legacy URLs (element-web#28011, #29014,
  element-desktop#1911). Voice messages became the top memory problem
  (element-web#26239).

Recurring themes: event content is trusted (crashes, wrong layout); media
operations are not part of the durable send queue (lost uploads, no retry,
no cancel); there is no single media client (auth migration breakage, error
misclassification); and media work scales with loaded rather than visible
items.

---

## MEDIA-01. Untrusted media metadata crashes clients or breaks layout

- **Severity / frequency:** critical, recurrent (2017-2026). **ARCHITECTURAL**
  (typed decoding and layout contract).
- **Symptom:** Element iOS crash-loops on launch because an `m.file` has
  `size` as a string; Element X Android crashes opening a room with an
  `m.image` whose width is 100,000; Element Android crashes on an image with
  no height; images do not render because a client sent `w: 0, h: 0`; Synapse
  rejects thumbnail requests with non-integer width; portrait photos shown
  with swapped dimensions; images, blurhash placeholders and replies change
  size after loading, causing scroll jumps and, in Element X, an infinite
  scroll-jump loop.
- **Root causes:** media `info` is decoded as trusted (`size` as Int,
  `w`/`h` as Int, non-null), and computed values are passed straight to
  layout and to the thumbnail API (`width=1066.666`); senders produce
  inconsistent metadata (floats, zeros, EXIF-rotated images with unrotated
  dimensions, thumbnails whose aspect ratio contradicts the image); views do
  not reserve space from metadata before loading or do not reconcile when
  the decoded image disagrees.
- **Affected:** Element iOS 2023, Element X Android 2023-2026, Element
  Android 2019-2023, Element Web 2017-2025, bridges (mautrix) as senders.
- **Evidence:**
  - https://github.com/element-hq/element-ios/issues/7406 (crash loop: attachment size encoded as string)
  - https://github.com/element-hq/element-x-android/issues/6163 (crash opening room with malformed image, width 100000)
  - https://github.com/element-hq/element-android/issues/8609 (crash: image without height information)
  - https://github.com/element-hq/element-android/issues/363 (m.image h/w sent as float, breaks bridges)
  - https://github.com/element-hq/element-android/issues/1628 (w/h 0 for thumbnails; image invisible on iOS)
  - https://github.com/element-hq/element-web/issues/9690 (thumbnail called with non-integer width; 400)
  - https://github.com/element-hq/element-web/issues/4423 (2017: m.video properties not validated)
  - https://github.com/element-hq/element-web/issues/18616 (EXIF-rotated images with swapped w/h)
  - https://github.com/element-hq/element-x-android/issues/6415 (2026: wrong metadata on uploaded portrait photo)
  - https://github.com/element-hq/element-web/issues/25082 (images no longer reserve space; timeline jumps)
  - https://github.com/element-hq/element-web/issues/6742 (e2e image placeholder wrong size, scroll jumps)
  - https://github.com/element-hq/element-x-ios/issues/3786 (infinite scroll-jump loop with images in scrollback)
- **Why architectural:** decoding policy (total, typed, with defaults) and
  the layout contract (reserve then reconcile with anchor preservation) shape
  the event model and the timeline renderer.
- **Fabric invariant:** media content decodes into validated value types:
  dimensions are optional positive integers clamped to a sane range (e.g.
  1..32,768), sizes accept integer only and otherwise become unknown, numbers
  in requests are always integers. Layout reserves space from clamped,
  orientation-normalised metadata (or a default aspect) and, when the decoded
  image differs, updates the row height while preserving the scroll anchor.
  Fabric's own uploads write integer dimensions after EXIF orientation is
  applied, for both image and thumbnail.
- **Regression test:** nio sends a corpus of `m.image`, `m.video`, `m.file`,
  `m.audio` events with: `size: "123"`, `w: 100000`, `w: -5`, `w: 1.5`,
  missing `h`, `w: 0`, swapped EXIF, thumbnail info contradicting the image,
  mimetype lies. Fabric opens the room and scrolls: no crash, each row
  renders a placeholder or the image, all thumbnail requests carry integer
  sizes, and the scroll anchor does not move while images load.

## MEDIA-02. Uploads outside the durable send queue: lost, stuck, uncancellable, timed out by duration

- **Severity / frequency:** critical, chronic (2015-2026). **ARCHITECTURAL**
  (media sends must be queue entries with stages).
- **Symptom:** uploads "fail and timeout and disappear entirely silently";
  progress bar stuck at 100% after a 413; uploads give up after ~30 s on bad
  connectivity and delete themselves so there is no retry (and a duplicate
  may already have been sent); a full-screen modal blocks on bad
  connectivity and the thumbnail pops up minutes later in another room;
  Element X has no way to cancel, blocks the UI for the upload, "sending
  image hangs indefinitely" and after cancel the send button stops working;
  >100 MB uploads sit "unsent" with no error, possibly looping on roaming
  data; slow uploads turn images into files; uploads fail with "Request must
  specify a Content-Length".
- **Root causes:** uploads handled by UI-owned code rather than the
  persistent outbox; timeouts on total duration rather than inactivity
  (element-web#11975); no server limit check before upload
  (element-x-ios#4034); thumbnail/metadata generation failing on slow paths
  so the event falls back to `m.file` (element-web#7069); streaming
  uploads sent chunked without length, which servers reject
  (element-x-android#869, element-android#9158 in 2026); cancellation not
  wired through stages (element-x-ios#954).
- **Affected:** Riot/Element Web 2015-2025, Element Android 2021-2026,
  Element X 2023-2025.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/232 (2015: failed uploads disappear silently)
  - https://github.com/element-hq/element-web/issues/1663 (progress bar stuck at 100% on 413)
  - https://github.com/element-hq/element-web/issues/11975 (uploads time out on duration, not inactivity)
  - https://github.com/element-hq/element-web/issues/21343 (gives up after ~30 s, no retry, possible duplicate)
  - https://github.com/element-hq/element-web/issues/22998 (blocking modal on bad network; upload pops up later)
  - https://github.com/element-hq/element-web/issues/7069 (slow uploads sent as files without thumbnail)
  - https://github.com/element-hq/element-web/issues/12847 (corrupted file leaves upload stuck forever)
  - https://github.com/element-hq/element-x-ios/issues/954 (no way to cancel an image upload)
  - https://github.com/element-hq/element-x-ios/issues/1283 (UI locked during upload)
  - https://github.com/element-hq/element-x-android/issues/4685 (sending image hangs indefinitely)
  - https://github.com/element-hq/element-x-ios/issues/4034 (no error for media over the size limit)
  - https://github.com/element-hq/element-x-android/issues/869 (Content-Length required; upload fails)
  - https://github.com/element-hq/element-android/issues/9158 (2026: same Content-Length failure)
  - https://github.com/element-hq/element-web/issues/6426 (videos >25 MB sent as m.file)
- **Fabric invariant:** sending media is an outbox entry persisted before
  any work starts, with explicit stages: prepare (read, orientation fix,
  thumbnail, blurhash, encrypt into a temporary file), upload (known
  Content-Length, progress, inactivity timeout, resumable retry with backoff),
  send event. The entry survives restarts and lock handovers, can be
  cancelled at every stage (cancellation removes the local echo and aborts
  the transfer), and is ordered with the room's other queued messages. The
  server's `m.upload.size` limit is checked before upload. A failure to
  generate a thumbnail never downgrades the message type.
- **Regression test:** proxy throttles to 20 KB/s with 5% packet drops;
  upload a 50 MB encrypted video; `kill -9` Fabric at 30%: after restart the
  upload resumes or restarts and the event is sent exactly once (nio verifies
  one event). Cancel a second upload mid-way: no event is sent, the outbox is
  empty, and the composer sends text normally. Configure tuwunel's max size
  to 10 MB and upload 20 MB: immediate, visible error, no network transfer.

## MEDIA-03. Media fetches without a state machine: blank forever after one failure, or retry storms; no cancel; errors misclassified

- **Severity / frequency:** major, recurrent (2016-2025). **ARCHITECTURAL**
  (media pipeline).
- **Symptom:** an avatar stays blank forever after one failed load, even
  after clearing caches; images overnight never load after waking until the
  room is reopened; a missing thumbnail is requested every 2 s; large
  downloads are aborted at 30 s; slow profile pictures block with no cancel;
  network and HTTP errors are shown as "Error decrypting video/attachment";
  M_TOO_LARGE thumbnails show an empty frame.
- **Root causes:** failure states cached permanently or never cached; no
  re-arming on network restoration or wake; fixed total timeouts on
  downloads; errors from the transport and the decryption layer collapsed
  into one message.
- **Evidence:**
  - https://github.com/element-hq/riot-android/issues/2479 (avatar stays blank forever after one failure)
  - https://github.com/element-hq/element-web/issues/18252 (images never load after waking laptop)
  - https://github.com/element-hq/element-android/issues/4702 (missing thumbnail requested every 2 s)
  - https://github.com/element-hq/element-x-android/issues/3613 (30 s timeout kills large downloads)
  - https://github.com/element-hq/element-x-ios/issues/3149 (no way to cancel slow profile picture load)
  - https://github.com/element-hq/element-web/issues/28060 (network errors reported as decryption errors)
  - https://github.com/element-hq/element-web/issues/28016 (download failure reported as decryption failure)
  - https://github.com/element-hq/element-web/issues/13790 (M_TOO_LARGE thumbnail shows empty frame)
  - https://github.com/element-hq/element-web/issues/29516 (404s reported as "Error decrypting attachment")
- **Fabric invariant:** each media resource has one fetch state machine
  (idle → fetching → decrypting → decoded | failed(kind, retryAt)) shared by
  all views: in-flight requests are deduplicated, cancelled when no view
  wants them, retried with exponential backoff, re-armed on network-path
  change and system wake, and never retried more than a budget per hour.
  Error kinds (network, HTTP status, too large, hash mismatch, decrypt,
  unsupported format) are distinct and shown distinctly. Downloads use
  inactivity timeouts.
- **Regression test:** proxy returns 500 for one thumbnail: ≤ 5 requests per
  hour; proxy recovers and Fabric receives a wake notification: the image
  loads without reopening the room. Scroll a row off screen during a slow
  download: the request is cancelled (proxy sees reset). Serve a corrupted
  encrypted attachment: UI shows "file is corrupted (hash mismatch)", not a
  network error.

## MEDIA-04. Authenticated media migration broken by multiple URL-construction paths

- **Severity / frequency:** critical in 2024-2025, recurrent.
  **ARCHITECTURAL** (one media client).
- **Symptom:** on servers that enacted the unauthenticated-media freeze,
  Element Web, Desktop and some views showed no media: the timeline worked
  but Files-panel downloads 404ed; the desktop app used deprecated endpoints;
  service-worker interception failed in Firefox, private mode, containers,
  production builds; downloads failed silently when the service worker didn't
  start; desktop rewrote redirect targets; avatars failed when Origin stopped
  being sent; a URL helper dropped base paths.
- **Root causes:** media URLs were built in many places (timeline, file
  panel, download button, avatars, desktop protocol handler), each migrated
  separately; Element Web relied on a service worker to inject auth headers
  into `<img>` requests; server-side, Synapse workers didn't register the new
  endpoints (synapse#17473).
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/28011 (deprecated media endpoints used on frozen server)
  - https://github.com/element-hq/element-desktop/issues/1911 (Desktop uses deprecated media endpoints)
  - https://github.com/element-hq/element-web/issues/29014 (Files view downloads use legacy endpoint; 404)
  - https://github.com/element-hq/element-web/issues/28370 (service worker fails in Firefox; no media)
  - https://github.com/element-hq/element-web/issues/27759 (auth media service worker not running in production builds)
  - https://github.com/element-hq/element-web/issues/29865 (silent attachment failures when service worker fails)
  - https://github.com/element-hq/element-web/issues/28099 (most images don't load after auth media change)
  - https://github.com/element-hq/element-desktop/issues/1924 (media redirect target rewritten)
  - https://github.com/element-hq/element-desktop/issues/2084 (Origin no longer sent for media)
  - https://github.com/element-hq/synapse/issues/17473 (workers don't register authenticated endpoints)
  - https://github.com/matrix-org/matrix-js-sdk/issues/4658 (getHttpUriForMxc ignores base path)
- **Fabric invariant:** exactly one component converts an mxc URI into bytes
  (and a file URL for AppKit/Quick Look/drag-out). It chooses
  `/_matrix/client/v1/media/*` with the access token when the server
  advertises v1.11 or later, falls back to legacy endpoints only for servers
  that don't, follows redirects as plain HTTP, and never embeds tokens in
  URLs handed to other processes. No other code builds media URLs.
- **Regression test:** run tuwunel with unauthenticated media disabled;
  exercise every surface (timeline image, video, audio, file download, files
  gallery, avatars in room list/member list/notifications, Quick Look,
  drag-out, URL preview image): the proxy sees zero `/_matrix/media/v3/` and
  zero `/_matrix/media/r0/` requests, and all media load. A lint test greps
  the source for `_matrix/media` outside the media client.

## MEDIA-05. Encrypted media costs: full downloads to show thumbnails, auto-downloading large files, poor client thumbnails

- **Severity / frequency:** major, chronic (2016-2025). Local but shaped by
  the pipeline.
- **Symptom:** in encrypted rooms the full-size image downloads as soon as
  the message appears, though only the thumbnail is shown; ~1 GiB downloaded
  on every reload of a room with videos; client-generated thumbnails are
  ugly, blank, larger than the original, or random stripes when canvas
  access is fingerprint-protected; uploading pictures to encrypted rooms
  makes the browser unresponsive.
- **Root causes:** encrypted media can't be thumbnailed by the server, so
  clients either generate thumbnails on send (quality varies) or download
  the original on receive; no size threshold for auto-download; thumbnail
  generation through browser canvas.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/28311 (full-size image downloaded when thumbnail exists)
  - https://github.com/element-hq/element-web/issues/6710 (large media auto-downloaded in encrypted rooms; ~1 GiB per reload)
  - https://github.com/element-hq/element-web/issues/2769 (ugly client-side thumbnails for e2e images)
  - https://github.com/element-hq/element-web/issues/17906 (thumbnail larger than the original)
  - https://github.com/element-hq/element-web/issues/23936 (canvas-generated thumbnails are random data)
  - https://github.com/element-hq/element-web/issues/10914 (large images produce blank thumbnails)
  - https://github.com/element-hq/element-web/issues/4029 (2017: pictures in encrypted rooms make browser unresponsive)
- **Fabric invariant:** for encrypted images and videos, Fabric fetches
  `thumbnail_file` when present and the original only when the user opens it
  or the original is below a small threshold (e.g. 1 MB); no automatic
  download above a configurable size. Fabric's own thumbnails are generated
  with ImageIO at display size times 2 with high-quality resampling, encoded
  as JPEG/WebP, orientation applied, and skipped when not smaller than the
  original.
- **Regression test:** nio sends an encrypted 8 MB image with a 40 KB
  `thumbnail_file`; Fabric displays it: the proxy sees only the thumbnail
  download until the image is opened. Fabric sends a 4,000 x 3,000 photo:
  thumbnail is under 100 KB, oriented, and smaller than the original.

## MEDIA-06. Media send path decides encryption separately from the text path, sending plaintext into encrypted rooms

- **Severity / frequency:** critical (security), recurrent (2021-2024).
  **ARCHITECTURAL.**
- **Symptom:** an image sent to an encrypted room was not encrypted (red
  shield, "unencrypted"); iOS sometimes sent plaintext messages in encrypted
  rooms when room state was missing; images sent from the iOS share
  extension reused a Megolm message index ("duplicate message index, possible
  replay attack") and became undecryptable forever; the notification
  extension could encrypt events, risking key reuse.
- **Root causes:** the image send path read the room's encryption algorithm
  from the crypto store before it had been stored (text sends happened to
  store it earlier via `shareEncryptionKeys` on typing) (element-ios#5567);
  encryption status derived from possibly incomplete room state
  (element-ios#5184); multiple processes (app, share extension, NSE) using
  the same Megolm outbound session without coordination (element-ios#7499,
  #7751).
- **Evidence:**
  - https://github.com/element-hq/element-ios/issues/5564 (image sent to encrypted room not encrypted)
  - https://github.com/element-hq/element-ios/pull/5567 (fix: algorithm queried before stored on the image path)
  - https://github.com/element-hq/element-ios/issues/5184 (unencrypted messages in encrypted rooms when state missing)
  - https://github.com/element-hq/element-ios/issues/7499 (share extension: duplicate message index, permanent UTD)
  - https://github.com/element-hq/element-ios/issues/7751 (NSE can encrypt events causing key reuse)
- **Fabric invariant:** "room is encrypted" is a monotonic property of the
  room's state in the store (once an `m.room.encryption` event is seen it is
  never cleared); every send path (text, media, reaction, edit, redaction
  content, location) goes through one function that requires an encryption
  decision derived from that property; if room state is not yet known, the
  send waits rather than defaulting to plaintext. Only the process holding
  the sync/crypto lock encrypts; other processes enqueue.
- **Regression test:** race tests: (1) nio enables encryption in a room
  while Fabric is mid-way preparing an image send; (2) Fabric starts with an
  empty store, the user sends an image to a room before its state is loaded.
  The proxy asserts the server received only `m.room.encrypted` events in
  that room. (3) App and agent both attempt to send during a handover: no
  Megolm index is used twice (nio peers decrypt all).

## MEDIA-07. Voice messages and audio: eager decode per tile, wrong durations, playback and format gaps

- **Severity / frequency:** major, chronic (2017-2026). **ARCHITECTURAL** for
  the eager-decode part (see MEM-02), local for formats.
- **Symptom:** rooms with many voice messages freeze or crash the client; a
  release showed every voice message as 0:00; HEIC images, HEVC videos and
  some MP4s don't display or play ("No video with supported format and MIME
  type found"); videos won't embed; images over 5 MB don't display on
  Android; a PNG sent from Element X Android displays as GIF; a bridged
  custom emoji (`<img>` in HTML) renders blank; downloaded documents open as
  corrupted.
- **Root causes:** waveform computed per tile by decoding the whole audio
  (MEM-02); duration read from decoded media rather than event info; trusting
  mimetype instead of sniffing content; per-platform decoder support gaps;
  inline images in HTML not supported.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/26239 (too many voice messages freeze or crash)
  - https://github.com/element-hq/element-web/issues/30958 (voice message durations all shown as 0)
  - https://github.com/element-hq/element-web/issues/19531 (HEIC images not supported)
  - https://github.com/element-hq/element-web/issues/14330 (HEVC thumbnails and playback unreliable)
  - https://github.com/element-hq/element-web/issues/28354 (Firefox: "No video with supported format")
  - https://github.com/element-hq/element-x-android/issues/4857 (videos won't embed)
  - https://github.com/element-hq/element-android/issues/8655 (images >5 MB don't display)
  - https://github.com/element-hq/element-web/issues/26467 (PNG shows as GIF)
  - https://github.com/element-hq/element-x-android/issues/1874 (inline image custom emoji renders blank)
  - https://github.com/element-hq/element-web/issues/30436 (downloaded documents corrupted)
- **Fabric invariant:** audio duration and waveform come from event metadata
  when present, otherwise from a one-time, cached, streamed analysis capped
  in time and memory; formats are detected by content sniffing (ImageIO
  `CGImageSourceGetType`, AVFoundation asset type) with mimetype as a hint;
  everything ImageIO/AVFoundation can decode is displayed (HEIC, AVIF, WebP,
  HEVC); anything else falls back to a file row with Quick Look; downloads
  preserve bytes exactly (hash checked).
- **Regression test:** nio sends voice messages with and without waveform
  metadata, images in HEIC/WebP/AVIF/GIF/APNG/PNG-named-as-GIF, HEVC and H.264
  videos, a 12 MB PNG, and a `formatted_body` with an inline `mxc` image: each
  renders as expected; durations match; a downloaded .docx has the same
  SHA-256 as the source.

## MEDIA-08. URL previews: privacy leaks in encrypted rooms and timeline cost

- **Severity / frequency:** major, recurrent (2016-2026). Local, with a
  privacy invariant.
- **Symptom:** URL previews in E2E rooms send the URL to the homeserver
  (leaking content from an encrypted conversation); with previews enabled,
  room switches take 9-10 s and scrolling stutters; messages fail to render
  ("Can't load this message") when a preview is requested; previews flake.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/2084 (disable URL previews in E2E rooms by default)
  - https://github.com/element-hq/element-meta/issues/1138 (generate previews on the client, not the server)
  - https://github.com/element-hq/element-web/issues/32069 (room loading 9-10 s with link previews; scroll stutter)
  - https://github.com/element-hq/element-web/issues/22766 ("Can't load this message" when preview requested)
  - https://github.com/element-hq/element-web/issues/9880 (link previews unreliable)
  - https://github.com/element-hq/synapse/issues/17462 (server previews of YouTube stopped working)
- **Fabric invariant:** URL previews are off in encrypted rooms unless the
  user opts in per room; preview fetches are asynchronous, bounded in
  concurrency, cached, cancelled offscreen, and never block or reflow the
  message they belong to (fixed-size preview area or appended without moving
  the anchor); a failed preview never affects message rendering.
- **Regression test:** in an encrypted room with previews off, send links:
  the proxy sees zero `preview_url` requests. In an unencrypted room with 50
  links, open the room: first frame is not delayed by previews; a preview
  endpoint returning 500 leaves messages rendered.

## MEDIA-09. Media galleries and file lists incomplete, stale or inconsistent with the timeline (especially E2EE)

- **Severity / frequency:** major, chronic (2017-2024).
  **ARCHITECTURAL** (gallery as a query over the store).
- **Symptom:** the Files view in encrypted rooms shows no files or only
  already-loaded ones; it stops paginating; entries missing with gaps; removed
  images remain in Files; using the media gallery first leaves a gap in the
  room timeline.
- **Root causes:** the server can't filter encrypted events by type, so the
  gallery reused the main timeline's partial pagination or a separate,
  inconsistent timeline; redactions not propagated to secondary views.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/4959 (Files view in e2e rooms shows no files)
  - https://github.com/element-hq/element-web/issues/12490 (file panel missing entries, chronic)
  - https://github.com/element-hq/element-web/issues/18415 (FilePanel no longer paginates in E2EE rooms)
  - https://github.com/element-hq/element-web/issues/32333 (removed images remain accessible in Files)
  - https://github.com/element-hq/element-x-android/issues/4082 (gallery use creates a timeline gap)
- **Fabric invariant:** the media gallery is a query over the local event
  store (decrypted events indexed by msgtype), extended by back-pagination
  through the same timeline gap machinery as the room; redactions and
  deletions update the gallery and evict cached media in the same
  transaction.
- **Regression test:** nio sends 100 encrypted files among 2,000 text
  messages and redacts 10 files; Fabric opens the gallery from a fresh login:
  it paginates to exactly 90 files, and the room timeline has no gaps
  afterwards; cached bytes for redacted files are deleted.

## MEDIA-10. Local echo of sent media lost, then re-downloaded

- **Severity / frequency:** minor to major, recurrent (2023-2026). Local.
- **Symptom:** nothing appears until the remote echo returns; after
  switching rooms the just-uploaded image shows a blurhash and downloads
  again from the server (and decrypts again).
- **Evidence:**
  - https://github.com/element-hq/element-x-ios/issues/1288 (local echo for file upload)
  - https://github.com/element-hq/element-x-ios/issues/4591 (local echo forgotten; thumbnail re-downloaded)
  - https://github.com/element-hq/element-web/pull/34753 (2026: show just-uploaded image without downloading it again)
- **Fabric invariant:** the prepared local file (and its thumbnail) becomes
  the cache entry for the resulting mxc URIs when the upload completes; the
  local echo and the remote echo share a stable identity (transaction id) so
  the row never flickers or refetches.
- **Regression test:** send a 5 MB image in an encrypted room, switch rooms
  and back: the proxy sees no download of either the image or thumbnail.

## MEDIA-11. Animated images: autoplay ignoring settings, constant animation, frames lost on send

- **Severity / frequency:** minor to major, recurrent (2016-2026). Local,
  with accessibility and CPU consequences.
- **Symptom:** animated GIFs autoplay in encrypted rooms although autoplay
  is off; an AVIF video autoplays because it was treated as an image;
  animated avatars play constantly with no way to stop them (a WCAG 2.2.2
  violation) and animate even in the background room list; WebP and APNG
  images are labelled "GIF"; pasting a GIF on iOS sends a still image; a GIF
  set as a profile picture from a phone uploads only the first frame; WebP
  avatars break.
- **Root causes:** the autoplay preference applied in one code path but not
  in the encrypted-media path; animation decided by mimetype instead of by
  decoding; pasteboard conversion choosing a static image representation;
  avatar pipeline re-encoding to a static format.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/15790 (GIF autoplays despite setting in encrypted chat)
  - https://github.com/element-hq/element-web/issues/6684 (2018: animated GIF autoplays unexpectedly)
  - https://github.com/element-hq/element-web/issues/30889 (2025: AVIF video autoplays despite setting)
  - https://github.com/element-hq/element-web/issues/18442 (animated avatars play constantly; WCAG violation)
  - https://github.com/element-hq/element-web/issues/18878 (GIF avatar animates in the background)
  - https://github.com/element-hq/element-web/issues/24015 (WebP/APNG shown as GIF)
  - https://github.com/element-hq/element-ios/issues/4667 (pasting a GIF uploads a still image)
  - https://github.com/element-hq/element-x-android/issues/7605 (2026: GIF profile picture uploaded as first frame)
  - https://github.com/element-hq/element-web/issues/22753 (WebP avatar breaks)
- **Fabric invariant:** whether media animates is decided after decoding
  (frame count > 1) and is governed by one policy: animate only when
  autoplay is on, Reduce Motion is off, the view is visible and the window
  is key (PERF-05); otherwise show the first frame with a play affordance.
  Paste and upload preserve the original bytes for animated formats (no
  re-encode to a static type).
- **Regression test:** nio sends GIF, APNG, animated WebP and AVIF
  sequences in encrypted and unencrypted rooms; with autoplay off, no layer
  animates; with Reduce Motion on, no animation; pasting a GIF sends a
  GIF whose bytes match the source.

## MEDIA-12. Avatars: wrong, stale or missing (fallback logic and cache invalidation)

- **Severity / frequency:** minor to major, recurrent (2016-2025). Local,
  but tied to the media state machine (MEDIA-03).
- **Symptom:** a failed avatar fetch reverts to the default until the
  browser cache expires; avatars disappear after redacting a display-name
  change and stay missing even after re-upload; some DM rooms without an
  avatar show the user's own avatar; mismatched default avatar colours
  across clients; the account avatar isn't available offline; avatars
  missing in a nightly.
- **Root causes:** avatar resolution recomputed from partial state (redacted
  member events, lazy-loaded members); DM avatar fallback choosing the wrong
  member; failures cached without expiry; avatars not part of the offline
  cache.
- **Evidence:**
  - https://github.com/element-hq/element-web/issues/7418 (failed avatar fetch reverts to default until cache expiry)
  - https://github.com/element-hq/element-web/issues/6419 (avatar missing after redacting a display name change)
  - https://github.com/element-hq/element-web/issues/7235 (some DM rooms show my own avatar)
  - https://github.com/element-hq/element-web/issues/2449 (mismatched default avatar colours)
  - https://github.com/element-hq/element-x-ios/issues/550 (account avatar not cached offline)
  - https://github.com/element-hq/element-web/issues/25691 (avatars missing in nightly)
- **Fabric invariant:** room and user avatars are derived by one function
  over complete-or-marked-partial state (STARTUP-09), with the spec's DM
  fallback (the other member, never self); avatar thumbnails are part of the
  persistent media cache and available offline; default avatars use the
  spec-consistent colour hashing; failures follow the MEDIA-03 retry policy.
- **Regression test:** redact a display-name change event via nio: the
  avatar remains; DM with a user who has no avatar shows their initial, not
  Fabric's user; launch offline: all room-list avatars render from cache.

---

## Cross-references

- Memory: per-tile decoding and window size (MEM-02), streaming transfers
  (MEM-05), cache budgets (MEM-06).
- Request storms for thumbnails: PERF-03.
- Rendering of inline HTML images: RENDER-07.
