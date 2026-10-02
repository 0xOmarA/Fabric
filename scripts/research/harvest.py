#!/usr/bin/env python3
"""Harvest every issue and PR (metadata + truncated body) from Element repos.

Writes one JSONL file per repo to .tools/research/raw/. Follows REST Link
headers so the full history is fetched, oldest to newest. Resumable: a repo
whose .done marker exists is skipped.
"""

import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.abspath(__file__))
RAW = os.path.join(ROOT, "raw")
BODY_LIMIT = 4000

REPOS = [
    "element-hq/element-web",
    "element-hq/element-desktop",
    "element-hq/element-x-ios",
    "element-hq/element-x-android",
    "element-hq/element-ios",
    "element-hq/element-android",
    "element-hq/riot-android",
    "element-hq/element-meta",
    "element-hq/element-call",
    "element-hq/hydrogen-web",
    "element-hq/synapse",
    "element-hq/matrix-authentication-service",
    "element-hq/sygnal",
    "element-hq/sydent",
    "matrix-org/matrix-rust-sdk",
    "matrix-org/matrix-js-sdk",
    "matrix-org/matrix-react-sdk",
    "matrix-org/matrix-ios-sdk",
    "matrix-org/sliding-sync",
    "matrix-org/vodozemac",
    "matrix-org/matrix-rust-components-swift",
]

TOKEN = subprocess.run(
    ["gh", "auth", "token"], capture_output=True, text=True, check=True
).stdout.strip()
LOCK = threading.Lock()


def get(url):
    for attempt in range(8):
        request = urllib.request.Request(
            url,
            headers={
                "Authorization": f"Bearer {TOKEN}",
                "Accept": "application/vnd.github+json",
                "X-GitHub-Api-Version": "2022-11-28",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                remaining = int(response.headers.get("X-RateLimit-Remaining", "1000"))
                if remaining < 50:
                    reset = int(response.headers.get("X-RateLimit-Reset", "0"))
                    time.sleep(max(0, reset - time.time()) + 5)
                return json.load(response), response.headers.get("Link", "")
        except urllib.error.HTTPError as error:
            if error.code in (403, 429, 502, 503, 504):
                time.sleep(min(60, 5 * (attempt + 1)))
                continue
            raise
        except (urllib.error.URLError, TimeoutError):
            time.sleep(5 * (attempt + 1))
    raise RuntimeError(f"giving up on {url}")


def next_link(link):
    match = re.search(r'<([^>]+)>;\s*rel="next"', link)
    return match.group(1) if match else None


def slim(item):
    reactions = item.get("reactions") or {}
    return {
        "n": item["number"],
        "pr": "pull_request" in item,
        "merged": (item.get("pull_request") or {}).get("merged_at") is not None,
        "state": item["state"],
        "reason": item.get("state_reason"),
        "title": item["title"],
        "labels": [label["name"] for label in item.get("labels", [])],
        "created": item["created_at"][:10],
        "closed": (item.get("closed_at") or "")[:10],
        "comments": item.get("comments", 0),
        "plus1": reactions.get("+1", 0),
        "reactions": reactions.get("total_count", 0),
        "user": (item.get("user") or {}).get("login", ""),
        "body": (item.get("body") or "")[:BODY_LIMIT],
    }


def harvest(repo):
    name = repo.replace("/", "__")
    out_path = os.path.join(RAW, f"{name}.jsonl")
    done_path = out_path + ".done"
    if os.path.exists(done_path):
        return
    url = (
        f"https://api.github.com/repos/{repo}/issues"
        "?state=all&per_page=100&sort=created&direction=asc"
    )
    count = 0
    with open(out_path, "w") as handle:
        while url:
            items, link = get(url)
            for item in items:
                handle.write(json.dumps(slim(item)) + "\n")
            count += len(items)
            url = next_link(link)
            if count % 5000 < 100:
                with LOCK:
                    print(f"{repo}: {count}", flush=True)
    open(done_path, "w").write(str(count))
    with LOCK:
        print(f"DONE {repo}: {count}", flush=True)


def main():
    os.makedirs(RAW, exist_ok=True)
    threads = [threading.Thread(target=harvest, args=(r,)) for r in REPOS]
    pending = list(threads)
    active = []
    while pending or active:
        active = [t for t in active if t.is_alive()]
        while pending and len(active) < 6:
            thread = pending.pop(0)
            thread.start()
            active.append(thread)
        time.sleep(1)
    print("ALL DONE", flush=True)


if __name__ == "__main__":
    sys.exit(main())
