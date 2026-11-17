"""Hover for the real-app rows: mouse-moved events posted to the test copy's own process (`CGEventPostToPid`), never to
the system. The pointer the person at this Mac uses does not move, no other app receives the events, and nothing is
clicked: a moved event carries no button. Only a process the row launched is ever named (`App.launched`); any other
process is refused before an event is made.

The events carry screen coordinates, as Accessibility frames do (the top left of the main display is 0, 0), so a row
hovers an element at its Accessibility frame.
"""

from __future__ import annotations

import ctypes
import ctypes.util
from typing import List, Optional, Sequence

import kit

MOUSE_MOVED = 5  # kCGEventMouseMoved
# Steps of a move: AppKit tells entering a tracking area from moved events, so the pointer travels into the element.
STEPS = 6


class _Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


_graphics = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
_foundation = ctypes.cdll.LoadLibrary("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation")
_graphics.CGEventCreateMouseEvent.restype = ctypes.c_void_p
_graphics.CGEventCreateMouseEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint32, _Point, ctypes.c_uint32]
_graphics.CGEventPostToPid.restype = None
_graphics.CGEventPostToPid.argtypes = [ctypes.c_int, ctypes.c_void_p]
_foundation.CFRelease.restype = None
_foundation.CFRelease.argtypes = [ctypes.c_void_p]


def centre(frame: Sequence[float]) -> List[float]:
    """The middle of an Accessibility frame [x, y, width, height]."""
    return [frame[0] + frame[2] / 2, frame[1] + frame[3] / 2]


def path(start: Sequence[float], end: Sequence[float], steps: int = STEPS) -> List[List[float]]:
    """The points of a move from `start` to `end`, `end` last."""
    return [[start[0] + (end[0] - start[0]) * i / steps, start[1] + (end[1] - start[1]) * i / steps]
            for i in range(1, steps + 1)]


def move(app: kit.App, end: Sequence[float], start: Optional[Sequence[float]] = None) -> None:
    """Moves the copy's pointer, as the copy sees it, from `start` (or `end` itself) to `end` in screen coordinates."""
    if not app.launched:
        raise kit.Fail(f"pid {app.pid} is no process this row launched: nothing is posted to it")
    for x, y in path(start or end, end):
        event = _graphics.CGEventCreateMouseEvent(None, MOUSE_MOVED, _Point(x, y), 0)
        if not event:
            raise kit.Fail("no mouse-moved event could be made")
        try:
            _graphics.CGEventPostToPid(app.pid, event)
        finally:
            _foundation.CFRelease(event)


def hover(app: kit.App, frame: Sequence[float], away: Sequence[float]) -> None:
    """Moves the copy's pointer from `away` onto the middle of the element at Accessibility `frame`."""
    move(app, centre(frame), start=away)
