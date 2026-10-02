#!/usr/bin/env python3
"""Pre-digest the complaint corpus by failure domain (deterministic, no agents).

For every domain: regex matches over title+body of the filtered complaint set
(same filter as prepare.py), counts per repo and per year, and the top items
ranked by signal (severity labels, reactions, comments). Writes
digests/<domain>.md plus digests/high-signal.md (all critical/major/frequent/
regression/chronic items per repo).
"""

import collections
import json
import os
import re
import sqlite3

from prepare import keep

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "digests")
TOP = 150

DOMAINS = {
    "notifications-missed-delayed-wrong": [
        r"notif\w*.{0,40}(not|never|missing|missed|late|delay|stop|no longer|wrong|duplicate|twice|empty|without content)",
        r"(no|missing|missed|delayed|late|duplicate)\s+(push|notif)",
        r"push (not|never|stopped|broken|delay)", r"\bNSE\b|notification service extension|UnifiedPush|\bFCM\b|\bAPNs\b",
        r"background sync|wake ?lock|doze|battery optimi", r"push rules?.{0,30}(wrong|not|broken|ignored)",
        r"notification.{0,30}(decrypt|encrypted|UTD)", r"(keyword|mention).{0,30}(not notif|no notif)",
    ],
    "unread-counts-badges-receipts": [
        r"unread", r"badge", r"\bdot\b.{0,20}(stuck|wrong|persist)", r"read receipt", r"read marker",
        r"marked? (as )?read", r"notification count", r"highlight count", r"stuck.{0,20}(count|badge|bold)",
    ],
    "e2ee-unable-to-decrypt": [
        r"unable to decrypt", r"\bUISI\b", r"\bUTD", r"undecryptable", r"can'?t decrypt", r"cannot decrypt",
        r"decryption (error|fail)", r"waiting for (this )?message", r"keys? (not|never) (sent|shared|received)",
        r"megolm", r"\bolm\b.{0,30}(wedge|fail|corrupt|session)", r"one[- ]time keys?", r"fallback key", r"withheld",
    ],
    "e2ee-verification-cross-signing": [
        r"verif\w*.{0,40}(fail|stuck|hang|cancel|timeout|not work|broken|loop)", r"cross[- ]sign", r"\bSAS\b",
        r"emoji verif", r"QR.{0,20}(verif|scan)", r"untrusted|unverified (device|session)", r"red shield|shield",
        r"identity (reset|change)", r"verification request",
    ],
    "e2ee-key-backup-recovery-secret-storage": [
        r"key backup", r"backup.{0,30}(fail|broken|restore|not)", r"recovery (key|passphrase)", r"secret storage",
        r"\b4S\b|\bSSSS\b", r"security (key|phrase)", r"lost (my )?keys", r"restore.{0,20}keys?", r"dehydrat",
    ],
    "e2ee-multi-process-and-store-integrity": [
        r"crypto store", r"cross[- ]process", r"\bNSE\b.{0,60}(crypto|olm|lock|store)", r"(store|database).{0,30}(lock|locked|corrupt)",
        r"olm (account|session).{0,30}(corrupt|lost|reset)", r"two (processes|instances|tabs)", r"multiple tabs",
        r"pickle", r"sqlite.{0,30}(busy|locked|corrupt)",
    ],
    "sync-correctness-and-state": [
        r"state reset", r"\bsync\b.{0,40}(stuck|hang|loop|fail|broken|wrong|missing|lost|stop)", r"gappy|limited (sync|timeline)",
        r"missing (event|message|room|state)", r"room (disappear|vanish|gone|missing)", r"stale (state|room|member)",
        r"sync token|next_batch|since token", r"sliding sync", r"members?.{0,20}(wrong|missing|stale)", r"incremental sync",
    ],
    "timeline-ordering-gaps-pagination-scroll": [
        r"timeline.{0,40}(jump|gap|hole|missing|order|scroll|stuck|blank|empty|wrong|flicker)",
        r"(scroll|jump)\w*.{0,30}(position|bottom|top|back|jump|lost|random)", r"out of order|wrong order|ordering",
        r"back ?pag", r"pagination", r"jumpy", r"messages? (missing|disappear|vanish)", r"load(ing)? (more|history)",
    ],
    "message-sending-local-echo-retries": [
        r"(stuck|hang).{0,30}send", r"send\w*.{0,30}(fail|stuck|lost|twice|duplicate|retry|never)", r"local echo",
        r"duplicate (message|event)s?", r"message (lost|sent twice)", r"transaction id|txn_?id", r"unsent", r"resend",
        r"pending event", r"queue",
    ],
    "relations-edits-replies-reactions-threads": [
        r"\bedit\w*.{0,30}(not|wrong|lost|missing|show|broken)", r"(reply|replies|quote).{0,30}(broken|missing|wrong|not)",
        r"reaction", r"thread\w*.{0,40}(unread|missing|wrong|broken|not|notif)", r"redact\w*.{0,30}(not|still|wrong)",
        r"m\.replace|m\.relates_to|in_reply_to|m\.thread", r"poll",
    ],
    "rooms-membership-invites-spaces-dms": [
        r"invite\w*.{0,30}(stuck|not|fail|ghost|phantom|can'?t)", r"(join|leave|left)\w*.{0,30}(fail|stuck|not|broken)",
        r"\bspace\w*.{0,40}(missing|wrong|not|broken|stuck)", r"\bDMs?\b.{0,30}(wrong|duplicate|missing|broken)", r"m\.direct",
        r"room upgrade|tombstone", r"knock", r"ban|kick", r"power level",
    ],
    "room-list-ordering-and-filtering": [
        r"room list", r"room order|sort(ing)? rooms?", r"room.{0,20}(jump|reorder|flicker|duplicate)", r"(favourite|low priority)",
        r"room preview|last message", r"filter.{0,20}rooms?", r"breadcrumb",
    ],
    "performance-latency-cpu": [
        r"\bslow", r"\blag", r"\bsluggish", r"\bfreez", r"\bhang", r"cpu", r"\bjank", r"\bperf", r"unresponsive",
        r"takes? (ages|forever|minutes|seconds)", r"\bANR\b", r"battery", r"spinner", r"high load",
    ],
    "memory-and-resource-usage": [
        r"memory", r"\bRAM\b", r"\bleak", r"\bOOM\b|out of memory", r"\bGB\b", r"disk (space|usage)",
        r"(cache|storage|database).{0,20}(huge|size|grow|large)", r"indexeddb.{0,30}(size|quota|full)",
    ],
    "startup-and-initial-sync": [
        r"initial sync", r"(startup|launch|start ?up|cold start|opening).{0,30}(slow|takes|long|stuck|hang|crash)",
        r"stuck (on|at) (loading|spinner|splash)", r"loading (forever|spinner)", r"first sync", r"login.{0,30}(slow|takes)",
    ],
    "storage-cache-migrations-data-loss": [
        r"migration", r"indexeddb", r"\bcache\b.{0,30}(corrupt|stale|clear|invalid|wrong)", r"clear cache",
        r"data loss|lost (all|my) (messages|history|data)", r"corrupt", r"database", r"sqlite", r"realm", r"upgrade.{0,20}(broke|lost)",
    ],
    "networking-offline-reconnect-rate-limits": [
        r"offline", r"reconnect", r"(connection|network).{0,30}(lost|drop|change|error|timeout)", r"rate.?limit|M_LIMIT_EXCEEDED|\b429\b",
        r"timeout", r"retry", r"\bproxy\b", r"captive|vpn", r"connectivity",
    ],
    "auth-session-login-logout-tokens": [
        r"log(ged)? ?out.{0,30}(random|unexpect|forced|loop|again)", r"soft logout", r"refresh token", r"access token",
        r"(login|sign in).{0,30}(fail|loop|broken|stuck)", r"\bSSO\b", r"\bOIDC\b|\bOAuth\b|next-gen auth|\bMAS\b", r"session (expired|lost)",
        r"M_UNKNOWN_TOKEN", r"keychain|keystore",
    ],
    "media-attachments-thumbnails": [
        r"(image|video|media|file|attachment|thumbnail|avatar|sticker|gif|voice message)\w*.{0,30}(not|fail|broken|missing|blank|slow|wrong|load)",
        r"upload\w*.{0,30}(fail|stuck|slow)", r"download\w*.{0,30}(fail|stuck|slow)", r"authenticated media|mxc",
        r"encrypted (file|attachment|image)", r"url preview",
    ],
    "rendering-formatting-text-html-markdown-emoji": [
        r"markdown", r"html", r"format\w*.{0,20}(broken|wrong|lost)", r"emoji", r"code block", r"\bpill", r"mention.{0,20}(render|display)",
        r"\blatex|\bmath\b", r"\bRTL\b|bidi|right-to-left", r"font", r"link.{0,20}(broken|not clickable)", r"sanitiz",
    ],
    "search": [r"\bsearch", r"seshat", r"\bindex(ing|er)\b"],
    "voip-calls": [r"\bcall\w*.{0,30}(fail|drop|no audio|echo|not ring|ring|connect|stuck)", r"\bVoIP\b|\bWebRTC\b|\bTURN\b|\bICE\b", r"jitsi", r"screen ?shar", r"microphone|camera"],
    "desktop-native-integration-ui-ux": [
        r"(window|tray|menu bar|dock|taskbar|minimi[sz]).{0,30}(not|broken|wrong|lost|stuck)", r"keyboard shortcut|hotkey|shortcut",
        r"(focus|cursor|caret|composer).{0,30}(lost|jump|wrong|stuck)", r"copy|paste|drag", r"electron", r"spell ?check", r"dark mode|theme",
        r"multiple windows|full ?screen", r"auto-?launch|start on (login|boot)",
    ],
    "accessibility-i18n-input": [r"accessib|screen ?reader|voiceover|talkback|a11y", r"\bIME\b|input method|cjk|japanese|chinese|korean", r"translation|i18n|locale|timezone|time zone|24.?h"],
    "server-misbehaviour-and-client-resilience": [
        r"state reset", r"synapse.{0,40}(returns|sends|bug|wrong)", r"(5\d\d|50[234]|internal server error)", r"malformed|invalid json",
        r"(server|homeserver).{0,30}(down|unreachable|restart)", r"federation.{0,30}(lag|delay|missing)", r"backfill", r"duplicate events?",
        r"clock skew|clock|time drift", r"conduit|dendrite|conduwuit|tuwunel",
    ],
    "security-privacy": [r"secur", r"privacy|leak\w* (data|metadata|ip)", r"\bXSS\b|inject", r"\bCVE\b", r"phishing|spoof", r"impersonat", r"read receipts? (leak|private)"],
}

WEIGHTS = {"S-Critical": 40, "S-Major": 20, "O-Frequent": 20, "X-Regression": 10, "Z-Chronic": 25, "Z-UISI": 15, "Z-Crash": 10, "Z-ANR": 10}


def signal(item):
    return item["plus1"] * 2 + item["comments"] + sum(WEIGHTS.get(l, 0) for l in item["labels"])


def line(repo, item):
    kind = ("PR" if item["pr"] else "I") + (":merged" if item["merged"] else "")
    labels = ",".join(l for l in item["labels"] if re.match(r"^(S-|O-|X-Regression|Z-Chronic|Z-UISI|Z-Crash|Z-ANR)", l))
    return (
        f"- {repo}#{item['n']} [{kind} {item['state']} {item['created']}] +{item['plus1']} c{item['comments']}"
        f"{' ' + labels if labels else ''} :: {item['title'][:140]}"
    )


def main():
    os.makedirs(OUT, exist_ok=True)
    db = sqlite3.connect(os.path.join(ROOT, "items.db"))
    corpus = []
    for repo, raw in db.execute("SELECT repo, json FROM items"):
        item = json.loads(raw)
        if keep(item):
            corpus.append((repo, item))
    print(f"{len(corpus)} complaint items")
    for domain, patterns in DOMAINS.items():
        regexes = [re.compile(p, re.I) for p in patterns]
        hits = []
        for repo, item in corpus:
            text = item["title"] + "\n" + item["body"][:1500]
            if any(r.search(text) for r in regexes):
                hits.append((repo, item))
        by_repo = collections.Counter(r for r, _ in hits)
        by_year = collections.Counter(i["created"][:4] for _, i in hits)
        hits.sort(key=lambda h: signal(h[1]), reverse=True)
        with open(os.path.join(OUT, f"{domain}.md"), "w") as handle:
            handle.write(f"# {domain}\n\nPatterns: {patterns}\n\n{len(hits)} matching complaint items.\n\n")
            handle.write("By repo: " + ", ".join(f"{r}={c}" for r, c in by_repo.most_common()) + "\n\n")
            handle.write("By year: " + ", ".join(f"{y}={c}" for y, c in sorted(by_year.items())) + "\n\n")
            handle.write(f"## Top {TOP} by signal\n\n")
            handle.write("\n".join(line(r, i) for r, i in hits[:TOP]) + "\n")
        print(f"{domain}: {len(hits)}")
    with open(os.path.join(OUT, "high-signal.md"), "w") as handle:
        handle.write("# High-signal complaints per repo (S-Critical, S-Major+O-Frequent, X-Regression, Z-Chronic, Z-UISI, or top reactions)\n\n")
        by_repo = collections.defaultdict(list)
        for repo, item in corpus:
            by_repo[repo].append(item)
        for repo, items in sorted(by_repo.items()):
            labelled = [i for i in items if {"S-Critical", "X-Regression", "Z-Chronic", "Z-UISI"} & set(i["labels"]) or {"S-Major", "O-Frequent"} <= set(i["labels"])]
            top = sorted(items, key=signal, reverse=True)[:60]
            chosen = {i["n"]: i for i in labelled + top}
            handle.write(f"## {repo} ({len(chosen)} items)\n\n")
            handle.write("\n".join(line(repo, i) for i in sorted(chosen.values(), key=signal, reverse=True)) + "\n\n")


if __name__ == "__main__":
    main()
