"""K21: the list pane's foot notices never lie over a list row (the owner's report of 2026-11-23: "Syncing history, 82%"
with Open Settings… drawn over the Mentions cards; the critic's A128: Home rows under the foot, clicks on rows six to ten
reaching the foot's link).

The row signs in to the first-run account of `first_run_account.py` (150 conversations, 102,060 messages), so the
history sync runs for minutes and its share stands at the foot; a member of an unencrypted direct conversation mentions
the account eight times, so the Mentions view holds more cards than fit. In a light and then a dark launch, at three window
sizes, for Home, DMs and View › All Unreads, it reads from outside (Accessibility, by process id) the foot's
lines and the list's rows with their frames: the top of the foot is the top of the highest frame among the foot's words
("Syncing history", its "Open Settings…", "N more…", the unverified Mac's line, offline); no row's visible part (its
frame within its scroll area) and no list scroll area may reach below it, nor end more than 16 pt above it plus the
band of the list's capsule when one shows ("Unread mentions below" or "Unread messages below", 3.4.8): a wider band
is empty space between the list and the notices. A wider band counts when it is still there in each of three further
reads a second apart: the foot's line with the sync's share is rebuilt as the share changes, and a read of the tree at
that moment lacks it, so the foot's top reads one line too low (2026-11-27: one read of Mentions had no "Syncing
history" and a 34 pt band; the list had not moved and the next read had the line). Accessibility reports a list's scroll area cut at the foot's top whatever is drawn under the
foot (it read so on copies where critic A photographed Mentions cards under the notice), so the row cannot see a list
drawn under the foot by its frame alone: FootNoticeClearanceCompositionTests is that proof. Then the list is scrolled to its end with
wheel events posted to the copy's own process, and the last drawn row must show whole above the foot. What it cannot
see from frames alone (Accessibility reported the Mentions list ending at the foot's top while its cards were drawn
under the notice), it asks the app's own hit test (`axdrive hit`) at nine points across each foot line: a list row,
cell or table answering there is a list under the notice. Not read: pixels, and a click itself (a test copy is never in
front, so AppKit drops a first click on a row; `FootNoticeClearanceCompositionTests` hit-tests each visible row
in-process).

    scripts/acceptance.sh --only K21 --instance <n>
"""

from __future__ import annotations

import json
import re
import time
from http.server import BaseHTTPRequestHandler
from typing import Any, Dict, List, Optional, Tuple

import kit
import matrix
import nio_peers
import rows_d7 as d7
import rows_first_run
import steps
from kit import Fail, Row, row
from rows_d8 import Proxy

LIGHT = ["-NSRequiresAquaSystemAppearance", "YES"]
DARK = ["-AppleInterfaceStyle", "Dark"]
SIZES = ((760, 480), (1180, 760), (1500, 950))
# The Activity feed now occupies the content pane and has no conversation-list footer.
VIEWS = ("Home", "DMs", "All Unreads")
MENTIONS = 8
# Words of the foot's lines (C36): the running sync's share and its button, the folded row, the unverified Mac, offline.
FOOT_WORDS = ("Syncing history", "Open Settings…", " more…", "This Mac isn't verified", "This Mac isn’t verified", "Offline · ",
              "Can't reach", "Can’t reach", "Catching up", "Notifications are off for Fabric", "Turn On…")
LIST_ROLES = ("AXRow", "AXCell")
# The most a list may end above the foot's top: its rule and the rule's breathing space (9 pt), with room for rounding;
# with the list's capsule showing, its band (the capsule and 8 pt above and below it) on top of that.
BAND = 16
CAPSULE = re.compile(r"^Unread (mentions|messages) (below|above)")
CAPSULE_GAP = 8
# How long the proxy holds each history page the app asks for, so the sync runs through both launches.
PAGE_HOLD = 2.0


class SlowHistoryProxy(Proxy):
    """Row D8's proxy between the app and its server, which holds each `/messages` request `PAGE_HOLD` seconds before
    passing it on: the history sync of 102,060 messages then runs for many minutes, so its share stays at the foot."""

    def handle(self, h: BaseHTTPRequestHandler) -> None:
        if h.command == "GET" and "/messages" in h.path.split("?")[0]:
            time.sleep(PAGE_HOLD)
        super().handle(h)


def label(node: Dict[str, Any]) -> str:
    return node.get("title") or node.get("description") or node.get("value") or ""


def frame(node: Dict[str, Any]) -> Optional[Tuple[float, float, float, float]]:
    f = node.get("frame")
    return tuple(float(v) for v in f) if f and len(f) == 4 and f[2] > 0 and f[3] > 0 else None  # type: ignore[return-value]


def parent(path: str) -> str:
    return path.rsplit("/", 1)[0] if "/" in path else ""


def foot(tree: List[Dict[str, Any]]) -> Optional[Tuple[float, float, float, str]]:
    """The foot's top (screen y, from the top), its left and right edges, and its words, from the frames of its lines."""
    nodes = [(n, frame(n)) for n in tree if any(w in label(n) for w in FOOT_WORDS)]
    # The list pane is at most 420 pt wide: the window's own banner along its foot is not the pane's foot.
    nodes = [(n, f) for n, f in nodes if f and f[2] <= 424]
    if not nodes:
        return None
    top = min(f[1] for _, f in nodes)
    return top, min(f[0] for _, f in nodes), max(f[0] + f[2] for _, f in nodes), " | ".join(sorted({label(n)[:40] for n, _ in nodes}))


def lists(tree: List[Dict[str, Any]], left: float, right: float) -> List[Tuple[Dict[str, Any], List[Dict[str, Any]]]]:
    """The scroll areas in the list pane (over the foot's columns) that hold rows, with their rows."""
    by_path = {n["path"]: n for n in tree}
    found: Dict[str, List[Dict[str, Any]]] = {}
    for n in tree:
        if n["role"] not in LIST_ROLES or not frame(n):
            continue
        path = parent(n["path"])
        while path and by_path.get(path, {}).get("role") != "AXScrollArea":
            path = parent(path)
        area = by_path.get(path)
        f = frame(area) if area else None
        if not f or f[0] + f[2] <= left or f[0] >= right:
            continue
        found.setdefault(path, []).append(n)
    return [(by_path[p], rows) for p, rows in found.items()]


def visible(row_frame: Tuple[float, ...], area: Tuple[float, ...]) -> Optional[Tuple[float, float]]:
    """The row's visible vertical span inside its scroll area, or None when none of it shows."""
    top, bottom = max(row_frame[1], area[1]), min(row_frame[1] + row_frame[3], area[1] + area[3])
    return (top, bottom) if bottom - top > 0.5 else None


def band_that_stays(app: Any, path: str, allowed: float, reads: int = 3, pause: float = 1.0) -> Optional[float]:
    """The empty band between the list `path` and the foot's top, if every one of `reads` further reads of the window,
    `pause` seconds apart, still shows it wider than `allowed`; None once a read shows the list reaching the foot. A read
    in which the foot or the list cannot be found counts as showing the band."""
    gap: Optional[float] = None
    for _ in range(reads):
        time.sleep(pause)
        tree = app.tree()
        seen = foot(tree)
        af = next((frame(n) for n in tree if n.get("path") == path), None)
        if seen is None or af is None:
            continue
        gap = seen[0] - (af[1] + af[3])
        if gap <= allowed:
            return None
    return gap if gap is not None else allowed + 1


def measure(t: Row, app: kit.App, where: str, problems: List[str]) -> int:
    """Checks the drawn rows against the foot, scrolls each list to its end and checks its last row; returns the rows read."""
    tree = app.tree()
    (t.folder / f"tree-{where.replace(' ', '-')}.json").write_text(json.dumps(tree, indent=0))
    seen = foot(tree)
    if seen is None:
        problems.append(f"{where}: the foot shows no notice")
        return 0
    top, left, right, words = seen
    found = lists(tree, left, right)
    if not found:
        problems.append(f"{where}: no list rows over the foot's columns")
        return 0
    # The list's capsule ("Unread mentions below", or "Unread messages below" when the rows out of view are only unread)
    # floats over its own band at the list's foot (3.4.8): rows end above it by design, so the band may hold it.
    capsules = [frame(n) for n in tree if n["role"] == "AXButton" and CAPSULE.match(label(n)) and frame(n)
                and left <= frame(n)[0] <= right]  # type: ignore[index]
    allowed = BAND + max((c[3] + 2 * CAPSULE_GAP for c in capsules if c), default=0)
    count = 0
    shapes: List[str] = []
    for area, rows in found:
        af = frame(area)
        assert af is not None
        lowest = max((frame(r)[1] + frame(r)[3] for r in rows if frame(r)), default=0)  # type: ignore[index]
        shapes.append(f"{area['path'].rsplit('/', 2)[-1]} {af[0]:.0f},{af[1]:.0f} {af[2]:.0f}x{af[3]:.0f} ends {af[1] + af[3]:.0f}, "
                      f"{len(rows)} rows, lowest row ends {lowest:.0f}")
        if af[1] + af[3] > top + 0.5:
            problems.append(f"{where}: the list {area['path']} ends at {af[1] + af[3]:.0f}, under the foot's top {top:.0f} ({words})")
        elif top - (af[1] + af[3]) > allowed:
            stays = band_that_stays(app, area["path"], allowed)
            if stays is None:
                t.note(f"{where}: one read showed a band of {top - (af[1] + af[3]):.0f} pt above the foot's top {top:.0f} "
                       f"({words}); a read within three seconds showed the list reaching the foot, so a line of the foot "
                       f"was missing from that one read")
            else:
                problems.append(f"{where}: the list {area['path']} ends at {af[1] + af[3]:.0f}, leaving an empty band of "
                                f"{stays:.0f} pt above the foot's top in four reads over three seconds ({words}; "
                                f"{'a capsule shows' if capsules else 'no capsule shows'}, {allowed:.0f} pt allowed)")
        for r in rows:
            span = visible(frame(r) or (0, 0, 0, 0), af)
            if span is None:
                continue
            count += 1
            if span[1] > top + 0.5:
                problems.append(f"{where}: row “{label(r)[:40]}” shows down to {span[1]:.0f}, under the foot's top {top:.0f} ({words})")
    # What lies under the foot, as the app's own hit test answers: points across each foot line's frame. A list's row,
    # cell or table there is a list drawn under the notice, which a click through the notice's gaps reaches (critic A,
    # 2026-11-23: the Mentions cards under the notice), whatever the list's frame says.
    lines = [frame(n) for n in tree if n["role"] == "AXGroup" and any(w in label(n) for w in FOOT_WORDS + (" more",)) and frame(n)]
    for line in lines:
        assert line is not None
        for fx in (0.03, 0.5, 0.97):
            for fy in (0.15, 0.5, 0.85):
                x, y = line[0] + line[2] * fx, line[1] + line[3] * fy
                answer = kit.drive(["hit", str(app.pid), f"{x:.0f}", f"{y:.0f}"], timeout=15)
                chain = answer.stdout.strip()
                if fx == 0.5 and fy == 0.5:
                    t.note(f"{where}: under the foot line at {x:.0f},{y:.0f}: {chain[:200] or answer.stderr.strip()[:120]}")
                if any(part.split("|", 1)[0] in ("AXRow", "AXCell", "AXTable", "AXOutline") for part in chain.split("\t")[:6]):
                    problems.append(f"{where}: the point {x:.0f},{y:.0f} inside the foot line {[round(v) for v in line]} "
                                    f"reaches the list: {chain[:160]}")
    area, _ = max(found, key=lambda pair: len(pair[1]))
    scrolled = area["path"]
    capture = where.endswith("760x480 Home") or where.endswith("1180x760 Home")
    name = where.lower().replace(" ", "-")
    if capture:
        app.in_app_picture(name + "-before", "the Home header and footer before scrolling")
    app.scroll(f"path={scrolled}", by=2000, times=40)
    def at_end():
        snapshot = app.tree()
        bar = next((n for n in snapshot if n["role"] == "AXScrollBar" and n["path"].startswith(scrolled + "/")), None)
        if bar is None or float(bar.get("value") or 0) >= 0.9999:
            return snapshot
        # Sync and list pagination can add rows after the wheel events have finished.
        app.scroll(f"path={scrolled}", by=2000)
        return None
    tree = t.wait(f"{where}: the scroll bar to reach the end of the current document", at_end, 15)
    seen = foot(tree)
    after = lists(tree, left, right)
    if capture:
        app.in_app_picture(name + "-after", "the Home header and footer at the last channel")
    if seen and after:
        top = seen[0]
        a, rows = max(after, key=lambda pair: len(pair[1]))
        scrolled = a["path"]
        af = frame(a)
        drawn = [(r, frame(r)) for r in rows if frame(r) and af and visible(frame(r), af)]  # type: ignore[arg-type]
        if drawn:
            last, lf = max(drawn, key=lambda pair: pair[1][1] + pair[1][3])  # type: ignore[index]
            bottom = lf[1] + lf[3]  # type: ignore[index]
            if af and bottom > af[1] + af[3] + 1.5:
                t.note(f"{where}: at the list's end the last row “{label(last)[:40]}” ends at {bottom:.0f}, "
                       f"{bottom - af[1] - af[3]:.0f} pt past the list's own edge {af[1] + af[3]:.0f} (not under the foot)")
            if bottom > top + 0.5:
                problems.append(f"{where}: at the list's end the last row “{label(last)[:40]}” ends at {bottom:.0f}, "
                                f"not whole above the foot's top {top:.0f}")
    app.scroll(f"path={scrolled}", by=-2000, times=40)
    t.note(f"{where}: foot top {top:.0f} ({words}), columns {left:.0f} to {right:.0f}; {count} rows drawn read; lists: {'; '.join(shapes)}")
    return count


def shows_rows(app: kit.App) -> bool:
    """Whether the foot shows a notice and a list over its columns shows rows."""
    tree = app.tree()
    seen = foot(tree)
    return bool(seen and lists(tree, seen[1], seen[2]))


def kit_server_at(url: str) -> Any:
    """The server address the sign-in page is given: the proxy's."""
    from types import SimpleNamespace
    return SimpleNamespace(url=url)


def choose(t: Row, app: kit.App, view: str) -> None:
    if view == "Home":
        app.press("role=AXRadioButton;label=Home")
        t.wait("Home channel rows", lambda: app.find(role="AXTable", exact="Rooms"), 15)
    elif view == "All Unreads":
        if not app.find(role="AXTable", exact="Unread messages"):
            app.menu("View/All Unreads")
        t.wait("the unread feed", lambda: app.find(role="AXTable", exact="Unread messages"), 15)
    else:
        app.press(f"role=AXRadioButton;label={view}")
    time.sleep(1.0)


def mention(server: kit.Server, manifest: Dict[str, Any], main: str) -> Tuple[str, str]:
    """Eight messages mentioning the account from the partner of an unencrypted direct conversation."""
    c = next(c for c in manifest["conversations"] if c["kind"] == "direct" and not c["encrypted"])
    u = next(u for u in manifest["users"] if u["user_id"] == c["partner"])
    partner = matrix.User(server.url, u["user_id"], u["password"], u["token"], u["device_id"])
    for n in range(MENTIONS):
        partner.call("PUT", f"/_matrix/client/v3/rooms/{matrix.quote(c['room_id'])}/send/m.room.message/k21-{n}-{time.time_ns()}", {
            "msgtype": "m.text", "body": f"main: K21 mention {n + 1}, a line long enough to wrap onto a second line of the card",
            "m.mentions": {"user_ids": [main]}})
    return c["name"], c["partner"]


@row("K21", "No foot notice lies over a list row, in every view of the list pane, light and dark, at three sizes",
     unlocked=True)
def k21(t: Row) -> None:
    server, manifest = rows_first_run.first_run_server(t)
    user = rows_first_run.main_user(server, manifest)
    # The account's own phone publishes its identity, secret storage and a backup (as D14), so this Mac is unverified
    # and the window shows its banner along the foot, as on the owner's account and in critic A's walk: with that banner
    # AppKit lays the sidebar's foot over the list (without it, it stacked the list above the foot in this row's runs).
    phone = nio_peers.open_peer(t, user, device_name="the account's phone")
    identity = phone.call("ext_ei_verify_identity", password=user.password)
    built = d7.Oracle(t).call("build", base=server.url, user_id=user.user_id, token=user.token, password=user.password,
                              seeds=identity["seeds"], sessions=[])
    t.note(f"the account's phone {phone.device_id} published its identity; key backup {built.get('version')}")
    proxy = SlowHistoryProxy(t, server.port, t.instance.port_base + 7)
    problems: List[str] = []
    rows_read = 0
    for index, (mode, arguments) in enumerate((("light", LIGHT), ("dark", DARK))):
        app = t.launch(arguments=arguments, extra_env={"FABRIC_SUITE_HISTORY_FETCH": "on"})
        if index == 0:
            steps.sign_in(t, app, kit_server_at(proxy.url), user)
            room, partner = mention(server, manifest, user.user_id)
            t.note(f"{partner} mentioned the account {MENTIONS} times in {room}")
        t.wait("the history sync's share at the foot", lambda: any("Syncing history" in w for w in app.texts()), 180)
        t.note(f"{mode}: the window's banner about this Mac shows: {any('This Mac isn' in w for w in app.texts())}")
        for width, height in SIZES:
            t.note(f"{mode}: {app.resize(width, height)}")
            for view in VIEWS:
                choose(t, app, view)
                where = f"{mode} {width}x{height} {view}"
                try:
                    t.wait(f"{where} to list rows", lambda: shows_rows(app), 180)  # longer than one read may take under load
                except Fail as missing:
                    problems.append(f"{where}: {missing}")
                    continue
                found: List[str] = []
                rows_read += measure(t, app, where, found)
                for line in found:
                    t.note(f"PROBLEM {line}")
                problems += found
        app.quit()
    t.note(json.dumps(problems[:30], indent=1) if problems else "no row met the foot")
    t.check(rows_read > 0, f"rows read in every view ({rows_read})")
    t.check(not problems, f"no list row lies under a foot notice, and every list's last row scrolls whole above it "
            f"({len(problems)} problems)")
