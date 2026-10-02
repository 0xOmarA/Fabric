#!/usr/bin/env python3
"""Filter harvested items down to complaints/defects/fixes and cut chunks.

Reads raw/*.jsonl, drops feature requests, tasks, bot and release noise, and
writes chunks/<repo>__NN.tsv (oldest first, ~CHUNK items each) plus
chunks/index.json describing every chunk.
"""

import glob
import json
import os
import re

ROOT = os.path.dirname(os.path.abspath(__file__))
RAW = os.path.join(ROOT, "raw")
CHUNKS = os.path.join(ROOT, "chunks")
CHUNK = 1600

FEATURE_LABELS = {
    "T-Enhancement", "T-Feature", "T-Task", "T-Epic", "T-User Story",
    "T-Story", "T-Prep", "T-Deprecation", "T-X-Platform Task",
    "feature", "enhancement", "Feature", "Enhancement", "feature-request",
}
BOTS = re.compile(r"(\[bot\]$|^RiotTranslateBot$|^weblate$|^localazy)", re.I)
NOISE = re.compile(
    r"^(chore\(deps|update (dependency|rust crate|module)|bump |build\(deps|"
    r"translations? update|localazy|\[backport|backport|release v?\d|v?\d+\.\d+\.\d+(-rc\.?\d+)?$|"
    r"prepare (for )?release|merge (branch|release|develop|master)|changelog|"
    r"lock file maintenance|pin dependenc|update .*(lockfile|yarn\.lock|cargo\.lock))",
    re.I,
)
FIXISH = re.compile(
    r"(fix|bug|crash|regress|race|leak|slow|perf|hang|freez|stuck|wrong|broken|"
    r"incorrect|fail|error|deadlock|memory|cpu|jank|flicker|jump|scroll|lost|"
    r"missing|duplicat|utd|decrypt|unable|timeout|retry|corrupt|loop|spin|"
    r"block|lag|latenc|optimi|faster|speed|cache|stale|desync|order|unread|"
    r"badge|notif|sync|panic|anr|oom|glitch|flaky|invalid|prevent|avoid|"
    r"handle|guard|workaround|recover|resilien|edge case|repair|restore)",
    re.I,
)
DEFECT_LABELS = re.compile(r"(T-Defect|bug|Bug|defect|S-Critical|S-Major|X-Regression|Z-Crash|Z-ANR|Z-UISI)")


def keep(item):
    if BOTS.search(item.get("user", "")):
        return False
    if NOISE.search(item["title"].strip()):
        return False
    labels = set(item["labels"])
    if labels & FEATURE_LABELS and not any(DEFECT_LABELS.search(l) for l in labels):
        return False
    if item["pr"]:
        return bool(FIXISH.search(item["title"])) or any(DEFECT_LABELS.search(l) for l in labels)
    return True


def short_labels(labels):
    wanted = [l for l in labels if re.match(r"^(T-|S-|O-|X-Regression|Z-Chronic|Z-UISI|Z-Crash|Z-ANR|A-)", l)]
    return ",".join(wanted)[:120]


def main():
    os.makedirs(CHUNKS, exist_ok=True)
    index = []
    totals = {}
    for path in sorted(glob.glob(os.path.join(RAW, "*.jsonl"))):
        repo = os.path.basename(path)[: -len(".jsonl")].replace("__", "/")
        items = [json.loads(line) for line in open(path)]
        kept = [i for i in items if keep(i)]
        totals[repo] = {"harvested": len(items), "kept": len(kept)}
        kept.sort(key=lambda i: (i["created"], i["n"]))
        for k in range(0, len(kept), CHUNK):
            part = kept[k : k + CHUNK]
            name = f"{repo.replace('/', '__')}__{k // CHUNK:02d}"
            out = os.path.join(CHUNKS, f"{name}.tsv")
            with open(out, "w") as handle:
                handle.write(
                    "# n\tkind\tstate\tcreated\tlabels\tplus1\tcomments\ttitle\n"
                )
                for i in part:
                    kind = ("PR-merged" if i["merged"] else "PR-unmerged") if i["pr"] else "issue"
                    state = i["state"] + (f":{i['reason']}" if i.get("reason") else "")
                    handle.write(
                        f"{i['n']}\t{kind}\t{state}\t{i['created']}\t{short_labels(i['labels'])}\t"
                        f"{i['plus1']}\t{i['comments']}\t{i['title']}\n"
                    )
            index.append({
                "chunk": name,
                "repo": repo,
                "file": out,
                "count": len(part),
                "from": part[0]["created"],
                "to": part[-1]["created"],
            })
    json.dump({"chunks": index, "totals": totals}, open(os.path.join(CHUNKS, "index.json"), "w"), indent=1)
    for repo, t in totals.items():
        print(f"{repo}: harvested {t['harvested']} kept {t['kept']}")
    print(f"{len(index)} chunks")


if __name__ == "__main__":
    main()


def build_db():
    import sqlite3
    db_path = os.path.join(ROOT, "items.db")
    if os.path.exists(db_path):
        os.remove(db_path)
    db = sqlite3.connect(db_path)
    db.execute("CREATE TABLE items (repo TEXT, n INTEGER, json TEXT, PRIMARY KEY (repo, n))")
    for path in sorted(glob.glob(os.path.join(RAW, "*.jsonl"))):
        repo = os.path.basename(path)[: -len(".jsonl")].replace("__", "/")
        db.executemany(
            "INSERT OR REPLACE INTO items VALUES (?, ?, ?)",
            ((repo, json.loads(line)["n"], line) for line in open(path)),
        )
    db.commit()
    print("items.db built")


if __name__ == "__main__":
    build_db()
