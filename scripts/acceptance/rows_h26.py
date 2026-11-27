"""H26. A result draws its match when the word starts well after the ordinary fold."""

from __future__ import annotations

from pathlib import Path

import rows_h as h
import search_switch
import steps
from kit import Row, row
from rows_k7 import DARK, Picture

PAGE = "Folded result"
# The three lines around the match and Show More fit well below the height of the twelve-line message.
FOLD_HEIGHT_ALLOWANCE = 72


def match_fill(pixel: tuple[int, ...]) -> bool:
    """The warm search-match fill stands apart from the gray card, even where it extends past the card."""
    red, green, blue, _ = pixel
    return red - green >= 4 and green - blue >= 10 and red - blue >= 22


def highlight(picture: Picture, card: tuple[float, float, float, float]) -> tuple[float, float, float]:
    """The visible highlight's width, height and amount of text-coloured ink inside it, in points."""
    x0, y0, x1, y1 = picture.box(card)
    fill = [(x, y) for y in range(y0, y1) for x in range(x0, x1)
            if match_fill(picture.pixel(x, y))]
    if not fill:
        return 0, 0, 0
    xs, ys = zip(*fill)
    left, right, top, bottom = min(xs), max(xs), min(ys), max(ys)
    # The short control provides the amount of body ink for the exact same word and font.
    labels = sum(max(picture.pixel(x, y)[:3]) > 145
                 for y in range(top + 2, bottom - 1) for x in range(left + 2, right - 1))
    scale = picture.scale
    return (right - left + 1) / scale, (bottom - top + 1) / scale, labels / scale ** 2


@row("H26", "A folded search result draws the matched word and highlights it", unlocked=True)
def h26(t: Row) -> None:
    server = t.server()
    alice, bob = server.register("alice"), server.register("bob")
    app = t.launch(agent=False, arguments=DARK)
    h.ready(t, app, server, alice)
    room = steps.open_room(t, app, alice, bob, PAGE)
    word = "copperlantern"
    reference = f"Short control: light the {word} tonight."
    ordinary = "The rain crossed the north platform before dawn."
    long = "Folded control: " + "\n".join([ordinary] * 12 + [f"Light the {word} tonight."])
    bob.send_text(room, reference)
    bob.send_text(room, long)
    search_switch.wait_until_the_file_answers(t, app, word)
    h.hits(t, app, reference, 30)
    tree = app.tree()
    page = h.results_page(tree)
    assert page is not None
    cards = h.result_rows(tree, page)
    short = next((card for card in cards if "Short control" in h.labels(card)), None)
    folded = next((card for card in cards if "Folded control" in h.labels(card)), None)
    t.check(bool(short and folded), "the results show both the short control and the long message whose only match is after 12 lines")
    t.check(folded["frame"][3] < short["frame"][3] + FOLD_HEIGHT_ALLOWANCE, "the long result is still folded")
    shot = app.in_app_picture("folded-match", "the folded result and the short control")
    wx, wy, _, _ = shot["frame"]
    picture = Picture(Path(shot["path"]), shot["frame"])
    rectangles = []
    for card in (short, folded):
        x, y, width, height = card["frame"]
        rectangles.append((x - wx, y - wy, width, height))
    want, got = [highlight(picture, box) for box in rectangles]
    t.check(want[0] > 25 and want[1] > 5 and want[2] > 10, f"the short control draws the match on its highlight: {want}")
    t.note(f"folded match {got}, short control {want} (width, height, ink area)")
    x, _, width, _ = rectangles[0]
    lower_y = max(top + height for _, top, _, height in rectangles)
    bottom = shot["frame"][3] - 64
    x0, y0, x1, y1 = picture.box((x, lower_y, width, max(0, bottom - lower_y)))
    outside = sum(match_fill(picture.pixel(px, py)) for py in range(y0, y1) for px in range(x0, x1)) / picture.scale ** 2
    t.note(f"{outside:g} square points of highlight below the result cards")
    visible = all(0.75 <= measured / sample <= 1.25 for measured, sample in zip(got, want))
    t.check(visible and outside < 4, f"the folded match draws the highlighted word and no stray box: {got} versus {want}, "
            f"{outside:g} square points of highlight outside the cards")
