#!/usr/bin/env python3
"""Work out which IDs the Wowhead tooltip scrape should fetch.

Reads the generated data in ForeverLeveling/data and lists the records with gaps that
Wowhead's tooltip endpoint can fill:
  quests  - an objective count is unknown, or the quest is Forever-range (id >= 10000)
  npcs    - no spawn spots or no level, or referenced by a quest but missing from the data
  objects - no spawn spots, or referenced by a quest but missing from the data
"""
import re, sys, json, pathlib

ROW = re.compile(r'^\[(\d+)\]="(.*)",?$')

def load(path):
    out = {}
    for line in pathlib.Path(path).read_text(encoding="utf-8").splitlines():
        m = ROW.match(line)
        if m:
            out[int(m.group(1))] = m.group(2).split("|")
    return out

def refs(field):
    """'n12 o34 i56' -> [('n', 12), ...]"""
    return [(t[0], int(t[1:])) for t in field.split() if t[1:].isdigit()]

def targets(data_dir):
    quests = load(f"{data_dir}/Quests.lua")
    npcs = load(f"{data_dir}/Npcs.lua")
    objects = load(f"{data_dir}/Objects.lua")
    tq, tn, to = {}, {}, {}
    for qid, f in quests.items():
        why = []
        for kind, i in refs(f[12]) + refs(f[13]):
            if kind == "n" and i not in npcs: tn[i] = "missing"
            if kind == "o" and i not in objects: to[i] = "missing"
        for obj in filter(None, f[14].split(";")):
            head, count, src = (obj.split(":") + ["", ""])[:3]
            kind, ids = head[0], [int(x) for x in head[1:].split(",") if x.isdigit()]
            if kind in "coi" and not count:
                why.append("count")
            for i in ids:
                if kind == "c" and i not in npcs: tn[i] = "missing"
                if kind == "o" and i not in objects: to[i] = "missing"
        if qid >= 10000: why.append("forever")
        if why: tq[qid] = ",".join(sorted(set(why)))
    for i, f in npcs.items():
        why = []
        if not f[6]: why.append("spots")
        if f[1] in ("", "0"): why.append("level")
        if why: tn[i] = ",".join(why)
    for i, f in objects.items():
        if not f[1]: to[i] = "spots"
    return {"quest": tq, "npc": tn, "object": to}

if __name__ == "__main__":
    t = targets(sys.argv[1] if len(sys.argv) > 1 else "ForeverLeveling/data")
    for k, v in t.items():
        reasons = {}
        for r in v.values(): reasons[r] = reasons.get(r, 0) + 1
        print(k, len(v), reasons, file=sys.stderr)
    json.dump({k: {str(i): r for i, r in sorted(v.items())} for k, v in t.items()}, sys.stdout)
