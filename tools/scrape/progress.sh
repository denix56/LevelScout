#!/bin/sh
# Progress of the Wowhead tooltip scrape: lines written vs. targets.
cd "$(dirname "$0")/../.." || exit 1
t=0; d=0
for pair in quest:1602 npc:1328 object:132; do
  k=${pair%%:*}; n=${pair##*:}
  c=$( [ -f local/wowhead/$k.jsonl ] && wc -l < local/wowhead/$k.jsonl || echo 0 ); c=$((c))
  t=$((t+n)); d=$((d+c)); f=$((c*30/n))
  printf '%-7s [%-30s] %4d/%-4d %3d%%\n' "$k" "$(printf '%*s' "$f" '' | tr ' ' '#')" "$c" "$n" $((c*100/n))
done
f=$((d*30/t))
printf '%-7s [%-30s] %4d/%-4d %3d%%  ~%d min left\n' total "$(printf '%*s' "$f" '' | tr ' ' '#')" "$d" "$t" $((d*100/t)) $(( (t-d)/5/60 + 1 ))
