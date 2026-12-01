#!/usr/bin/python3
"""The index of a folder of design renders (scripts/design-renders.sh, `scripts/test.sh design --keep-renders`).

Usage: design-render-index.py RUN_FOLDER [--screens FILE]
       design-render-index.py --run-name REPOSITORY

The first form writes RUN_FOLDER/index.md: one line per PNG under the folder, with its screen, its state, its size in
points and pixels, and its appearance, the review screens first in the order FILE lists them
(scripts/design-review-renders.txt by default), then every other render. Each render's size and appearance come from
its sidecar (`<state>.<appearance>.<contrast>.<size>[.<variant>].json` beside it); a side-by-side PNG (`.side-by-side.`)
or a cropped capture (`.reference.`) has no sidecar and takes its appearance from its name or from the one appearance its
state was rendered in. It exits 1, naming them, when a review screen has no picture in light or none in dark (a
`screen-light` screen: none in light), and 2 on a usage error.

The second form prints the name of the folder for the repository's commit: its short hash, with `-modified` when the
tracked files differ from it.
"""

import fnmatch
import json
import os
import struct
import subprocess
import sys
from datetime import datetime

SCRIPT_DIR = os.path.dirname(os.path.realpath(__file__))
DEFAULT_SCREENS = os.path.join(SCRIPT_DIR, "design-review-renders.txt")


def run_name(repository):
    """The folder name for `repository`'s commit: its short hash, `-modified` when tracked files differ from it."""
    short = subprocess.run(["git", "-C", repository, "rev-parse", "--short", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    clean = subprocess.run(["git", "-C", repository, "diff", "--quiet", "HEAD", "--"], capture_output=True).returncode == 0
    return short if clean else short + "-modified"


def read_screens(path):
    """The review screens of `path`: (description, [glob, ...], appearances) for each `screen <glob>[,<glob>...]
    <description>` line (light and dark) and each `screen-light` line (light only: Slack's captures of it are light)."""
    screens = []
    with open(path, encoding="utf-8") as lines:
        for number, line in enumerate(lines, 1):
            words = line.split(None, 2)
            if not words or words[0].startswith("#") or words[0] == "suite":
                continue
            if words[0] not in ("screen", "screen-light") or len(words) < 3:
                raise ValueError(f"{path}:{number}: a line is `suite <Suite>` or `screen[-light] <glob>[,<glob>...] <description>`")
            screens.append((words[2].strip(), words[1].split(","), ("light",) if words[0] == "screen-light" else ("light", "dark")))
    return screens


def png_pixels(path):
    """The PNG's width and height in pixels, from its header; None when the file is no PNG."""
    with open(path, "rb") as image:
        head = image.read(24)
    if len(head) < 24 or head[:8] != b"\x89PNG\r\n\x1a\n" or head[12:16] != b"IHDR":
        return None
    return struct.unpack(">II", head[16:24])


def describe(folder, relative):
    """What the index says of the PNG at `relative`: state, appearance, contrast, points, variant, kind."""
    path = os.path.join(folder, relative)
    stem = relative[: -len(".png")]
    name = os.path.basename(stem)
    pixels = png_pixels(path)
    diagnostic = ".mask." in name or (pixels and min(pixels) <= 2)
    entry = {"path": relative, "pixels": pixels, "kind": "diagnostic" if diagnostic else "render", "state": name}
    sidecar = stem + ".json"
    if os.path.exists(os.path.join(folder, sidecar)):
        try:
            with open(os.path.join(folder, sidecar), encoding="utf-8") as text:
                metadata = json.load(text)
            render = metadata.get("render", {})
            if metadata.get("diagnostic") is True:
                entry["kind"] = "diagnostic"
            size = render.get("size", {})
            entry.update(
                state=render.get("state", entry["state"]),
                appearance=render.get("appearance"),
                contrast=render.get("contrast"),
                variant=render.get("variant"),
                points=(size.get("width"), size.get("height")),
            )
            return entry
        except (OSError, ValueError, AttributeError):
            pass
    for marker, kind in ((".side-by-side", "side-by-side with Slack"), (".reference", "Slack capture, cropped")):
        if marker in name:
            entry["kind"] = kind
            entry["state"] = name.split(marker)[0]
    parts = name.split(".")
    for appearance in ("light", "dark"):
        if appearance in parts:
            entry["appearance"] = appearance
            entry["state"] = parts[0]
    return entry


def main(arguments):
    if arguments[:1] == ["--run-name"] and len(arguments) == 2:
        print(run_name(arguments[1]))
        return 0
    screens_path = DEFAULT_SCREENS
    if len(arguments) == 3 and arguments[1] == "--screens":
        screens_path = arguments[2]
    elif len(arguments) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    folder = os.path.realpath(arguments[0])
    if not os.path.isdir(folder):
        print(f"design-render-index.py: no folder {folder}", file=sys.stderr)
        return 2
    try:
        screens = read_screens(screens_path)
    except (OSError, ValueError) as failure:
        print(f"design-render-index.py: {failure}", file=sys.stderr)
        return 2

    pictures = []
    for root, _, files in os.walk(folder):
        for name in files:
            if name.endswith(".png"):
                pictures.append(os.path.relpath(os.path.join(root, name), folder))
    entries = [describe(folder, relative) for relative in sorted(pictures)]

    # A side-by-side or crop with no appearance in its name takes the one appearance its state's renders have.
    by_state = {}
    for entry in entries:
        if entry["kind"] == "render" and entry.get("appearance"):
            by_state.setdefault((os.path.dirname(entry["path"]), entry["state"]), set()).add(entry["appearance"])
    for entry in entries:
        if not entry.get("appearance"):
            known = by_state.get((os.path.dirname(entry["path"]), entry["state"]), set())
            entry["appearance"] = next(iter(known)) if len(known) == 1 else "the capture's"

    for entry in entries:
        entry["screen"] = None
        if entry["kind"] == "diagnostic":
            continue
        for order, (description, globs, _) in enumerate(screens):
            if any(fnmatch.fnmatch(entry["path"], pattern) for pattern in globs):
                entry["screen"] = (order, description)
                break

    missing = []
    for order, (description, _, wanted) in enumerate(screens):
        shown = {entry["appearance"] for entry in entries if entry["screen"] and entry["screen"][0] == order}
        lacking = [appearance for appearance in wanted if appearance not in shown]
        if lacking:
            missing.append(f"{description}: no picture in {' or '.join(lacking)}")

    def size_text(entry):
        points = entry.get("points")
        pixels = entry["pixels"]
        text = f"{points[0]} x {points[1]} pt" if points and None not in points else ""
        if pixels:
            text += f"{', ' if text else ''}{pixels[0]} x {pixels[1]} px"
        return text or "unreadable"

    def line(entry):
        screen = entry["screen"][1] if entry["screen"] else os.path.dirname(entry["path"])
        extra = [value for value in (entry.get("contrast") if entry.get("contrast") not in (None, "standard") else None, entry.get("variant")) if value]
        appearance = entry["appearance"] + (f" ({', '.join(extra)})" if extra else "")
        cell = lambda text: str(text).replace("|", "\\|")
        return f"| [{cell(entry['path'])}]({entry['path']}) | {cell(screen)} | {cell(entry['state'])} | {entry['kind']} | {size_text(entry)} | {appearance} |"

    reviewed = sorted((entry for entry in entries if entry["screen"]), key=lambda entry: (entry["screen"][0], entry["path"]))
    diagnostics = [entry for entry in entries if entry["kind"] == "diagnostic"]
    others = [entry for entry in entries if not entry["screen"] and entry["kind"] != "diagnostic"]
    header = "| Picture | Screen | State | Kind | Size | Appearance |\n|---|---|---|---|---|---|"
    out = [
        f"# Design renders: {os.path.basename(folder)}",
        "",
        f"Written {datetime.now().strftime('%Y-%m-%d %H:%M')}. {len(entries)} pictures, {len(reviewed)} of them on the review list"
        f" ({os.path.relpath(screens_path, os.path.dirname(SCRIPT_DIR)) if screens_path == DEFAULT_SCREENS else screens_path}).",
        "Offscreen renders of the app's own windows through the design harness; no window was shown and nothing read the screen.",
        "",
        "## Review screens without a picture",
        "",
    ]
    out += [f"- {text}" for text in missing] or ["None: every review screen has a picture in light and in dark."]
    out += ["", "## Review screens", "", header] + [line(entry) for entry in reviewed]
    if others:
        out += ["", "## Every other render", "", header] + [line(entry) for entry in others]
    if diagnostics:
        out += ["", "## Diagnostic images", "", header] + [line(entry) for entry in diagnostics]
    with open(os.path.join(folder, "index.md"), "w", encoding="utf-8") as index:
        index.write("\n".join(out) + "\n")
    print(f"design-render-index.py: {len(entries)} pictures ({len(reviewed)} on the review list) indexed in {os.path.join(folder, 'index.md')}")
    for text in missing:
        print(f"design-render-index.py: missing: {text}", file=sys.stderr)
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
