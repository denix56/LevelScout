#!/usr/bin/env python3
"""Fetch Wowhead tooltip records for the gaps listed by targets.py.

LOCAL USE ONLY. The output is Wowhead's data: it is written to local/wowhead/ (git-ignored)
and must not be copied into ForeverLeveling/data or distributed with the addon.

Only the public tooltip endpoint (nether.wowhead.com/forever/tooltip/<type>/<id>) is used, the
one Wowhead serves to third-party tooltip embeds. Wowhead's normal pages refuse scripted
clients, and this tool does not try to get round that.

Usage:  python3 tools/scrape/wowhead_tooltips.py [--data ForeverLeveling/data] [--out local/wowhead]
Resumable: IDs already in the output files are skipped.
"""
import argparse, html, json, pathlib, re, sys, threading, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from targets import targets

BASE = "https://nether.wowhead.com/forever/tooltip/%s/%d"
UA = "personal-tooltip-fetch/0.1 (python-urllib)"
WORKERS, DELAY = 3, 0.5          # about 5 requests per second in total

TAG = re.compile(r"<[^>]+>")
def text(s): return html.unescape(TAG.sub("", s)).strip()

def parse_quest(d):
    tip = d.get("tooltip", "")
    out = {"name": d.get("name")}
    tables = re.findall(r"<table>(.*?)</table>", tip, re.S)
    body = tables[1] if len(tables) > 1 else ""
    head, _, req = body.partition('<span class="q">Requirements:</span>')
    out["text"] = text(head.replace("<br />", "\n"))
    out["req"] = []
    for line in re.split(r"<br\s*/?>", req):
        line = text(line)
        if not line.startswith("- "): continue
        m = re.match(r"- (.*?)(?: x (\d+))?$", line)
        out["req"].append({"name": m.group(1), "count": int(m.group(2) or 1)})
    return out

def parse_map(d, out):
    m = d.get("map") or {}
    if m.get("zone"):
        out["zone"] = m["zone"]                      # AreaTable id
        out["coords"] = m.get("coords") or {}        # {floor: [[x, y], ...]}, 0-100
    return out

def parse_npc(d):
    out = {"name": d.get("name")}
    m = re.search(r"Level (\?\?|\d+)(?: - (\d+))?\s*([^<(]*?)\s*(?:\(([^)]*)\))?<", d.get("tooltip", ""))
    if m:
        lo = -1 if m.group(1) == "??" else int(m.group(1))
        out.update(minLevel=lo, maxLevel=int(m.group(2) or lo), type=m.group(3), rank=m.group(4))
    else:                                            # no level line: "Undead (Normal)"
        m = re.search(r"<td>([A-Za-z ]+) \((Normal|Elite|Rare|Rare Elite|Boss)\)</td>", d.get("tooltip", ""))
        if m: out.update(type=m.group(1), rank=m.group(2))
    return parse_map(d, out)

def parse_object(d):
    return parse_map(d, {"name": d.get("name")})

PARSE = {"quest": parse_quest, "npc": parse_npc, "object": parse_object}

def fetch(kind, i):
    req = urllib.request.Request(BASE % (kind, i), headers={"User-Agent": UA})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=30) as r:
                return json.loads(r.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            if e.code == 404: return None
            if e.code in (403, 429): raise      # told to stop: stop
            time.sleep(5 * (attempt + 1))
        except (OSError, json.JSONDecodeError):      # dropped connection, timeout, bad body
            time.sleep(5 * (attempt + 1))
    return "error"

def export_counts(out):
    """quest.jsonl -> quest_counts.tsv ("questId<TAB>count<TAB>name" per requirement), read by
    tools/import/import.lua --wowhead. scraped.txt holds the date of the newest fetch."""
    src = out / "quest.jsonl"
    if not src.exists(): return
    rows, n = [], 0
    for line in src.read_text(encoding="utf-8").splitlines():
        r = json.loads(line)
        if r.get("req"): n += 1
        for q in r.get("req") or []:
            name = " ".join(q["name"].split())           # no tabs or newlines inside a name
            if name: rows.append(f'{r["id"]}\t{q["count"]}\t{name}\n')
    (out / "quest_counts.tsv").write_text("".join(rows), encoding="utf-8")
    (out / "scraped.txt").write_text(time.strftime("%Y-%m-%d", time.gmtime(src.stat().st_mtime)) + "\n")
    print(f"exported {len(rows)} requirement lines for {n} quests to {out / 'quest_counts.tsv'}", flush=True)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default="ForeverLeveling/data")
    ap.add_argument("--out", default="local/wowhead")
    ap.add_argument("--export-only", action="store_true", help="rebuild quest_counts.tsv without fetching")
    a = ap.parse_args()
    out = pathlib.Path(a.out); out.mkdir(parents=True, exist_ok=True)
    if a.export_only: return export_counts(out)
    stop = threading.Event()
    for kind, ids in targets(a.data).items():
        path = out / f"{kind}.jsonl"
        done = set()
        if path.exists():
            done = {json.loads(l)["id"] for l in path.read_text().splitlines() if l}
        todo = [i for i in sorted(ids) if i not in done]
        print(f"{kind}: {len(ids)} targets, {len(done)} done, {len(todo)} to fetch", flush=True)
        lock, n = threading.Lock(), [0]
        with path.open("a") as fh:
            def work(i):
                if stop.is_set(): return
                try:
                    d = fetch(kind, i)
                except urllib.error.HTTPError as e:
                    stop.set(); print(f"stopping: HTTP {e.code} on {kind} {i}", flush=True); return
                if d == "error": return                      # left for the next run
                rec = {"id": i, "why": ids[i], "found": d is not None}
                if d is not None:
                    rec.update(PARSE[kind](d)); rec["raw"] = d
                with lock:
                    fh.write(json.dumps(rec, ensure_ascii=False) + "\n"); fh.flush()
                    n[0] += 1
                    if n[0] % 250 == 0: print(f"  {kind} {n[0]}/{len(todo)}", flush=True)
                time.sleep(DELAY)
            with ThreadPoolExecutor(WORKERS) as ex:
                list(ex.map(work, todo))
        if stop.is_set(): sys.exit(1)
    export_counts(out)

if __name__ == "__main__":
    main()
