"""H28. The results document reports zero AppKit draws during two seconds of an idle frame recording."""

from __future__ import annotations

import json
import time
from typing import Callable

import rows_h as h
import steps
from kit import Fail, Row, row
from rows_h21 import record


def measured_idle(t: Row, app, name: str, open_page: Callable[[], None]) -> list[str]:
    """Records the positive control draw while opening the page, then the page at rest."""
    record(app, "start")
    try:
        open_page()
        time.sleep(2.7)
    finally:
        ticks = record(app, "stop")
        with (t.folder / f"{name}-frames.jsonl").open("w") as evidence:
            for tick in ticks:
                evidence.write(json.dumps(tick) + "\n")
    recorded = ticks[-1] if ticks else {}
    if not recorded.get("draws") and not recorded.get("layouts", {}).get("search-results"):
        raise Fail(f"the recorder saw no initial draw or layout when the {name} results opened")
    end = ticks[-1]["at"]
    frames = [tick for tick in ticks if tick["at"] >= end - 2.15]
    t.check(len(frames) >= 30 and frames[-1]["at"] - frames[0]["at"] >= 2,
            f"the recorder read {len(frames)} ticks across at least two seconds at rest on the {name} results")
    start, end = frames[0], frames[-1]
    draws = sum(end["draws"].values()) - sum(start["draws"].values())
    layouts = end["layouts"].get("search-results", 0) - start["layouts"].get("search-results", 0)
    t.note(f"AppKit redrew the {name} page or cards {draws} time(s) and laid the page out {layouts} time(s) at rest")
    return [f"{name}: {draws} idle draws, {layouts} idle layouts"] if draws or layouts else []


@row("H28", "The search results draw no frames for two seconds at rest", unlocked=True, frames="display", pixels=True)
def h28(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    names = [f"Pricing room {number:02}" for number in range(12)]
    messages = [f"The pricing schedule for package {number:02} is ready." for number in range(len(names))]
    rooms = []
    # One result per conversation exceeds both of the old text cache's conversation limits.
    for name, message in zip(names, messages):
        room = bob.create_room(name, invite=[alice.user_id])
        alice.join(room)
        rooms.append(room)
        bob.send_text(room, message)
    exact = "The search telescope opens tonight."
    bob.send_text(rooms[0], exact)
    app = t.launch(agent=False)
    h.ready(t, app, server, alice)
    h.open_results(t, app, "search")
    h.hits(t, app, exact, 30)

    def correction_shown() -> bool:
        """The results show the corrected query and a message from it."""
        return any("Showing results for search instead of seach" in steps.plain_name(text) for text in app.texts())

    def try_correction() -> bool:
        """Opens a new query so a search-file coverage change can affect the answer."""
        h.open_results(t, app, "seach")
        try:
            return bool(t.wait("the corrected query", correction_shown, 3))
        except Fail:
            return False

    # The sort control can become available before the search file has the account's correction vocabulary.
    t.wait("the search file to correct the seeded query", try_correction, 120, interval=1)
    h.hits(t, app, exact, 30)
    app.press("role=AXButton;id=fabric.toolbar.back")
    t.wait("the warm-up results to close", lambda: h.results(app) is None, 10)

    def matching() -> None:
        """Opens the page of exact search results."""
        h.open_results(t, app, "pricing")
        def listed() -> bool:
            """Reads all the seeded cards, independent of the localized count label."""
            labels = [h.labels(item) for item in h.results(app) or []]
            return all(any(name in label and message in label for label in labels)
                       for name, message in zip(names, messages))

        t.wait("all twelve pricing results from different conversations", listed, 30)

    def corrected() -> None:
        """Opens results for a misspelling with its correction notice showing."""
        h.open_results(t, app, "seach")
        h.hits(t, app, exact, 30)
        t.wait("a corrected search result", correction_shown, 15)

    def empty() -> None:
        """Opens a search with neither a match nor a correction."""
        h.open_results(t, app, "zznojournal")
        app.wait_for("the empty results page", 15, label="Nothing turned up")

    problems = []
    for name, open_page in (("matching", matching), ("corrected", corrected), ("empty", empty)):
        problems.extend(measured_idle(t, app, name, open_page))
    t.check(not problems, "matching, corrected and empty results each drew and laid out zero frames at rest" if not problems
            else " | ".join(problems))
