# LevelScout planner, guidance and window

Written 2026-11-13. Describes what is built, where it departs from the original design and why,
and what has to be checked in game.

## Design review

The original design was reviewed for speed and for the quality of its results before the core
was written. These are the changes that came out of it.

| Design | Problem | What is built |
|---|---|---|
| Zone score = peak XP/hour over the first N steps | N is arbitrary, and one cheap turn-in can make a zone look great | The best XP/hour reachable by following the route and leaving at the best moment, judged on at least 60 minutes of play. The trip to the zone and a 2-minute switch cost are on the clock |
| Order by cheapest insertion (shortest route) | The goal is XP per hour, not distance; a short route can still be full of poor quests | Quests are added in order of XP per added second, each stop at its cheapest place. Quests that pay less than half of what the rest of the route earns per second are dropped and listed as "left out as slow", except a quest already taken (in the log and not failed, with its work or turn-in in the zone: `held`), which stays |
| Chain bonus: a share of the value of follow-ups | A guess where the real thing is available | Follow-up quests are planned for real: accepted after their prerequisite is turned in, with their own XP and time |
| Re-plan on every quest progress event | A kill quest updates the log on every kill | Events are debounced (0.5 s), plans are at least 2 s apart, and a log update re-plans only when progress really changed. Other zones are re-ranked at most every 45 s. While the route on screen is held, a step's plan rebuilds that route only and shows no bar; a ranking that is due follows in a plan of its own (see "The route is held") |
| Plan 5-8 zones on every change | Too much work for a change that only affects one zone | Only the shown zone is re-planned on progress, and while its route is held only that route is rebuilt (no fresh plan of the zone beside it). All shortlisted zones (up to 9, see "Which zones are offered") are re-planned on login, level-up, zone change, and when the ranking is older than 45 s; with a held route on screen, quietly, right after the route's own plan |
| Kill time = kills x cycle time | A camp of 5 mobs cannot be killed 20 times in a row | Kills beyond the camp's size wait for respawns (about 300 s per mob) |
| (not in the design) | Inserting stops one at a time can leave an accept for a later visit to the same NPC | After routing, every accept moves to the first visit of its place (within 40 yards), as far forward as its prerequisites allow. This never lengthens the route |
| (not in the design) | The shortest order is not always the best: batching turn-ins saves walking but pays out later | After routing, runs of up to three consecutive stops are moved together to shorten the route (this is what lets a work-and-turn-in pair move to where the giver is passed anyway). Each such move is kept unless it would cost more than 5% of the route's peak XP per hour: working a camp while you are there beats coming back for it |
| A zone's plan holds the zone's quests | A quest can send you into the next zone, where another quest starts in the very camp you are clearing (a letter on a table); it belongs to that other zone, so it was never considered | Quests that start within 80 yards of a stop the plan makes in another zone are added as candidates. The usual value check decides whether they stay |
| Stability threshold | Not specified | The shown order is rebuilt as it was (minus finished steps). A fresh plan replaces it only when it scores 5% better |
| Move-on with hysteresis | Not specified | Both choices are valued over the same hour: leaving now (an hour of the other zone, trip included) against staying (what is left here, then the other zone for the rest of the hour). Suggested when leaving is worth 20% more; the suggestion stays until that falls under 5%. A short remainder never triggers it by itself. Since stage 3 the banner follows the itinerary's start rates instead (see "Itinerary"); the one-hour rule is gone from the banner, `Zones.Gain` stays as the figure for the Zones tab without an itinerary |
| (not in the design) | A quest that ends in the next zone (a letter for its town, "report to") was planned by its first zone alone and left out as slow, even when the itinerary went on to that very zone | The itinerary takes it along: accepted in the first zone's route, finished in the next (see "Quests across a zone border") |
| (not in the design) | Each zone's route was planned for that zone alone, so the first zone's route could end on its far side, and a quest near the border that paid too little in either zone alone was left out even when the path passed it | The last part of the first zone's route, the trip and the first part of the next zone's are planned as one route over both zones' quests (see "The way across a zone border, planned together") |

**Speed, measured** on the real data in standalone Lua 5.1 (`tests/sim.lua`): planning all
shortlisted zones takes 30-190 ms of CPU in total, and the longest stretch without a yield point
is 1-4 ms. In game the work is cut into 4 ms slices per frame, so a full re-rank spreads over
roughly 10-50 frames. In-game Lua speed is not measured yet.

**Result quality** has only been judged by reading simulated plans (level 2 Northshire, level 7
Elwynn, level 12 Westfall, level 22 Barrens, levels 34-58). They read like sensible routes: hub
pickups first, shared camps merged, turn-ins batched. It has not been compared against a
leveling guide or against play.

## Search (stage 1 of the better-planner work)

A fresh plan is built in five steps. A kept plan (the order on screen, minus finished steps) skips 2, 4 and 5.

1. **Build**: quests are added one at a time, best XP per added second first, each stop at its cheapest place.
2. **Search** (`Planner.SEARCH_ITERATIONS`, 120 rounds): each round takes 2 to 8 quests out of the route and puts them back.
   - What is taken out: any quests, quests close to each other, the quests that pay least, or everything on one stretch of the route. Follow-ups leave with their prerequisite, and so does a quest the removal leaves before the level it needs (see "Search loop").
   - Putting back uses **regret insertion**: a quest that would lose much if its best place were taken goes first. Three strengths (none, 1, 2.5) are tried.
   - A quest goes back only if it pays at least half the route's rate (the same bar as the "left out as slow" rule). A quest already finished in the log always goes back, and so does a quest already taken (in the log, not failed) whose work or turn-in is in the zone (`held`; in a dungeon's plan, a quest of that dungeon; not in the way across a border or a class quest plan). A quest in the log with nothing to do in the zone (a turn-in carried from elsewhere) is weighed as before.
   - The ways of taking out and putting back are chosen by how well each has worked so far.
   - A round is kept when the route is worth more. Early rounds are also kept when it is worth up to 1.5% less (`SEARCH_TEMPERATURE`); the allowance shrinks to nothing by the last round.
   - "Worth" is the peak XP per hour, plus 15% of the route's surplus: all its XP, less its time valued at half the peak rate.
3. **Drop and tidy**, as before: slow quests are dropped (never a `held` one), accepts are batched, runs of up to three stops are moved.
4. **Exact windows** (`Planner.EXACT_WINDOW`, 8 stops): each stretch of 8 stops in a row is put in its best possible order, found by trying every valid order through a table of "stops visited, last stop" states. Two orders are produced (quickest through the stretch; best rate soonest, then quickest finish) and the one that makes the route worth most is kept. The window slides on by 4 stops.

5. **Searched against not searched**: the search maximises "worth" before step 3, and step 3 can undo part of that. So the route as it was before the search goes through steps 3 and 4 as well, and the plan with the higher score (XP per hour leaving at the best moment) is returned. A searched plan is therefore never worse than the same planner without the search. This costs one more tidy-up per zone.

Not searched: dungeon plans (one run with its lead-up). No beam search was built: the sliding window covers routes of any length.

The search uses its own random numbers, seeded from the zone, the level and the number of quests, so the same situation always gives the same plan. Before this work the planner did not have that property: quests were walked in memory order, and plans for identical input differed by up to 9%. Quests are now always walked by id. The stream is one sequence (`Search.STREAM = "sequential"`); `"rounds"` (bench `CRN=1`, see "How a change is judged") gives each round its own.

### Nearby insertion places

`Planner.NEAR_K` (default `nil` = off = today's exact scan). When set, `R:best` does not try every place the order rules allow, only: the range's edges (`lo`, `hi`), the place right after the start, and both sides of each of the stop's K nearest stops that are in the route (the stops are ranked once per stop by straight-line `Geo.Dist`, other continents last, ties by creation number; the list is cached in `r.nbr` and rebuilt when more stops have been made). The "second best" for the regret is the second best among the candidates. `R:improve` uses the same rule for a moved run (neighbours of its first and last stop; `Planner.NEAR_IMPROVE = false` turns that part off). Routes of at most 2K + 2 stops are scanned fully. With K off or huge the plans are byte-identical to before. The work counter counts evaluated places plus list walk steps, so equal-work comparisons give a cheaper trial more rounds.

Measured (8 characters, 3 salts, CPU ms = min of 2 runs, machine shared so about +-10% noise per figure): base 1017 ms/char, mean zone +7.7%, worst 0.0%, itinerary 41193 XP. K=6: 715 ms (-30%), mean +8.8%, worst -1.9%, itin 40626. K=10: 762 ms, +7.5%, worst -1.8%, itin 39300. K=16: 815 ms, +7.6%, worst -4.4%, itin 40971. K=24: 856 ms (-16%), +7.7%, worst 0.0%, itin 40582. Equal work (x0.5 / x1 / x2 of base's work), mean zone (worst): base +6.7 / +7.4 / +8.6 (0.0 each); K=6 +7.3 (-2.6) / +8.3 (-3.5) / +9.0 (-2.3); K=24 +6.7 (-0.5) / +7.3 (-0.3) / +8.7 (0.0). With K applied everywhere it is faster per plan but some zones get a little worse (worst zone below 0, because the greedy route and the unsearched comparison route in `finish` are also built with nearby places only) and itinerary XP drops about 1.5%.

`Planner.NEAR_SCOPE` ("search", the default, or "all" = the behaviour measured above) says where K applies. With "search" the nearby rule is used only for the repair after each removal inside the search's rounds (Search.Run's `sc.fill`; the Planner wrapper sets `r.nearK` for the duration of that call and clears it afterwards, also on an error); `R:nearCandidates` reads `r.nearK`. The initial fill, the warm-start rebuild and its repair, the tidy-up `improve` and everything in `finish` try every place, so the unsearched comparison route equals the plan with K off and "never worse than no search" holds again. With K off the plans are byte-identical to before (step dump of the 8 bench characters).

Measured, scope "search" (8 characters, 3 salts, CPU = min of 3 runs, shared machine, about +-10%): base 983 ms/char, mean zone +7.7%, worst 0.0%, top +9.8%, work 3592k, itinerary 41193 XP. K=6: 728 ms (-26%), +8.1%, 0.0%, +10.2%, 3372k, itin 39975 (-3.0%). K=10: 799 ms (-19%), +8.1%, 0.0%, +11.1%, 3598k, itin 40576 (-1.5%). K=16: 829 ms (-16%), +7.9%, 0.0%, +10.2%, 3833k, itin 40777 (-1.0%). K=6 scope "all": 685 ms, +8.8%, -1.9%, +11.4%, itin 40626. K=6 with `NEAR_IMPROVE = false` (no effect on the plans in "search" scope, since the tidy-up improve is outside the rounds): 688 ms, identical scores. The worst zone is fixed (0.0% for all 8 characters) and the mean zone holds, but itinerary XP still drops 1.0 to 3.0%, more than the 0.5% bar, so `NEAR_K` stays `nil` (off).

### Objective and polish

`core/Objective.lua` and the route object in `core/Planner.lua`.

**Caches (`Planner.VALUE_CACHE`, on).** A pure speed-up: the plans are byte-identical (a step dump of the 8 bench characters matches). Each stop remembers its seconds, XP and kills per level reached (cleared when its reqs change); `R:profile()` is kept for the route's version, with the profile of the route a trial started from held apart, because a taken-back trial leaves the route exactly as it was and gets its version back (versions are never reused for another route); `gateIndex` halves instead of scanning; `R:best` reads the travel memo in place; `Travel:NearestNodes` is remembered per location. Together: about 23% less CPU, 9% less counted work.

**Dinkelbach (`Objective.MODE = "dinkelbach"`, off).** Rounds are judged by the XP a route makes over what rate R would have made in the same time, plus the tail term, reported as R + F/H so the loop's relative margins work unchanged. R is the best true score found, raised every `Objective.EPOCH` rounds. The loop's best route is still chosen by today's worth, and finish() compares today's scores.

**Polish (`Objective.POLISH`, off).** After a repair, short runs of the stops the repair placed (and neighbours) are moved a few places (`R:shift`, `R:runBounds`), each try re-working only the changed stretch (`ev:commit`, `ev:evalFrom`; with Dinkelbach the rest of the route is read from the reference once it is the same stops shifted in time). Draws no random numbers, calls the checkpoint, leaves a route that already has a stop before its level alone.

Measured (5 salts, equal work, mean zone vs the old planner): at x0.5 / x1 / x2 of base's search work, base +6.9 / +7.3 / +8.3; Dinkelbach +6.9 / +7.6 / +8.4 (worst zone -1.2% at x0.5); polish +6.6 / +7.3 / +8.1; both +7.0 / +7.9 / +8.5 (worst -1.5% at x0.5). The standard error of a mean is about 0.15 to 0.25, so none of this clears the noise bar; polish costs about 25% more work per round.

### Search loop: stopping, removals, acceptance

`core/Search.lua` holds the loop: rounds, ways of taking quests out, three regret strengths, adaptive weights, acceptance. Everything below is a setting on `ns.Search` (`IMPROVE_GATES` is on `ns.Planner`). Only `OUTSIDERS` and the fix for quests before their level (`MEND_GATES`, `IMPROVE_GATES`) are on by default; the numbers behind the defaults are under "Defaults chosen" below, the fix's in its own bullet.

- Early stop: `STALL_ROUNDS` (stop after that many rounds without a new best), not before `MIN_ROUNDS`, or `STALL_FROM` of the rounds; a search that started from an earlier plan uses `STALL_ROUNDS_WARM` / `MIN_ROUNDS_WARM`. The result says `stopped`.
- More removals (`EXTRA_OPS`): "a whole quest chain", "everything at one camp", "the longest detours", and with `"all"` "everything at one place". Weights are saved by operator name, so saved weights stay valid when operators are added or switched off.
- Acceptance (`ACCEPT`): "anneal" (today) or "rrt" (a round is kept when within `RRT_MARGIN` of the best; no schedule, which suits a search that may stop early). `Search.Accept` is the pure rule. `RESTART_AFTER`: go back to the best route after that many rounds without a new best; the debug view says so on that round.
- Saved weights are blended: `w = max(0.05, WEIGHT_CARRY * saved + (1 - WEIGHT_CARRY))`.
- `OUTSIDERS = "once"`: in a search round's repair, quests that were already out before the round's removal are tried only on the first pass of the repair (Planner's `fill` takes the set of quests just taken out as a fourth argument).
- `OUTSIDERS = "contested"`: as "once", but a quest out of the route that was in at least `CONTESTED_SHARE` (0.25) of the routes kept so far ((times in + 1) / (routes kept + 2); the start route and every round not rejected) is tried on every pass of the repair, like the quests the round took out. A quest the search keeps taking in and out gets a fair chance to come back once the repair has changed the route; one never in drops out of this after three kept routes. (p (1 - p) is not used: an outsider that was in nine routes of ten is the one most worth trying.)
- Quests before their level (`MEND_GATES`, and `Planner.IMPROVE_GATES` for the route the search starts from; both on). A quest for a later level may be placed only where the route has reached that level (`R:bounds`), but only the stops being placed are checked. A removal takes XP out of the route, so the level-up comes later, and a quest for that level that stayed in can end up before it. The repair puts back only what pays (the price floor parks the rest), so it restored the level-up in about a fifth of those rounds. The others scored 0 (`R:score`) and were undone: 16% of all rounds and 29% of their work (8 characters, salts 0-4), and 104 of 120 rounds in the worst zone. These zeros are real: `R:score`, `R:profile` (read by `bounds`, `gateIndex` and `brokenGate`) and `R:prefix` count levels the same way. With `MEND_GATES`, right after the removal every quest left before its level goes out too (`Search.MendGates`: `R:brokenGate` until none is left, through the planner's `takeOut`, so its follow-ups go with it). It then counts as taken out by the round, so with `OUTSIDERS` it is tried on every pass of the repair. It is not the removal's choice: it is not in `S.picked`, so the per-quest credit and `ARM_STATS` leave it out. The debug view's round says how many went out for a level. Cost: one level profile per round in a zone with such quests (nothing elsewhere), and more for the repair to put back. Since then the repair has not left a quest before its level (0 of 161,400 rounds measured). An insertion only adds XP ahead of the stops after it, so the first level-up never comes later. In theory it can push a quest two or three levels on past its level, because stops after an earlier level-up pay less; such a round scores 0 and is undone, as before.
  `IMPROVE_GATES`: the `improve` before the search (and the warm start's) has no guard, and it checked only the moved stops' own levels. Moving a turn-in later, past a quest for the next level, broke the start route of 7 of the 25 searches that had such quests: the start read 0 XP/h, and the route without the search lost the quest to "later". An unguarded `improve` now takes such a move back; the tidy-up's guarded one already did, through its floor. It is meant to go with `MEND_GATES`: on its own it left a start route whose gated quest most removals then broke (33 of 40 rounds at 0 in one zone). With both off the plans are byte-identical to before. In a zone with no quest for a later level they are byte-identical with both on too, work included.
  `TIDY_GATES`: the tidy-up's guard holds on to the score the route has when the tidy-up starts. A route with a quest before its level scores 0, so when dropping slow quests left one there, every later move of the tidy-up passed the guard. The quest now waits first, and the tidy-up starts from a route with every quest after its level. Unsearched plans: Goldshire 8,980 to 10,055 XP/h; Westfall for a level 12 warrior 9,667 to 10,330 with the same quests; Goldshire on the old data (0.60.4) 8,628 to 9,549. Not benchmarked.
  Measured with a scratch replica of the bench's measure (`Zones.Rank`, then `Zones.Itinerary`, the bench's characters, statistics from `tests/benchstats.lua`), both against neither:
  - Rounds at 0: from 16.2% to none.
  - Rounds that improved the current route: from 12.4% to 13.3%.
  - Zone score: +1.2% on average; 14 of the 53 ranked zones changed, from -0.2% to +14.4% (mean over salts per zone).
  - Itinerary: +1.3% (SE 0.9, bar 2.1). With 16 characters +1.4% (SE 0.7, bar 1.5); with common random numbers +0.9% (SE 0.5, bar 1.1). Each reads "no clear difference", and no character is harmed.
  - Work: +3.0% (16 characters: +3.8%).
  - `MEND_GATES` alone: itinerary +1.3%, zone score +1.0%. `IMPROVE_GATES` alone: +0.4% and 0.0%.
  - Taking the quests out after the `improve` and filling again, instead of refusing the move, measured no better (+0.8%).

  Judged by `tests/bench.lua` (8 characters, `SALTS="0 1 2 3 4"`, the nine-zone shortlist, itinerary XP, PAIRED BY CHARACTER; base had both on, `SET="nofix:Search.MEND_GATES=false,Planner.IMPROVE_GATES=false;nomend:Search.MEND_GATES=false;noimprove:Planner.IMPROVE_GATES=false"`, run once as is and once with `CRN=1`; the verdicts below with the fix as the change, worked out from `RAW=`):

  | Change | Shipped stream | `CRN=1` |
  |---|---|---|
  | both, against neither | +1.71% (SE 1.13, bar 2.67), no clear difference | +1.82% (SE 0.53, bar 1.26), better |
  | `MEND_GATES` alone, against neither | +1.62% (SE 1.09, bar 2.57), no clear difference | +2.52% (SE 0.75, bar 1.77), better |
  | `IMPROVE_GATES` on top of `MEND_GATES` | +0.11% (SE 0.14, bar 0.33), no clear difference | -0.64% (SE 0.36, bar 0.85), worse: Redridge's character -2.7% |

  Zone score against the unsearched plan: +7.5% with both, +6.2% to +6.5% with neither. No character is harmed by `MEND_GATES`, which carries the gain. `IMPROVE_GATES` on top of it is not settled: no gain on the shipped stream, and with `CRN=1` the guard flagged one character (Redridge's level 22 paladin, -2.7%: 0, -0.5, -3.7, -7.3 and -1.8% over the salts). The same character gained +4.4, +2.6, +8.7, -15.2 and +0.3% on the shipped stream, and at salt 0 its Wetlands plan scores 20,439 XP/h with it against 18,379 without, which takes its itinerary from one zone to two (the real-data itinerary tests need two). Both stay on: the start route and the unsearched route keep every quest after its level, and the evidence against it is one borderline guard in one of two runs.
- "The quests worth moving" (`EXTRA_OPS` with `credit`; several in the bench as `chain+camp+credit`): every round, the quests its removal chose (not the follow-ups that went with them) are evidence about each quest's chance that taking it out lets a round improve the current route ("best" or "better"). Noisy-or: a round that did not improve is a failure for each chosen quest; one that did is shared by how likely each was to have made it, theta_q / (1 - prod(1 - theta_j)), the rest of its round a failure. Prior: `QUEST_PRIOR` (0.5) successes at the rate of all quests so far (one in twenty before any evidence); evidence fades by `QUEST_DISCOUNT` (0.99) a round. The removal draws k quests one by one in proportion to their posterior mean (k draws; without evidence it is "any quests" without repeats). The evidence is saved with the plan (`weights.quests`, "id:s:f" in thousandths, by quest id), halved like the weights (`WEIGHT_CARRY`) and travels with the warm start, so it is dropped every fifth plan with it. Its weight is saved only while it is in use.
- `BANDIT`: `false` (the adaptive weights), `"uniform"` (all removals and strengths alike: what choosing is worth at all), `"beta"`. With "beta" each removal and each regret strength (two sets, drawn independently, so each strength is measured over the same mix of removals) keeps counts, fading by `BANDIT_DISCOUNT` (0.98) a round, of rounds that improved the current route, did not, and their work. Prior: `BANDIT_PRIOR` (2) rounds at the success rate of all rounds so far, plus `BANDIT_PRIORS` (fitted counts, optional). Value: posterior mean / (mean work / mean work of all)^`BANDIT_COST` (1 per work unit, 0 per round). Each arm is drawn with weight = its chance of beating the leader (normal approximation, Phi(z) ~ 1 / (1 + e^(-1.702 z)); the leader 0.5): one draw per choice as before. The old weights are worked out alongside and saved too, so a plan made under either loads under the other; old weights load as 5 x `WEIGHT_CARRY` rounds at a success rate of (w - 0.1) / 1.2 (within 1% and 99%).
- `ARM_STATS` (bench `ARMS=1`): per removal and strength, the rounds, their outcomes, their work and the quests taken out (`plan.search.arms`); the plan is unchanged.
- None of these is measured. Simulated on made-up numbers, not the planner: "beta" improved the route in a few percent more rounds than "uniform" (the weights: about 1%), and per-quest credit raised the share of its picks going to quests 7.5 times as useful as the rest from 16.7% to 18-20% in 120 rounds. Both are expected to stay inside the bench's noise. The bench has no plan memory, so the carried per-quest evidence is not measured by it.

### Plan memory: reuse and warm start

(`core/Memory.lua`, `Zones.PlanZone/Rank/Itinerary`, the warm block in `Planner.Plan`.)

Reuse: with a memory (Engine only), Rank hands out another zone's earlier plan while the discrete inputs are equal (level, side, class, race, flight paths, group, XP bonus, capacity, the elite and escort options, planner settings, start cell, quests the plan read incl. ignored), XP and rested pool moved under 10% of a level, learned figures under 2% (step-model weights 0.02), and the plan is under `Zones.REUSE_MAX_AGE` (300 s) old. The home zone is always planned. `Memory.Reusable` says why not (z.why).

Warm start: a zone's search starts from the route the previous search of it ended on (`plan.searchOrder`), rebuilt, repaired with the usual price floor, kept when worth >= the greedy route, then at most `Planner.WARM_ROUNDS` rounds. Every 5th plan of a zone is cold (`Zones.REFRESH_EVERY`). The itinerary re-plans later zones warm from their ranked plans (`Zones.ITINERARY_WARM`), with 40 rounds (`Zones.ITINERARY_ROUNDS`). A quick re-plan of the shown zone is cold (`Zones.WARM_SHOWN`). Without a memory nothing changes. Sequence bench: `tests/bench_replan.lua`.

Sequence bench (8 characters, re-plans 45 or 120 s of play apart): reuse cut the ranking work by 28% to 42%, but reused zones were 1.1% to 2.7% off a fresh plan on average (up to 31%), and the best-ranked zone differed from a fresh ranking in 14% to 21% of steps. That misses the keep rule (under 1%, 95% agreement), so reuse is off; part of the difference is the search's own noise, which was not measured separately. Zones planned warm in a ranking scored 0.4% to 0.6% above cold ones. A warm quick re-plan of the shown zone scored 0.6% to 1.6% below a cold one (worst case -12%), so the shown zone is re-planned cold. A quest-starting item in the bags is part of the reuse key.

### Racing the ranking (`Zones.RACE`)

Tried on research/race-multistart (commit fa62c53): successive halving. Every zone was planned with a few rounds, then the best by `plan.score` were re-planned warm from their own order and the better plan of each zone was kept. Measured on the itinerary (3 salts, paired against base): six variants, from -0.2% to -2.2%, all "worse"; work went up in most. Why it failed: (1) it moved rounds instead of saving them, but the itinerary uses the top five zones, and cutting zones 3 to 5 to 20 to 40 rounds cost XP (the score does not tell which of the five the itinerary uses); (2) the second phase was a new search, not a continuation (a greedy rebuild, full temperature again, a new seed), so every leader's plan changed at random and the pairing was lost; (3) doubling a zone's search is worth only about 1 point of zone score. The research branch is not merged.

A zone's search is wasted when the zone cannot reach the top five whatever the search finds. The dry run (`RACE_DRY=1`) measures this from base's own runs: the gain of the search over the unsearched plan, the share of ranking work a skip rule would save, and the zones it would wrongly skip. Plans carry `plainScore` (the unsearched plan's score) and `searchSpent` (work of the warm start, search and tidy-up); `Search.CURVE` keeps the best worth by round. None of this changes a plan. Expected saving before measuring: about 5% of ranking work (0-15%), because the top five are kept and low levels have nothing to skip. Racing (`Zones.RACE`) is built only if the dry run shows at least 10% saved with no zone wrongly skipped (`CHARS=all`, 5 salts); it is not built yet.

### How a change is judged

One measure decides: the XP actually earned over the itinerary's horizon (`Zones.HORIZON`), compared PAIRED against base. `tests/bench.lua` runs every config on the same characters (`CHARS`: the eight below; `2` a held-out eight; `all` both) and the same salts (`SALTS`, `Search.SEED_SALT`), and takes for every (character, salt) pair the % difference to base on that character and salt.

The salts of one character are not independent: a character whose zones suit a change gains on every salt. The block "PAIRED BY CHARACTER" decides. It shows each character's mean difference over its salts; the mean of those C means; its standard error from the C means (sd / sqrt(C)); and the bar t x SE, with t the Student t value for C - 1 degrees of freedom (2.36 for 8 characters, 2.13 for 16; two-sided 5%, `ALPHA`). The old figure, sd / sqrt(characters x salts), treated salts as independent and was too small whenever characters differ.

Verdict versus base:

- "identical": every pair has the same XP (a pure speed-up).
- "better": the mean is above the bar and no character is harmed by more than 1%.
- "worse": the mean is below minus the bar, or a character is harmed by more than 2%.
- "no clear difference": otherwise.

A character counts as harmed by more than h% when its mean is below -h and also below zero beyond its own noise: mean + g x sqrt(within-character variance / its salts) < 0. The variance is pooled over the characters; g is the one-sided t value with the 5% shared out over the characters (and looks). With one salt per character the old point rule is used. Before, a character mean below -2% made a change "worse". For a change to the search, one pair differs from base by about 10% either way (the itinerary picks other zones), so a character's mean over 3 salts swings by about 6%. Every such change came out "worse" whatever it did: the six racing and four multi-start variants of research/race-multistart, the one at +0.9% included.

Under each config the bench also prints:

- the variance of the mean split into a characters part and a salts part, with the SE for twice the salts and twice the characters (when the characters part dominates, more salts do not help; `CHARS=all` does);
- the salt-to-salt noise of base and of the config within a character, and their correlation (see "Common random numbers");
- how many salts, or characters, it takes to detect `POWER_DELTA` (0.5) points with 80% power, from the variances seen.

The old headline (mean over pairs, sd / sqrt(n), the old verdict) is still printed, and the old rule's verdict is the new block's last column. The statistics are in `tests/benchstats.lua` (pure Lua, tested in `tests/test_benchstats.lua`).

Past verdicts: the decisions in this document (NEAR_K, record-to-record, the surplus goal, the defaults) were made on bars on totals and stand. Of the research verdicts, the "worse" of search changes came from the character rule and would now read "no clear difference" (none would be kept either way). research/topk-refine's "better" (REFINE_TOP=5, +2.15, SE 0.95) recomputed from its per-character figures stays "better" by a thinner margin (about +2.0 against a bar of about 1.7). Not exact: the per-pair figures were not kept. `RAW=file` keeps every run's figures from now on.

**Common random numbers** (`Search.STREAM`, bench `CRN=1`). The search's random numbers are one sequence, and a round takes a varying number of them, so two configs that differ in one round draw unrelated numbers in every later round. With `"rounds"`, round t draws from its own sequence starting at R_t = R_(t-1) x 48271 mod (2^31 - 1), with R_0 the search's seed (salt included): what round t draws depends only on the seed and t. This is exact in doubles, and no two rounds up to 200,000 share a draw. Polish, Dinkelbach epochs and restarts draw no numbers. The default stays `"sequential"`: every plan and every figure here stand. A stream is only another replicate of the same search, as a salt is, so a change measured with `CRN=1` carries over. `CRN=1` applies to every config, base included; absolute XP then differs from the figures here, paired differences do not. Var(A - B) = sA^2 + sB^2 - 2 rho sA sB: the correlation line shows whether it helps (not measured yet). Calibration run: `SET="aa:Search.STREAM=rounds"` compares two equally good searches and should read "no clear difference".

**Sequential runs** (`SEQ=1`; `LOOKS="3"`; `SALTS` then "0 1 2 3 4 5"; `SE_TARGET=0.2`). Salts are run in steps, with a look at each count in `LOOKS` and at the last. A config is settled when its verdict is better, worse or identical, or its SE is under `SE_TARGET` ("no clear difference"). The run stops when every config is settled. Each look tests at ALPHA / looks (Bonferroni), so for each config the chance that a change with no effect is called better or worse at any look stays under ALPHA, however the looks are correlated. Stopping on a small SE or at the last look claims nothing. The price of two looks with 8 characters is a bar of 2.84 SE instead of 2.36. The error is per config: with m configs set ALPHA = 0.05/m, or take a "better" as a screen to confirm on `CHARS=2`.

A change is kept when its PAIRED BY CHARACTER verdict is "better" on `SALTS="0 1 2 3 4"` (or settled "better" with `SEQ=1`), the planner's guarantees hold (the searched plan is never below the unsearched one), and planning yields cleanly (the yields test). A pure speed-up is kept when the verdict is "identical". CPU time is indicative only (a shared machine); work units are exact.

### Defaults chosen (all streams merged)

`ONLYSET=1 SALTS="0 1 2" ITIN=1 tests/bench.lua`, mean of three seeds, against the old planner:

| Settings | Mean zone | Worst | Best-ranked | Work per character | CPU per character | Itinerary XP | Itinerary time |
|---|---|---|---|---|---|---|---|
| Before this work (anneal, no outsiders rule, itinerary cold at 120 rounds) | +7.5% | 0.0% | +9.0% | 4038k | 1146 ms | 40,819 | 92 ms |
| Chosen: outsiders once, caches, itinerary warm at 40 rounds | +7.7% | 0.0% | +9.8% | 3592k | 967 ms | 41,193 | 61 ms |
| Chosen + record-to-record (0.5%) | +8.0% | 0.0% | +10.2% | 3630k | 985 ms | 40,044 | 63 ms |
| Chosen + record-to-record + Dinkelbach + polish | +7.4% | 0.0% | +9.5% | 3922k | 1127 ms | 40,209 | 71 ms |

- Kept: the caches (identical plans), "outsiders once", warm itinerary re-plans at 40 rounds (40,044 / 40,084 / 40,116 XP for warm 40 / warm 120 / cold 120 rounds with record-to-record on: the same within 0.2%).
- Record-to-record acceptance is off: it raised the zone scores a little but took 1 to 2% off the itinerary's XP (on its own 1.2%, against 0.4% for "outsiders once").
- Off: Dinkelbach and polish (no gain, and worse combined), early stop (loses 0.5 to 0.9 points), extra removals (worse at equal work), restarts (one zone below the unsearched route at half the work), reuse (see above).
- The standard errors are 0.2 to 0.45 points, so differences under about half a point are not settled.


### Goal: surplus over the next-best option

`Planner.GOAL` ("rate", the default, or "surplus"). Today's goal ("rate") values a zone's route by its best "XP so far / time so far" over leaving points, with time floored at one hour. It has an arbitrary floor, ignores what else the player could do, and disagrees with the 2-hour itinerary (three changes raised zone scores and lowered itinerary XP). "surplus" is the marginal value theorem: stay while the route pays more than the alternative.

- **R**, XP per second to be had elsewhere, times `Planner.ALT_SHARE` (1.0). It is the best zone's today's score (`plan.score / 3600`, one-hour floor). Sources in order: `ctx.altRate` set by the caller (tests, bench); the Engine passes the last full ranking's best score (`Zones.AltScore`, kept as `plan.todayScore` under this goal) as `state.altRate`; otherwise `Zones.Rank` runs `Zones.Bootstrap`: every shortlisted zone planned once under "rate" with no search (memory untouched), best score / 3600, stored in `ctx.altRate` (and `ctx.bootstrapWork`). The itinerary re-plans later zones with the same R. `Planner.Plan` called without any R uses the greedy route's own score.
- **Value** of leaving after stop k: V(k) = XP(k) - R * (overhead + T(k)); leaving before the first stop is V = -R * overhead. `R:surplus` computes the max over the route (level-ups, rested pool and gates as in `R:score`; a stop before its level is broken). `plan.value` is the best of those, `plan.peak` the argmax over the steps, `plan.stay` is set when staying put is better, `plan.bestValue` is the best V over the steps even then, `plan.tailStart` is after the peak. `plan.rate` and `plan.score` are XP per hour up to the peak (no floor): what the window shows. Deviation: when staying put wins, `peak` is still a step (the argmax over steps, usually the first), never 0.
- **Search**: `Objective` mode "surplus" (automatic when the route has a goal R): the round's number is R + V / MIN_HORIZON, so the relative margins work (`ev:scale` = max(|ref|, R)). The best route is kept by the same number; `finish()` compares searched against unsearched by `plan.value`; the warm-start check, the exact windows and the tidy-up's guards use it too (the guard keeps `SCORE_GIVE` of V in XP; guarding R + V/H let the tidy-up throw the whole surplus away). Polish is not built for it (skipped). `Zones.Rank` sorts by value, then best value, then score, then map (zones below staying put tie on value).
- **Under "rate"** nothing changes: a step dump of the 8 bench characters (all zones, steps, times, XP, work, itinerary XP) is byte-identical to main.
- **Cost**: the bootstrap is one unsearched plan per zone: about 0.9M work units and 300 to 550 ms per character (a fifth of a ranking, +25% work).

Measured (`ONLYSET=1 ITIN=1 SALTS="0 1 2" REPEAT=2`, 8 characters, summed over characters, mean of 3 salts; the "mean zone" column of the bench compares `plan.score`, which changes meaning, so it is not a judge; the XP columns follow the best-ranked zone's route for 60 / 120 minutes, stopping mid-step pro rata, and the itinerary):

| Setting | XP 60 min | XP 120 min | Itinerary XP | Worst character (any of the three) | Best zone differs from rate | Work/char | CPU/char |
|---|---|---|---|---|---|---|---|
| rate (main) | 134,012 | 283,605 | 329,540 | - | - | 3592k | 2749 ms |
| surplus, ALT_SHARE 1.0 | 149,074 (+11.2%) | 272,384 (-4.0%) | 305,176 (-7.4%) | -43% | 7 of 24 | 4419k | 3284 ms |
| surplus, 0.9 | 144,357 (+7.7%) | 289,870 (+2.2%) | 323,369 (-1.9%) | -17.5% | 4 of 24 | 4435k | 2445 ms |
| surplus, 1.1 | 126,951 (-5.3%) | 249,054 (-12.2%) | 317,157 (-3.8%) | -28.5% | 10 of 24 | 4413k | 2901 ms |

CPU is noisy (shared machine, the test suite ran during part of it; ms/kwork varied from 0.37 to 0.77 between rows), work is exact. Per-character figures swing by 20% either way (the best zone is often a short dungeon run that ends before 120 minutes, which the 120-minute measure counts as it is).

Decision: the bar (itinerary XP within 0.3%, top-zone 60/120-minute XP not lower, worst character at most 1% lower) is missed by a wide margin, so `Planner.GOAL` stays "rate". Zones below R, which is most of them (R is the best zone's own unsearched score), all read "stay put" and the search gets a flat signal for them; the itinerary then lost 2 to 7% of its XP.

Faster settings retested under "surplus" (against the surplus row: itinerary 305,176 XP, 4419k work): `NEAR_K = 10` (scope "search"): 320,615 XP (+5.1%), 4459k work, 2420 ms; `Search.ACCEPT = "rrt"`, `RRT_MARGIN = 0.005`: 307,585 XP (+0.8%), 4412k work, 1628 ms (-50%, the same machine-load caveat). Against the 0.5% bar both are within or above the goal's own baseline, but the baseline itself is noisy per character (+-20%), so this is not a result to act on; the worst zone is not below the unsearched route for any setting (`finish` compares by value; tested). Neither is turned on.

### Measured (`tests/bench.lua`)

Eight imagined characters (levels 7 to 42, both sides), every shortlisted zone planned from scratch with all flight paths known. Score is XP per hour leaving at the best moment.

| Settings | Mean zone | Worst zone | Best-ranked zone | CPU per character |
|---|---|---|---|---|
| Before (no search) | 0% | 0% | 0% | about 0.25 s |
| Search, 120 rounds, no exact windows | +6.7% | 0.0% | +9.1% | about 1.2 s |
| Search, 120 rounds, exact windows | +7.4% | 0.0% | +9.6% | about 1.2 s |

- Part of the gain is a better order with the same quests, and part is leaving out more slow quests, which shortens the route.
- No zone ends lower than before. Until step 5 was added, one zone ended about 2% lower (the two search rows read +6.6% / -2.3% / +9.1% and +7.3% / -1.8% / +9.4%).
- With exact windows the comparison in step 5 is against the unsearched route with exact windows, not against the "before" row, so "never below before" is measured there, not guaranteed. Without exact windows it is guaranteed.
- The 300-round and 1500-round rows of the earlier table (+9% and +11% mean) were measured before stage 2 and have not been run again.
- CPU times were measured on a busy machine and vary by a factor of two between runs.

Run it with `.tools/bin/lua5.1 tests/bench.lua` (`VERBOSE=1` for a line per zone, `ROUNDS="40 300"` to compare search lengths, `REF=1500` for a reference run, `CHARS=2` or `CHARS=all` for other characters, `CRN=1` for common random numbers, `SEQ=1` to add salts until settled, `RAW=file` for every run's figures, `RACE_DRY=1` for the racing dry run, `ARMS=1` for the per-removal statistics). To run only some tests: `./run_tests.sh "planner search"`.

## Level-ups along the route (stage 2)

The route is valued level by level instead of at today's level throughout (`Planner.LEVELS_AHEAD`, 3 level-ups; 0 switches it off).

- **When a level is reached**: the XP still needed comes from the game (`UnitXP`, `UnitXPMax`). Later levels use the classic XP table, scaled by how the game's figure for the current level compares with it. Nothing levels up at the level cap.
- **After a level-up**: kills are valued at the new level (less XP per kill, quicker kills) and a quest that has fallen six or more levels below pays less.
- **Quests for a later level**: a quest that needs a level the route reaches (its own minimum level, a red quest whether you have taken it or not, mobs that are too strong today, or red mobs where it is done) is built as it will be at that level and may be placed only after that level-up. Before, it was only listed under "later".
- **If the level-up moves**: dropping or moving stops can push a level-up back. A quest left before the level it needs is taken out again and listed under "later". In the search, a round takes such a quest out before its repair, which puts it back after the level-up when it pays (`Search.MEND_GATES`); the `improve` before the search does not make such a move (`Planner.IMPROVE_GATES`). Dropping slow quests in the tidy-up can do it too, and the quest then waits before the tidy-up's shortening (`Planner.TIDY_GATES`). A route kept from an earlier plan (the route on screen, held or not) is put right in place instead: such a quest and what follows from it come out and go back after the level-up, each stop at its cheapest place, and the rest of the route stays as it is (`reachGates` in `Planner.Plan`, `Planner.REACH_GATES`; 2026-11-28, asked by the player: "you should check after each step completed if the closest red quest in plan will become at least orange looking from my current lvl and xp and if it is not reachable - locally modify plan so i will reach that lvl"). A quest you have taken (`held`) for a later level that is not in the route goes in the same way, the nearest level first; when the route never gets there, the quests not in it go in one at a time, the one paying most per added second first, until it fits (when even all of them would not do, nothing is added and it waits under "later"). Dropping slow quests never drops one a quest you have taken needs before its level. Not benchmarked.
- **In the window**: a heading "Level N from here" after the step that levels you up, and "needs level N" on the accept and work steps of such a quest.

Limits: XP from exploring and from kills on the way is not counted, so level-ups come a little earlier in play than planned. Insertion estimates and the exact windows use the values of the stretch's starting level; the route's score uses the real level at every stop. Dungeon plans do not take quests for a later level. A red quest you have not taken is accepted only once it is orange, though the game gives it earlier when its required level allows.

## Itinerary: the next two hours across zones (stage 3)

`Zones.Itinerary` (in `core/Zones.lua`) answers "which zones, in which order, and when to move on" for the next two and a half hours (`Zones.HORIZON` = 9000 s; two hours until 0.1.1, raised at the user's request, not benchmarked; the figures and "two hours" elsewhere in this document are from the two-hour setting). It is worked out after each ranking (at most every 45 s), in a job of its own once the zones and the route are on screen, and kept in between. Later zones are re-planned with the full search: a shorter one (40 to 80 rounds instead of 120) cut the time to a quarter or a third, but gave two of six characters a worse itinerary (5% and 11% less XP).

- **What is tried**: every order of up to three of the five best-ranked zones and dungeons that moves up (see "Moving on" below). A zone's route may be left at its best moment, at the first turn-in after each quarter of an hour, or at its end. A stay is at least 10 minutes, except in the zone on screen (`opts.shown`): you are in it already, so what is left of it may be finished and left however short it is (`Zones.SHORT_IN_HAND`). The trip to the next zone (2 minutes to switch plus travel from the stop where you leave) is on the clock.
- **Moving on: only up, at a sensible moment** (`Zones.HANDOFF`, on; 2026-11-19, asked by the player: "next zone must be higher lvl zone"). A zone after the first must be higher than the zone before it: the middle of its level range above the middle of that zone's (this side's ranges from the data, `Zones.Info`; `Zones.HANDOFF_RISE` = 0, `Zones.Higher`). And the zone before must be left at a sensible moment, one of: at most `Zones.HANDOFF_QUESTS` (3) quests still to turn in on its route after the step it is left after (the end of the route always is); the character within `Zones.HANDOFF_NEAR_CAP` (1) level of the top of its range by then; or at least `Zones.HANDOFF_FIT` (2) levels into the next zone's range on arriving (the player's choice: a zone is offered from one level before its range, `Zones.EARLY`, so with 0 the character is nearly always in the next zone's range already and a half-done zone could still be left almost every time). The level is the one reached by then with the share of it done, from the XP of everything before it in the itinerary (`Zones.LevelAt`: the classic table scaled as for the plans, `Zones.HANDOFF_LEVELS` = 10 level-ups ahead; the plans look 3 ahead). It is a count of quests, not a share of the zone's XP: the share left after the leave step grows as the route before it is done, and would turn down a path that was taken. Dungeons are no zones here: one may come after any zone, and a zone after a dungeon is held to the rule against the zone before the dungeon (none: anything goes). The rule sits in the search (`Zones.Handoff`, for every zone after the first), so everything built on it obeys it: the zones planned again, the order and leave step kept on screen and saved with the character, the way across, the quests taken along, and every start on the Zones tab. When no move passes, the itinerary is the first zone alone (`Zones.Choose`) and is worked out again as you play. By the data: Elwynn (2-10) to Westfall (10-17) to Redridge (Alliance 15-25) to Duskwood (22-30) go up, and so do Hillsbrad (26-32, Horde 22-32) to Desolace (33-39, 33-38), and Desolace to Swamp of Sorrows or Dustwallow Marsh; Stranglethorn Vale (33-46) to Badlands (37-43) goes up by half a level for the Alliance, not for the Horde (35-46); Duskwood and Wetlands (both 22-30 for the Alliance) never follow each other. Not checked: whether the six imagined characters' itineraries in the table below still pass it (the 22 paladin leaves Redridge for Duskwood, 22-30, after 58 minutes, and passes only if by then 24 or with at most three quests left in Redridge). With the flag off the itinerary is as before. Not benchmarked.
- **What wins**: the three best itineraries by today's plans, each with a different next zone (`Zones.REFINE_TOP`), are planned again as you will find them (see below). The one that earns most then wins, if it beats staying in the first zone alone (`Zones.Choose`). A camp being worked when time runs out counts for the share done. Measured on three replayed snapshots (level 34, Desolace): the best after planning again was the third by today's plans in two of them (+18% and +4% XP against the old choice). Planning again only the best one or two missed it, because planning again mostly changes the second zone's XP (from -11% to +40%), so the candidates are distinct by their first two zones.
- **Later zones, as you will find them**: the winner's second zone is planned again from where the first is left, at the level reached by then, with the first zone's turned-in quests done. Its moment to leave is then chosen, and the third zone (when there is one) is planned again the same way from where the second is left. A zone with nothing left to do by then is dropped with what follows it. The itinerary is kept only if it still beats the best single zone.
- **Quests carried between zones**: when a zone is left, the quests accepted there and not yet turned in stay in the (imagined) quest log, as the game would show them: complete when all their work is behind you, otherwise with the objectives done so far ticked off (`project` in `core/Zones.lua`). The next zone's plan then
  - turns in or finishes a carried quest when that happens on its map (the existing rule for quests in the log from elsewhere);
  - considers the turn-in of a carried, finished quest wherever it is, a city on the way included (`ctx.carried`, new). The usual value check decides: a turn-in that costs too much travel is left out as slow.
  - XP from such a turn-in counts in the zone where it is turned in (`segments[n].carried`, `carriedXP`; listed in the tooltip).
  - A quest accepted and never turned in inside the two hours earns nothing; the time spent on it is on the clock of the zone where it was spent, so it counts against that moment to leave.
- **Stability**: the order on screen, left at the step it was left after before (`itineraryWasKeys` in snapshots), is planned again too. It stays unless the best other choice earns 5% more (`Zones.KEEP_ITINERARY`), all figures planned again. Zones at the front of that order with nothing left by now are finished and passed over: the rest of the order stands. This holds for the path in the shown zone too. Before, the path was picked from today's plans with no keep rule, and the next zone flipped between rankings. The step matters: in snapshot 1 Desolace then Stranglethorn Valley earns 50.4k left after one step and 57.1k after another (the end of Desolace's route, where it was left before).
- **Each zone's route**: every segment carries the plan it is followed by (`segments[n].plan`); for later zones that is the plan made from where the zone before is left. The window shows its first steps.
- **Cost**: up to four itineraries planned again per run (the best three and the order on screen), each cached by order and first leave step. A large zone takes about 0.4 s of CPU each in the replay, the others 0.03 to 0.06 s; the worst case is about 2 s, spread over frames by the job. The search over all zones as the first runs only without a shown zone (bench, tests), when the shown zone has nothing left, or with `Zones.PIN_SHOWN` off. The starts of the other zones add up to `Zones.COMPARE_TOP` (3) more searches with their later zones planned again each (see "Each zone as the place to start"): about 1 to 1.5 s more CPU per itinerary in the replays of three snapshots, spread over frames by the job.
- **The zone does not change by itself** (`Engine.FOLLOW_PATH` is gone; it was on from 0.1.1 until this change). The itinerary is a fixed window (`Zones.HORIZON`) that rolls: it is worked out again from where the character stands after each full ranking, so it always reaches the horizon from now, with as many zones as fit (one when the zone lasts, three when they are short). Before, when the step the itinerary leaves the shown zone after was gone from the shown route, the plan job showed the itinerary's next zone and said "On to ...". That is not done any more: the path is followed in the banner, not by switching zones. Why: a step gone from the route is not always a step done (snapshot 4: skipping quest 5741, Azore Aldamort, took its step out of the route, which was read as the leave step done; the path moved on to Swamp of Sorrows and the player went back to Desolace), and the play log of that session shows two such moves, each undone by hand within 50 s. Now the shown zone stays until the player picks another, or the banner is clicked. When the leave step is done (`Zones.Commit`, `chardb.commit.reached`, see "The zone you took"), chat says once "Done in <zone> as planned: <next> is next. Click the banner to go there, right-click it to stay." and the banner names the path's next zone (`reached = true`). A step whose quests were all skipped by hand (`chardb.ignored`) is skipped, not done. The route tab shows up to `UI.AHEAD_STEPS` (20) steps of each later zone, with the trip in the heading. Not done here: planning the zones' whole routes together (research/joint-zones: one route over both zones' quests, from scratch, earned about 6% less at six times the work). The stretch around the crossing is planned together (see "The way across a zone border, planned together"), and the quests that cross the border are taken along (see "Quests across a zone border").
- **The zone you took** (`chardb.commit`, `Zones.Commit`): `{ zone, hand = true when the player picked it, played = seconds of play in it, zones = the maps of the first path planned there, leaveKey = the step its first zone is left after, stay = seconds that path planned there (trip and play; nil when it never leaves), reached = true once that step is done }`. `Engine.SetZone` makes it with `hand = true`; the first itinerary made for the zone adds the path (`zones`, `leaveKey`, `stay`), and later ones follow the maps and the leave step until `reached`, which freezes it. It is the order the next itinerary keeps (`Zones.CommitPath` is the `was` of `Zones.Itinerary`, in place of the itinerary on screen), so it survives `/reload`; the keep rule stays 5% (`Zones.KEEP_ITINERARY`). `Zones.Waited(c)` is true when there is no commit, `reached` is set, or `played >= min(Zones.COMMIT_STAY, c.stay)`: until then a better start is not suggested (the zone shown, picked by hand or chosen by LevelScout, is kept 40 minutes of play, or the time its path planned there, if shorter: the user asked that a few quests done never turn the choice). `Engine.TrackMove` adds the active time (at most `Engine.TICK_MAX` = 5 s a look) to `played` while the zone is shown, and works the banner out again when the wait is over. Right-click on the banner (`Engine.StayHere`) starts the commitment over with the path the itinerary has now (play event `stay`) and takes the banner away until the wait is over again or the new path's leave step is done. A re-plan from scratch (`Engine.ReplanFresh`) clears the path. Letting LevelScout choose the zone (`SetZone(nil)`) clears the commit.
- **The step in hand stays** (`Engine.KEEP_GOAL`): the shown route's order is kept unless a fresh one is 5% better (`Zones.PreferFresh`), as before. When a fresh one is, it is now taken in its own order with the shown route's first step put first (`Planner.Plan`'s `opts.first`, any key: "P:", "T:" or "W:"); where that cannot be done (the new route does not have the step, or it would wait for something) or the result is no better than the shown route, the shown route stays until the step is done. Not touched: a stop the player stands at is still brought forward (`front`), and a zone change (by hand) starts with that zone's own first step, except that a zone the itinerary was going to anyway keeps the order shown under "Then:".
- **The route is held** (`Engine.HOLD_ROUTE`, on; 2026-11-19, asked by the player: "it does replanning too much"). The shown zone's route stays as it is: the plan job rebuilds it from its own order (`Planner.Plan`'s `opts.hold`, with the seed) and takes that, with no fresh route, no 5% rule and no step-in-hand pinning. A held route adds no quest but the ones taken since (`held`: taken, in the log and not failed, their work or turn-in on the zone's map) and the ones an item in the bags starts, each at its cheapest place; it drops nothing as slow and moves nothing, except that a stop the player stands at is still brought forward (`front`), work the player is at comes to the front when that costs little (below), and the turn-in of a quest complete in the log is brought inside the window, or sooner inside it (below), and a quest left before the level it needs is moved after it (with quests added for one you have taken, see "Level-ups along the route"). Before, the kept route was rebuilt with every quest that had come in reach added and the slow ones dropped again, so quests came and went between plans, and a fresh route 5% better replaced it. The quests taken along to the next zone and the way across stay as they were while the route is held (the itinerary does not change `chardb.border` or `chardb.seam`). The route is planned again, as described above (the shown order kept unless a fresh one is 5% better, the step in hand first), when:
  - a quest of it drops out without being turned in (`Zones.RouteBroken`): it became impossible, was dropped from the log, or waits for a level the route cannot reach;
  - the player acts: a quest skipped or brought back, the elite, escort or tram option, "Re-plan now", a right click on the re-plan button, `/ls replan` (`Engine.Replan`'s `letGo`); a left click on the button, `/ls replan fresh` and a zone picked by hand plan from scratch, as before;
  - something major happened: the character is `Engine.AHEAD_LEVELS` (0.5) levels or more ahead of what the route expected by its next step (`Zones.RouteAhead`: the XP earned since the route was made, by the classic table, `Cost.XPGained`, less the route's XP before that step, over the XP of the current level). The route saved with the character keeps what it expects (`chardb.route.from`, `.expect`, from `Zones.RouteExpect`) while it is held;
  - the route is used up (nothing left), or another zone is shown.
  Held is the route's order and its quests, not the way to the current step: that is worked out from where the player stands about once a second, as before (`Guide.Tick`; a different way, such as a flight master to go to after travelling far off, is taken once it comes out `Guide.SETTLE` times in a row), and each plan of the held route times its steps from the current position.
  Level-ups, a new ranking, buffs and the like no longer change the held route. Not measured on the bench: the bench plans from scratch, which this does not touch.
  A step of it plans quietly (2026-11-19, asked by the player: "why is it replanning after each step? ... replan only when it is really needed"). Before, every step (an accept, a turn-in, an objective done, the hearthstone or a flight, a flight point learned, a level-up, another zone walked into) showed the bar and "Planning...", one more than 45 s after the last ranking ranked every zone before the step done showed (seconds), and each quick plan searched the zone afresh only to throw that away when the route held. Now a plan while the route on screen is expected to hold (`quiet` in `run`: `Engine.HOLD_ROUTE`, no ask of the player pending, no snapshot being taken, no class quest chain, the status "ready", a zone route with steps on screen for the zone chosen) sets neither `view.busy` nor `view.progress`. Every plan tries the held route first, and while it holds no fresh plan of the zone is made. A ranking that is due (`Engine.RERANK_EVERY`, or an event that asks for one) is put off to a plan of its own right after (`rankOwed`, as after `Engine.ReplanNow`), so the step done is on screen at once; the next hours wait for that plan and are worked out quietly too. When the plan finds the route broken, well ahead or used up, the bar comes on there ("Planning the route") and the route is planned again as above. With the bar as before: the first plan of a session, a zone picked by hand, a re-plan from scratch, the player's asks (`letGo`), a class quest chain, a snapshot, a plan after a pause (an instance) or an error, and an empty route. A step done while the zones are being ranked behind the route shows when that job ends (a second or two; not measured in the game).
  A step done moves the route on at once (2026-11-27, asked by the player: "it shouldn't think at that moment: there is already a plan, so it should move to the next step of that plan right away"). Before, the next stop came with the step's quiet plan: `Engine.Replan` waits `Engine.DEBOUNCE` (0.5 s), or up to `Engine.MIN_GAP` (2 s) after the last plan, then for a plan already running (often the ranking the last step put off, every zone planned), and the plan itself runs a few milliseconds a frame (`Async.BUDGET_MS`): several seconds in the game. Now an event the route expects takes its steps off the route on screen right away (`moveAlong` in the Engine) and the waypoint goes on to the next stop: an accept whose `P:` step is in the route (`QUEST_ACCEPTED`, counted even before the log lists it), a turn-in of its `T:` step (`QUEST_TURNED_IN`), a stop of work whose objectives are all finished in the log (`QUEST_LOG_UPDATE`), and a flight point of `view.flightStops` learned (`UI_INFO_MESSAGE`, the flight map); a flight point on the way to a step done is on the way to the next one. The step log times the step done at that moment. The quiet plan still follows and checks the route; while it holds it shows the same next stop. Anything else (a quest the route did not have, one dropped, a level, a skip) takes nothing off and is planned as above. What is shown is then a copy of the plan without those steps (`plan.made`: the plan as made, with `peak`, `tailStart` and the stone's uses renumbered); the order kept, the leave step and the chain's order are read from the plan as made, as before, and the route rebuilt from it leaves the done steps out by itself. A plan that was made from a quest log older than such a step (the ranking running when it was done) is shown with it taken off too, so the waypoint never goes back to it.
  A quest complete in the log is turned in soon (`Planner.HOLD_WINDOW`, 9000 s; `Planner.HOLD_EARLY`, 1; 2026-11-26, asked by the player: "for some reason it does not point me right now to turn in the quest colonel kurzen"). Before, a held route kept such a turn-in at its cheapest place: with the route ending at Rebel Camp, Colonel Kurzen (3,150 XP, Lieutenant Doren two minutes away) was the last of 95 steps, 6 h 27 out, and XP past `Zones.HORIZON` counts in no ranking, itinerary or banner. Now, after the quests taken since are added, each such turn-in that is new to the route or after the window goes inside it (`soon`, `R:bestSoon`): to the place with the fewest added seconds, a later place counted `HOLD_EARLY` × (its XP ÷ the route's XP per second inside the window) × (the route's time before it ÷ the window) dearer, so XP at the window's end counts nothing, as past it. One the order rules keep out stays where it is. Once inside, it moves only sooner (`Planner.HOLD_SOONER`, on; 2026-11-29, asked by the player: "why it ignores the quest i can turn in just nearby?"): each plan of the held route weighs it again by the same cost over its own place and every earlier one, and takes the cheapest, never a later one. Before, it was held like any step: at Powderfuse Port, level 39, [43] Unfriendly Competition was complete with Wharfmaster Whizzbuzz 60 yards away, but its turn-in kept its place further down the route while step 1 was Wound Dressings 1,000 yards off at Farholde Keep (60 yards is past `Engine.NEAR_YARDS`, so `front` did not fire). Not measured in the game or on the bench. Quests with work left are placed as before (bounding them too was tried: Kurzen's Mystery 6:16 → 1:53, score +2.9%, itinerary −3.1%). Fresh plans are untouched: their complete turn-ins are inside the window already, and the time preference there cost 0.8% of the ranked score. Snapshot 7 (level 36, Stranglethorn Vale): Colonel Kurzen step 95 at 6:26 → step 1 at 0:02, Returning to Port step 71 at 4:40 → step 2 at 0:09; route 22,247 → 22,683 XP/h; the next 2 h 30 45,048 → 49,963 XP; all ranked zones the same. With `HOLD_EARLY` 0: Kurzen step 54 at 1:54.
  Work the player is at comes first (`Planner.HOLD_HERE`, on; `Planner.HOLD_HERE_YARDS`, 200; `Planner.HOLD_HERE_GIVE`, 0.1; 2026-11-29, asked by the player: "why does it guide me to turn in quests instead of doing quests where I am now", then "a held route should pull nearby kill work forward too"). Before, only an accept or turn-in within `Engine.NEAR_YARDS` (40 yards) came forward (`front`), never a stop of work. On Eastwind Shore in Riverglades, at level 39, the Monstrous Threshadon and the murlocs of Saltwater Savages and A Taste of the Sea were 110 to 180 yards away, some of them killed already. Step 1 sent the player 410 yards to Farholde Keep for eleven turn-ins and accepts (the first, Blademaster Kaijo's, brought there by `soon`), and the work came after, on the way back north to Powderfuse Port.
  Now each plan of the held route looks at where the player stands, after `soon` (`here` in `Planner.Plan`, `Planner.Where`). The stops at the front of the route the player is at already stay first: a stop of work within 200 yards of its point, an accept or turn-in within `Planner.SAME_PLACE_YARDS`. Every stop of work within 200 yards that the route does after a stop elsewhere (an accept or turn-in more than 200 yards off, a stop of work more than 400) goes right after them, each at its cheapest place among them. A stop moves only where its quests allow it: accepted, and their level reached (`R:bounds`). A red quest's camp waits for its level-up, and so does a camp shared with a quest accepted later. It moves only when the route then takes at most a tenth of that work's own seconds longer and no quest is left before its level. When the whole set costs more, the one furthest down the route stays where it is and the rest is weighed again.
  A stop of work's point is the middle of the densest 150-yard cell of its spawns (`Geo.Cluster`), and its mobs stand in that cell and the eight around it, so 200 yards from the point is in the camp. The band up to 400 yards keeps the route from shuffling a camp's stops while the player moves about in it.
  The Engine asks for that plan when the player walks up to such work (`nearbyLater`, once per quest log and level, as for `front`). While the player stays, every plan of the held route weighs it again: a complete turn-in that `soon` puts first again goes back behind the work, and an accept or turn-in within 40 yards (`front`) still goes first. A stop of work never moves later than it was; once first, it stays first until it is done (the route moves on at once, above) or the player walks off.
  The route is not shorter for it in the case. I rebuilt it outside the game from snapshot 8 (level 37), with the case's level 39, 12,156 XP, position and quest log set by hand. The stops' points from the data are 126 to 183 yards from the player, roughly on the way from Farholde Keep to Powderfuse Port. Farholde Keep first was 39 s shorter, so a rule that only takes a shorter route would not have fired. With the rule, Murloc Oracle, Sand Crawler Meat, Murloc Warrior and Sea Monster's Head (the Threshadon) are steps 1 to 4 (22 minutes of work), and Farholde Keep follows. The route goes from 6,136 to 6,175 s, about 3% of that work's 1,329 s. With `HOLD_HERE_GIVE` 0 it stays as it was.
  Not measured in the game or on the bench (the bench plans from scratch, which this does not touch). Fresh plans, and a route kept without being held, are untouched. Known side effect: the XP the held route expected before its steps (`chardb.route.expect`, `Zones.RouteAhead`) does not count work brought forward ahead of them. A large block of it can make the character look half a level ahead (`Engine.AHEAD_LEVELS`), and the route is then planned again.
- **Quests you have taken are planned** (2026-11-19, asked by the player: "if i accpet myself some quests- built them into the plan"). A quest in the log that has not failed is taken (`taken` on its model, `Model.Build`). It is planned whatever the list-only options or the red rule say, and it is `held` wherever its work or turn-in is, in a dungeon's plan too (that dungeon's own quests). An escort is planned without `Cost.ESCORT_WAIT` (the NPC was caught when it was taken); an elite quest is built as with "Group quests: in the route" on; a red quest waits until it is orange (2026-11-28): its work and turn-in come after the level-up at which it is, counted from your level and XP now, with quests added to get there when the route does not (see "Level-ups along the route"). Before, it was planned at today's level: at 38, the work for [43] Smuggler's Paradise came before turning in [42] It Takes Guts, which levels to 39. A taken quest is not planned when the level it waits for (orange, its targets, red mobs where it is done) is more than three level-ups away or cannot be reached, when no place is known for it, when it is a dungeon quest outside its dungeon's plan, when it failed (an escort whose NPC died is listed: abandon it and take it again), or while a class quest plan is followed. A quest done wholly in another zone belongs to that zone's plan, with no extra pull here. `QUEST_ACCEPTED` clears a skip, so the held route adds the quest it brings back. A finished elite quest is turned in with the option off. A taken quest with no known turn-in is turned in at its giver, as before it was taken (no pickup is planned in the log).
- **Quests under way at the horizon** (`Zones.END_CREDIT`): a plan cut by the horizon counts each quest whose turn-in is still ahead for the share of its time already spent (turn-in XP times seconds put into its steps so far over the seconds its steps take up to the turn-in; a step's seconds are shared equally among its quests). Without it the last stretch of an itinerary preferred small things that pay at once to starting a quest worth more. `itinerary.xp` therefore holds some XP that is paid just after the horizon. Simulation (four characters, credit off / on): 66,026 / 66,963, 54,680 / 59,853 (a different leave point), 25,351 / 25,351, 41,085 / 45,183 XP. Not benchmarked.
- **The itinerary starts in the shown zone** (`Zones.PIN_SHOWN`): the player chose that zone, and the route tab can only continue a path that starts in it. When starting elsewhere would earn more, that is `itinerary.alt = { map, name, xp, rate, gain, next }`: the zone the Zones tab lists first by start rate. `Zones.MoveOn` names it (thresholds unchanged, after the wait of a zone you took, and only when its figure is not rough) and the plan row's tooltip and click go to `alt`. Before, the itinerary itself started elsewhere then, and the route tab had no "Then:" rows.
- **Each zone as the place to start** (`itinerary.starts`): for every ranked zone with something to do, the best itinerary that starts in it: its route, then the best way on from where it is left (`starts[map] = { xp, rate, next, path, rough }`). Every rate is the XP inside the horizon over the horizon, the same for every zone (XP / 9000 s * 3600). The Zones tab lists the zones by this rate and shows it (with "then <zone>" and the gain against starting with the shown zone) while the itinerary was made for the shown zone and knows every listed zone; otherwise it shows each zone's own one-hour score as before. The figures are like for like (`Zones.COMPARE_TOP` = 3): every other zone gets a search with that zone first on today's plans strung together (`rough = true`, cheap); the best three of those by rate are then planned again the way the shown zone's path is (the best three by today's plans, each with another next zone, their later zones planned again), and lose the mark. The shown zone's entry is the path itself (`path = true`), also when staying alone would pay more per hour: the rate over time used and the "zone alone" figure of the first version are gone, so the shown row of the list says the same as the "Next" row (`itinerary.pathRate`) with the same "then" zone. The Zones tab shows a rough row with a "~" before the figure and no gain; a gain under 5% (`UI.GAIN_MIN`) is not shown. `Zones.StartOrder` puts planned starts before rough ones, then by rate, then the ranking's order; `itinerary.alt` and the banner name only a start that is not rough. Why: the first version compared a planned-again figure with figures from today's plans, and divided by the time used, which flattered short zones (Swamp of Sorrows, a 55-minute route, was 25,699 XP/h over its hour; its path over 2.5 h was 22,645) and left the others behind (snapshot 5: Desolace planned again earned 22% more than its rough figure). Known bias: the shown figure is the path followed, which can be up to 5% below its best by the keep rule, and includes the quests taken along.
- **The hearthstone on the way to the next zone** (`Zones.STONE_TRIPS`, on): the trip between two zones of the search (`trip()`) ignored the stone; only the zones planned again could use it (`Zones.HearthLead`), and only the best three by today's plans were planned again. A far zone by stone then cost 1678 s on the clock instead of 264 s (snapshot 4: Desolace after 24 minutes, then Stranglethorn Vale), and the better path was never planned again: the search chose Desolace then Dustwallow Marsh at 51,296 XP and the banner named Stranglethorn Vale and Swamp of Sorrows at +21% and +25%; planned again, the missed path earns 60,998. Now a trip to a zone of today's plans may go by stone (`stoneTrip`): the stone must be ready by then (`readyAfter` follows its cooldown through the first zone's uses and the stone trips already taken, `ctx.stone.ready` at the start), the trip is the cast plus the walk from where it is bound, and it must save at least `Planner.HEARTH_MIN_SAVE`. Not for a zone planned again (its own first leg has the stone). With the flag off the search is as before (51,296 and 56,613 on those snapshots).
- **Move-on banner** (`Zones.MoveOn(active, ranked, was, itinerary, commit)`), in this order:
  1. Nothing left in the shown zone: the zone the itinerary goes to (`Zones.NextZone`), else the best-ranked zone with something to do, a higher one than the shown zone first (`Zones.HANDOFF`, by the ranking's level ranges). "Done here. Next: <zone>" (no gain).
  2. No itinerary made for the shown zone that starts in it: no banner. The one-hour rule is gone from the banner (`Zones.Gain` stays, for the Zones tab without an itinerary).
  3. A clearly better start: the top of `Zones.StartOrder`, when it is not the shown zone and not rough. Its start rate over the shown zone's must beat 20% (`Zones.MOVE_ON_ENTER`; 5%, `MOVE_ON_EXIT`, while it is the zone suggested already), and `Zones.Waited` must be true. "<zone>: N% more XP per hour" (`rate = true`).
  4. The path's leave step done (`commit.reached`): the next zone of that path, unless 3 names another zone. "Done here as planned. Next: <zone>" (`reached = true`).
  5. Otherwise nothing is suggested (the answer of 3, with `suggest = false`).
  Click goes to the zone (`Engine.SetZone`, which makes it a commitment of its own); right-click stays (`Engine.StayHere`) when the banner is about a lead or a done path. The tooltip says what the figure is and both clicks.
- **In the window**: on the Zones tab, a "Next 2 hours" row (zones with their times, the path's XP and its XP per hour; the tooltip lists each zone, quests brought along, the best single zone, what starting in the shown zone would earn, the zone the list puts first and, while a zone picked by hand is kept, "Another zone is suggested after <wait> in <zone>" with the time played so far), shown when it says more than "stay here". A zone's tooltip says "XP per hour over the next <span>, starting here" (or "... in this zone alone"); a rough row adds "A rough figure: today's plans strung together; only the best 3 other zones are planned again as you will find them." On the Route tab, the route goes on past the shown zone: after the step where the itinerary leaves (or after the last step, when the zone is followed to its end or the leave step is not in the route any more) a heading "Then: zone (about N min there)" and the first steps of that zone's route (`UI.AHEAD_STEPS`, 20, up to where it is left in turn), dimmed, and the same for a third zone. Steps of the shown zone the itinerary leaves undone follow under "Left for later here", dimmed. When the shown zone has nothing left, the route tab says "Nothing left here" and shows the itinerary's zones under "Then:" from the first. The banner reads as under "Move-on banner".
- **When the shown zone runs out**: a quick re-plan that finds the shown zone's route used up ranks the zones in the same job, with the bar (a quiet plan turns it on there; no wait for the next ranking, which needs an event after 45 s). The zone stays shown, with an empty route, and the banner says "Done here. Next: <zone>": the zone the itinerary made for it goes to (`Zones.NextZone`), if it still has steps, else the best-ranked zone with steps (a higher one than the shown zone first). The itinerary made for a zone with nothing left starts in a zone higher than it when one of the zones it looks at has an itinerary, else wherever pays best, as before (`Zones.HANDOFF`). The player picks it by clicking. Only when no zone was chosen (`chardb.zone` nil: a fresh start, or "let LevelScout choose") is one picked for the player, as before: the zone you stand in if it has steps, else the best-ranked. An empty route with nothing to go to does not rank the zones on every re-plan.

Measured on six imagined characters (all flight paths known, `tests/sim.lua`), XP over two hours against the best single zone:

| Character | Itinerary | XP | Best single zone | Gain |
|---|---|---|---|---|
| 22 paladin, Lakeshire | Redridge 58 min, Duskwood 57 min | 43,542 | 40,672 | +7.1% |
| 35 hunter, Southshore | Hillsbrad 59 min, Desolace 46 min | 59,456 | 49,884 | +19.2% |
| 12 shaman, Crossroads | one zone (map 1421) | 24,261 | 24,261 | 0% |
| 42 warrior, Gadgetzan | Stranglethorn 56 min, Badlands 40 min | 70,130 | 61,217 | +14.6% |
| 31 rogue, Darkshire | one dungeon (id 2959) | 53,724 | 53,724 | 0% |
| 15 mage, Sentinel Hill | dungeon (id 3065) 42 min, Loch Modan 66 min | 27,943 | 23,307 | +19.9% |

- No character gets three zones in two hours, and no carried quest is turned in inside the two hours: carried turn-ins are planned (the hunter's second zone has two, in Stormwind and Ironforge) but land after the horizon. So carrying quests changes none of these six numbers.
- With a three- or four-hour horizon (tests only) three zones appear, and carried turn-ins count: the hunter over three hours turns in 4 carried quests for 9,300 XP in the second zone.
- Finding the itinerary takes 2 to 330 ms of CPU here, nearly all of it planning the second zone again. A third zone, and a banner comparison when the itinerary does not start in the shown zone, each add about as much again.

Limits:
- Moving on (`Zones.HANDOFF`) goes by the zones' suggested ranges, which overlap and differ in width: Stranglethorn Vale's range lies over Badlands, Swamp of Sorrows, Dustwallow Marsh and Arathi Highlands, so from there the Horde has no higher zone in reach until Feralas (43-50) and Tanaris (44-50) are offered, at 42 and 43. From the highest of the zones looked at, an itinerary can only go on to a dungeon. Not measured: how often the itinerary now stays in one zone, and the XP that costs.
- The level along the itinerary counts the plans' XP only (no kills on the way, no exploring), so it comes a little late: the moment-to-leave rule errs on the side of staying.
- The choice of zones, order and first moment to leave is made from plans for today's level and position, without the way across planned together and without the quests taken along across a border. Only the best three by today's plans and the order on screen are planned again, so another order cannot win. Only four second zones exist from the shown zone, so three of four are tried; on the three replayed snapshots that found the best of all (every second zone planned again) in two, and was 0.5% short in the third.
- The way across is planned together only between the first two zones, only around the crossing (`Zones.SEAM_SPAN` on each side, at most `Zones.SEAM_MAX_STOPS` steps), and only quests done on one side of the crossing inside that stretch move, with quests either zone left out near it. A quest accepted before the crossing and finished after it, and one that goes on past the stretch (most of the next zone's first accepts), stay where they are. The zone after the next keeps its plan, shifted in time.
- Quests are taken along only from the first zone, at its moment to leave, and only to zones the itinerary goes on to: one that needs work in the next zone and its turn-in back in the first, or that needs a level the route reaches first, is not.
- A carried quest with work left is finished only where that work is on the next zone's map; a quest is taken along only when its work outside the first zone is on a later zone's own map.
- Between re-rankings (45 s) the banner uses the kept itinerary.
- Staying past the planned leave step: a zone can only be left at its leave points, so the path from here may stay longer than the commitment says (`commit.stay`, `commit.leaveKey`) while the banner still says what the plan was when the zone was taken. The commitment is frozen once the leave step is done; the banner then names the next zone of the path as it was, not as the newest itinerary has it.
- Not benchmarked: the bench (no shown zone) now picks the best of three planned again, so its itinerary figures will move.
- None of this has been tried in the game.

### Quests across a zone border (`Zones.BORDER`)

A quest accepted in one zone and finished in another (a letter for the next zone's town, "report to" someone there, or work over the border) used to be planned by the first zone alone. There its turn-in costs a trip out and back, so it was usually left out as slow, and an itinerary that went on to that very zone did not take it. Now the itinerary takes such quests along.

- **Which quests** (`Zones.BorderQuests`): of the itinerary's first zone, the quests its route leaves out as slow and the ones it turns in outside the zone (not those it accepts before leaving and turns in after: they are brought along already). Taken: a quest accepted in that zone, or already in the log, whose turn-in is outside it, and whose work outside it, if any, is on the map of a zone the itinerary goes on to. Not: the quest of the step the zone is left after, a quest skipped by the player, one that cannot be done yet, any when the route fills the quest log. At most `Zones.BORDER_MAX` (4), most XP first.
- **The first zone with them**: its route is planned again in its own order with only those quests' stops on its map added, each at its cheapest place after the first step and before the step the zone is left after (`Planner.Plan`'s `opts.border`, with a seed). Nothing else moves or is added. Their turn-in is no step there and takes no time. They pay nothing there; the check that drops slow quests weighs each at the XP it pays when finished, against its time in the first zone. A quest with nothing left to do there (in the log, its work elsewhere) is only taken out of the route; a quest that follows one taken along waits. The step the zone is left after is always a leave point of the route with them, even when its own rules would not make it one.
- **The zones after it** are planned again from where it is left, as for any itinerary, with those quests in the log (finished unless their work elsewhere is left) and brought along: a zone plans a turn-in on its map, or a finished quest's turn-in anywhere on the way. They start from their plans without the quests, with `Zones.BORDER_ROUNDS` (20) rounds. Quests none of them does anything with are left out again; the later zones then stay as planned, with their moments to leave.
- **What wins**: the itinerary with these quests replaces the plain one only when it earns more inside the horizon: `Zones.BORDER_GAIN` (0.5%) more for a new set of quests, no less for the set already on screen (so the accept does not come and go). The plain itinerary is always worked out first, as before, so no itinerary is worse than without this, and the choice of zones, order and first moment to leave is unchanged.
- **Only the winner**: trying the quests for other orders would plan each order's later zones again (the search tries up to 85 orders). For the winner it costs one plan of the first zone without a search and each later zone planned once more at half the rounds: about half again the itinerary's planning when there is something to take along, nothing otherwise.
- **On screen**: the route tab shows the accept ("finished in <zone>"), and under "Then:" the turn-in. The tooltip of the "Next 2 hours" row says how many quests are taken along and what they add. The Engine keeps the set (`chardb.border` = { zone, ids, to, before }) and lays it over every route it shows for that zone (`Zones.WithBorder`) until the next itinerary says otherwise; the 5% keep rule and the step in hand compare the routes without them, and the itinerary is given both. The order kept from one plan to the next, and the one saved with the character, is that of the route without them: rebuilt as a plain route, the order with them would plan those quests whole, their far turn-in included. Choosing a zone by hand, the path moving on, following a class quest chain or planning from scratch forgets the set. It is saved with the character, so the route looks the same after a relog.
- **When the itinerary changes its mind**: an accepted quest is in the log and handled as any: a zone whose map has its turn-in or work plans it, and another itinerary may take it along again. One not yet accepted goes back to the first zone's own route.
- Measured (2026-11-18, `CHARS=all SALTS="0 1 2 3 4" ONLYSET=1`, base = `Zones.BORDER` and `Zones.SEAM` off; with both off the plans are byte-identical to before, `DUMP=1` on the 8 characters): quests are taken along in 3 of 80 runs (1.7 quests each, +1,147 XP = +2.8% in those runs); 77 of 80 pairs are identical. Itinerary +0.11% (SE 0.07, bar 0.14): "no clear difference", no character harmed. The itinerary's planning work rises by 40% on average (333k to 466k work units per run; about 2.4% of all planning): the later zones are planned again wherever there are candidates, and the set is taken in only 3 runs (how many runs had candidates was not counted). The 8 bench characters' winning itineraries had quests to take along for 3 of them in a probe before this (none with the turn-in on the next zone's own map, the rest to cities on the way).

### The way across a zone border, planned together (`Zones.SEAM`)

**Off by default** (`Zones.SEAM = false`, 2026-11-18): on the bench it made no clear difference (+0.02%, taken in 1 run of 80) and its own estimate of a stretch was a poor guide to the real plans (see "Measured" below). It is kept for further work; the tests turn it on.

Each zone's route is planned for that zone alone, and the itinerary strings them together: the first zone is left after one of its steps, the trip is on the clock, and the next zone is planned from where the first is left. So the end of the first zone's route is in the order that suits that zone (it may end on its far side), and a quest near the border that pays too little in either zone alone stays out, even when the path passes it. Now the stretch around the crossing is planned as one route.

- **The stretch**: the first zone's steps that end in its last `Zones.SEAM_SPAN` (20 minutes) before it is left, and the next zone's steps that end in its first 20 minutes, at least `SEAM_MIN_STOPS` (3) and at most `SEAM_MAX_STOPS` (12) on each side (never the shown route's first step: the step in hand stays), plus up to `Zones.SEAM_FREE` (6) quests either zone left out (as slow, or for after it is left) that start within `Zones.SEAM_REACH` (500 yards) of the stretch, the nearest first. The rest of both routes stays as it is.
- **One route**: it starts where the first zone's route is before the stretch, with the character as they will be there (level, log, position: as for a later zone of the itinerary), holds both zones' quests, and ends at the place the rest of the next zone's route starts at. A stop stays on its side of the crossing. Quests done inside the stretch on one side move, and so do the quests that may come in; a quest done on both sides, one that goes on after the stretch (most of the next zone's first accepts: their work comes later) and what those follow stay where they are. It starts as the itinerary had it and is searched for `Zones.SEAM_ROUNDS` (40) rounds (at most `Zones.SEAM_WORK`, 250,000 work units; it stops early after 25 rounds without a better route). It is judged as the itinerary judges: XP inside the horizon from the itinerary's start, with the rest of the next zone's route (and the zone after it) shifted by what the stretch saves or costs.
- **What wins**: the first zone's route with its stretch as found (what the stretch left out, and the rest of the route, after its new last step: left for later) is rebuilt exactly, with nothing added and nothing dropped (`Zones.WithSeam`, `Planner.Plan`'s `opts.exact`); the next zone is planned from where it is left, in the order found, also exactly; the zone after it keeps its plan. That itinerary replaces the one found only when it earns `Zones.SEAM_GAIN` (0.5%) more inside the horizon; the way across on screen is judged again each time and stays while it earns no less. So no itinerary is worse than without it.
- **Only where it can matter**: between the itinerary's first two zones only, neither a dungeon, at most `Zones.SEAM_TRIP` (10 minutes, the switch not counted) apart, and only when something touches both zones: a step of the stretch in the other zone, a left-out quest of one side in the other zone, stops of the two sides within `Zones.SEAM_NEAR` (300 yards) of each other, or a quest the first zone leaves out whose turn-in is outside it. Otherwise nothing runs.
- **Then the quests taken along**: the border step (`Zones.BORDER`) works on the result, as before; the step the first zone is left after is the one found here.
- **On screen**: the route tab shows the first zone's route with the stretch as found; "Then:" shows the next zone in its order. The tooltip of the "Next 2 hours" row says the way across was planned together and what it adds. The Engine keeps the way across (`chardb.seam` = { zone, to, window, keys, leave, windowB, head, leaveB }) and lays it over every route it shows for that zone (`Zones.WithSeam`, under the quests taken along) while that route still holds the stretch as it was (only steps done since); the 5% keep rule compares the routes without it, the step in hand is the first step of the route with it, and the order kept and saved with the character is the one without it. The path moves on when the new last step there is done. Choosing a zone by hand, the path moving on, a class quest chain or planning from scratch forgets it; it is saved with the character.
- **Cost**: where it runs, the search (up to 250,000 work units: up to about a third of the itinerary's planning in that run) and one or two judged ways across (exact rebuilds, a few ten thousand); nothing otherwise. A probe on the 8 bench characters (2026-11-18): it would run for 4 of them (2 by stops near each other, 2 only by a quest leaving the first zone), with 4 to 7 movable quests on the first zone's side and 0 to 2 on the next zone's (its first steps are accepts whose work comes later) and 4 to 48 left-out quests within 500 yards.
- Measured (2026-11-18, the same run as for the quests taken along: 16 characters, 5 salts, against both flags off): the gate is on in 18 of 80 runs (off: one zone only 33, a dungeon 18, too far 5, nothing touching both zones 6); the stretch is searched in those 18 (15k work units per run where it runs: the early stop ends most searches well under the cap) and a way across is taken in 1 (+1,298 XP = +1.6% there). Itinerary +0.02% (SE 0.02, bar 0.04): "no clear difference", no character harmed, 79 of 80 pairs identical; itinerary work +1%. The stretch's own figure is a poor guide: where a way across was judged, it promised +1,125 XP in all, and the real plans gave -221 (so those were not taken). With both flags on: +0.13% (SE 0.07, bar 0.14), "no clear difference".

## Not built (by decision or deferred)

- **Learning travel times per zone or per flight**: not built. Own pace, travel speed, drop rates
  and a correction of step times (with one factor for all travel) are learned (see "Learning from
  play").
- **Party handling**: built as a simple model, re-planned whenever the group's size changes.
  - XP from kills is shared by the classic rule (half each for two; a bonus from three members).
  - Time per kill is the solo time x (0.3 + 0.7 / members): an assumption, not a measurement.
  - Kill credit is shared (the kill count does not change).
  - Quest drops are split between the members in turn, so the group needs the count once per
    member on the quest (the round-robin default from findings.md section 5).
  - Not modelled: where the other members are, their levels.
- **Elite quests** are routed (option "Group quests: in the route", on by default; off lists
  them under "Needs a group"). A quest you have taken is routed with the option off too, as if
  it were on. These are assumptions, not measurements:
  - an elite is fought by the group you are in, or by an assumed group of three;
  - an elite takes 2.5 times a normal mob's fight, then the group speed-up applies;
  - elites up to 5 levels above you are allowed (normal mobs: 3);
  - no time is charged for finding a group;
  - the design's single "party block" (all elite quests routed as one unit) is not built: elite
    stops are placed like any other stop.
- **Escort quests** (Data flag `escort`) are listed under "Escort quests", not routed (option
  "Escort quests: in the route", off by default, saved as `chardb.routeEscort`). When routed:
  - the escort takes `Cost.ESCORT_SECONDS` (300, an assumption) at the quest's event stop, else
    its first stop; kills asked for there are counted inside it, not on top. The way from the
    giver to the end is travel like any other;
  - `Cost.ESCORT_WAIT` adds the wait for an NPC that must be caught on its way (5821 and 5943,
    the Gizelton Caravan: half an hour on average);
  - complete in the log, only its turn-in is left, and that is planned with the option off too;
  - a quest you have taken is routed with the option off too, without `Cost.ESCORT_WAIT` (it was
    caught when taken). A failed one (the NPC died) is listed whatever the option: abandon it
    and take it again;
  - quests that follow an escort wait while escorts are off; a red escort is not taken along;
  - an escort step is not written to the step log;
  - known limit: the escort starts when the quest is accepted, but the planner may put other
    stops between the accept and the escort stop.
- **Who is on the quest**: for a quest in your log, the game is asked which party members are on
  it, and drops are split between those only. For quests not yet accepted, every member is
  assumed to take them. Not available in a raid.
- **Hearthstone**: built (`Planner.HEARTH`, on); see "The hearthstone". Not built: suggesting where to
  bind it, and other teleports.
- **Death risk**: only the cutoff exists (mobs 4+ levels above wait for later).
- **Town trips** (vendor, repair, trainer).
- **Mount speed** as a figure of its own: travel starts from ForeverDB's observed run speed for the
  level band and moves towards the speed this character really travels at, mounted or not (see
  "Learning from play", travel speed). There is still one speed for all walking: the planner does
  not know where you can ride.
- **Weapon upgrade bonus.**

## Learning from play (`core/Learn.lua`, `Tracker.lua`)

The planner starts from database figures and moves them towards what this player sees. Small
online estimators, updated one sample at a time. Pace and drop rates count solo play only: in a
group kills are quicker and drops are shared out. Travel speed and step times are learned in a
group too. `/ls learn` shows what has been learned; `/ls learn reset` forgets all of it.

A plan takes several frames to make, and learning goes on in between. The Engine hands the
planner a copy of what was learned when the plan started (`gather`), so every part of one plan
(each zone, the kept order, the zones of the itinerary planned again from a projected state) uses
the same figures. `Zones.Project` copies the learned tables into the projected state as they are.

**Active time** (`Tracker.Active`): every duration below (pace, the step log) is counted in
active time, not on the wall clock. Once a second (`Tracker.OnMove`) the player counts as active
when they moved at least a yard (`STILL_YARDS`), or are blocked from walking (in combat, on a
flight or a boat, dead, swimming, in a vehicle), or their position is unknown. Standing still
counts for its first 15 seconds (`IDLE_GRACE`: talking, looting, reading a quest); the rest is
idle and left out (away, tabbed out, waiting around). Without looks at the player the active
clock runs with the real clock.

**Pace** (per character, `LevelScoutCharDB.pace`): seconds per kill, per collected item and per
object, as a ratio to ForeverDB's median for the level band (`Cost.Pace`).

- A sample is the active time between two counts of the same objective in the quest log, when
  both happened within 240 active seconds and 250 yards. A kill sample is divided by the usual scaling for the
  mob's level difference (`Cost.KillSeconds`), so it compares like with like. Elites are left out.
- The estimate is the running mean of log(own / typical). The typical pace counts as 3 samples
  (`PACE_PRIOR`); after 20 samples (`PACE_MEMORY`) older ones fade. A sample counts as at most 4
  times faster or slower than typical.
- Because it is a ratio, it carries over to the next level band.
- Events and "other" objectives are not learned.
- The level-aware kill time (`Model.KillAt`, for stops reached after a level-up) starts from the
  same learned pace as the task itself (`task.paceC`).
- A saved value outside the sample limits (a damaged file) is held to them when it is used.

**Travel speed** (per character, in the same table: `LevelScoutCharDB.pace.r`): yards per
second while travelling, as a ratio to ForeverDB's run speed for the level band (`Cost.Pace`'s
`r`, 7 in most bands). It replaces that run speed in `Zones.Context` (`pace.r`, which
`Travel.New` gets as its speed), so it changes every walk in every plan; flights, boats and the
detour factor are untouched.

- The Engine looks at the player's position once a second (`Engine.TrackMove`, from the frame
  timer that also watches the buffs) and passes it to `Tracker.OnMove` with what
  `Game.GetMovement` says: blocked (on a flight path, in combat, dead or a ghost, swimming,
  flying, falling, in a vehicle) and mounted.
- Two positions in a row are one hop. A hop counts as travel when it is at most 3 seconds long
  and makes between 4 and 20 yards per second (`MOVE_MIN`, `MOVE_MAX`): slower is standing,
  walking pace or being stuck; faster is not on the ground (the fastest mount makes 14, a flight
  path about 30, a teleport far more).
- Ten seconds of such hops in a row (`MOVE_STRETCH`) are one sample: the yards covered, hop by
  hop, over the seconds. Anything else ends the stretch and nothing is taken from it: a blocked
  moment, a hop that is not travel, no position (an instance), another continent, mounting or
  dismounting (so the two speeds are never mixed in one sample).
- The estimate is the running mean of log(own / typical), as for pace, with limits of its own:
  the typical speed counts as 12 samples (`SPEED_PRIOR`: two minutes of travel), the last 60
  count most (`SPEED_MEMORY`: ten minutes), and a sample counts as at most 2.5 times faster or
  slower than typical (`SPEED_MAX_RATIO`). One sample moves the planned speed by under 6%.
- What it measures is the speed while really moving, averaged over time: a character who rides
  between camps and walks inside them ends up in between. Stops on the way (a fight, a herb) are
  not travel and are left to the step-time model's travel factor.
- Checks the client does not have count as "not blocked" (`Game.GetMovement`); a flight is then
  still left out by its speed. The path is measured in the planner's own yards (map position
  through `Geo`), the same yards its distances are in.
- Not verified in the game: that `UnitOnTaxi`, `IsMounted`, `IsSwimming`, `IsFlying`,
  `IsFalling`, `UnitIsDeadOrGhost`, `UnitAffectingCombat` and `UnitInVehicle` exist on this
  client; how a boat or zeppelin deck moves the map position (a slow stretch of one could be
  taken as travel; the limits and the slow average bound what it can do); how the position
  behaves at a map border.

**Drop rates** (per account, `LevelScoutDB.drops`): kills and drops per item and mob.

- A kill (`PARTY_KILL`) of a mob that drops an item wanted by an open objective is one try. A count
  of that item within 120 seconds of such a kill is one drop.
- The rate planned with is (database rate x 20 + drops) / (20 + kills): the database rate counts
  as 20 kills (`DROP_PRIOR_KILLS`). With no database rate, nothing changes until 5 kills; then the
  start is 35% worth 4 kills.
- If a kill arrives without a readable mob (the GUID is secret), the next drop is not counted, so
  a hidden kill loses the try and its result together.
- Only drops from mobs are learned, not from objects.

- **One correction per data source.** Before an item's own counts are used, its database rate is
  multiplied by (drops seen + 10) / (drops promised + 10) for its source (ForeverDB, CMaNGOS,
  Wowhead, QuestieDB correction), over all items and mobs of that source we have kills for; within
  1/2 to 2. "Promised" is kills x database rate. An item's own counts are left out of its own
  source correction, so they are not used twice. This is what reaches items never farmed before.

**Step log** (per character, `LevelScoutCharDB.steps`): planned against real time, per
finished step. It measures how far off the plans are, and the step-time model below is fitted on
each line as it is written.

- Timing starts when a step becomes the first step of the shown plan and ends at the first plan
  in which it is no longer first. The planned time is the one from the plan that first showed it
  (travel plus the step).
- A line is written only if the step is finished: an accept when the quest is in the log, a
  turn-in when the quest is completed, work when every objective it was for is finished. A step
  that left the top for another reason (new route, skipped quest, zone change) is dropped, as is
  one that took over two hours, and the one being timed when planning pauses (inside an instance,
  position unknown: `Tracker.Interrupt`).
- A line: `k` kind, `w` action, `p` planned seconds, `pt` its travel part, `a` active seconds
  taken, `at` and `aw` the part of those until the step's place was first reached and the rest
  (60 yards of a camp, `ARRIVE_WORK`; 25 of an NPC, `ARRIVE_TALK`; nil when it was not seen
  reached), `lv` level, `g` group size, `e` elite step, `n` planned kills, `d` mob level minus
  own level (when the step started). The newest 300 are kept. An escort step is not logged: its
  time is the script's, and a wait for its NPC is mostly standing still.
- `/ls learn` shows the median of taken / planned, overall and by kind of step, and for the steps
  timed in two parts: getting there against the planned travel, and the time at the stop
  against the time planned there.
- Both ends are read when a plan is published, up to about 3 seconds after the fact. Time spent
  on something other than the first step counts towards it. Once pace and travel speed are
  learned, the planned times already include them, so the log then shows what is left over.
- "The first step of the shown plan" is `plan.order[1]` / `plan.steps[1]` of the plan the Engine
  publishes, whichever way it was made (searched, kept order, the plain route that beat the
  searched one).

**Step-time model** (per character, `LevelScoutCharDB.stepModel`): a correction of planned
times by kind of step, used by the search.

- A step is travel, then what is done at the stop. The model predicts
  log(seconds taken / seconds planned) as a weighted sum of nine features (`Learn.StepFeatures`):
  travel's share of the planned time, and, each weighted by the stop's share: the stop itself;
  kill, collect or use work; elite; log of the group size; mob level minus own level (within 4
  either way); log10 of the planned kills. Elite, group, level and kills describe work only.
- So the model is three kinds of factor, each within 1/2 to 2:
  - `Learn.TravelFactor`: one factor for all travel (what `Travel.DETOUR` would be if fitted);
  - `Learn.TalkFactor`: one for accepting and turning in (`INTERACT_SECONDS`);
  - `Learn.WorkFactor`: one per kind of work (what `ELITE_KILL_FACTOR`, the group speed-up and
    the level-difference scaling would be if fitted).
- A step timed in two parts (`at`, `aw`), both planned at least 5 seconds (`SPLIT_MIN`), is
  learned as two observations (`Tracker.Learn`): the travel against the planned travel (only
  the travel factor is in play) and the work against the planned work (only the stop's
  factors). So a slow walk is not taken for slow killing, or the other way round. A step not
  seen reached is learned as a whole, as before.
- Fitted by recursive least squares (`Learn.AddStep`), one finished step (or part) at a time:
  - weights start at 0 (no correction) with a prior variance of 0.05 each, so the first steps move
    them only a little;
  - older steps fade by 1% with each new one (about 100 remembered);
  - a single step counts as at most 3 times off, and as taking at most 4 times the planned time;
  - what is known about a weight fades only down to a floor (variance 0.2, `STEP_DOUBT`), so a
    feature that goes unseen for a long time (no elites for ten levels) moves by at most about a
    fifth of the error on the first step when it returns. The floor only makes the model
    surer of the weights it has; it does not pull them back towards "no correction".
- **Used inside the search** (`core/Planner.lua`, `newRoute`): travel between stops (`R:tt`) is
  multiplied by the travel factor, accepting and turning in by the talk factor, and the work at a
  stop (`taskTotals`) by its work factor. Every time the search looks at comes from those, so the
  corrected times decide the order of stops, which quests are dropped as slow, the route's XP per
  hour and the zone ranking. A model that has seen no step is not used. In an itinerary, the
  trip from one zone to the next is multiplied by the travel factor as well (`Zones.Itinerary`).
- A stop shared by several quests counts as its most telling kind of work (killing, else
  collecting, else using), whichever quest was put on it first; the step log records the same
  kind (`workAs`).
- The step log and the model are fitted against the uncorrected planned time (`rawTravel`,
  `rawSeconds` on the step), so the model does not chase its own correction.
- `/ls learn` prints the model as factors: "elite x1.40" means the work at an elite stop takes
  1.4 times the planned time, other things equal. They are the fitted weights as they are; the
  planner holds each combined factor within 1/2 to 2.
- Limits:
  - For a step that is part travel and part work, the planner adds the two corrected parts; the
    model was fitted on the product form. The two agree when the step is all travel or all work,
    and differ by a few percent in between unless the travel and work factors are far apart.
  - Not corrected: the zone-switch overhead (`Zones`), and the choice between drop sources of an
    item (`Model`).
  - The travel weight belongs to the way walks were counted. With the walk graph (`Travel.ROADS`)
    walks are longer than the straight line times 1.25 was, so a travel weight fitted against the
    old plans would correct the new ones twice. The model carries a mark, `tb` (`Learn.TRAVEL_BASE`:
    1 the straight line times a detour, 2 the walk graph), and when the saved model's mark is not the
    one in force (`Learn.MatchTravelBase`, when the character is read at login) its travel weight
    starts again from 0 with the prior's doubt, and only that weight: the stops' weights stay, and so
    does the learned travel speed (`pace`), which is raw yards per second and means the same in both.
    Step log lines carry the mark too (`tb`), and the "getting there" median of `/ls learn` counts
    only the lines made with the walks in force.
  - Travel is corrected twice over by design: the learned speed goes into the planned travel
    time, and the travel factor is fitted on what is left (detours, stops on the way). A step
    logged before the speed changed was planned with the old speed; such lines fade out of the
    model like any other (about 100 steps).
  - Features that occur together (elite and group size) cannot be told apart from few steps; the
    prior splits the effect between them. The prediction is still right for steps like those seen.
  - With a correction in force the search can settle on a different order than without, as with
    any change of its inputs; `Zones.PreferFresh` still keeps the shown order unless a new one is
    5% better.

Limits and unknowns:

- **Not verified in the game.** Whether `PARTY_KILL` fires for solo kills on this client and
  whether its GUID is readable is the open check in findings.md section 6. If it does not, no drop
  rates are learned and the database rates stay in use; pace learning does not depend on it.
- A kill that is never looted counts as a try without a drop.
- The time between two counts includes everything done in between (other mobs, a short break
  under 240 seconds).
- `Cost.KillsForItems` still plans for the 70th percentile of the learned rate; the uncertainty of
  the learned rate itself is not added.
- The sums behind the per-source correction are taken in a fixed order (`Learn.SourceBias` sorts
  its keys), so the same counts always give the same plan.

## XP bonuses

- **Buffs** (sleeping bag, food, event buffs): read from the game out of combat and applied to
  quest XP and kill XP alike. The sleeping-bag buff (spell 429959, 1% per stack) and the classic
  event buffs are known by id. Any other buff counts when its description says it raises
  experience by a percentage (English client only), which is how food is picked up. In combat
  and in instances the client hides buffs, so the last reading is kept. The game's own reward
  figure for a quest in the log is not raised again.
- **Rested XP** (from an inn or city): the pool the game reports is the XP still to be earned at
  double rate, so half of it is bonus. The plan spends that bonus on kills in route order until
  it runs out; quest rewards do not use it. It re-plans when the pool changes by more than 10%
  of a level at once, appears, or runs dry.
- **Reminders**: before an XP buff ends, one message in chat, one on screen and a line in the
  window's footer: 10 minutes ahead for the sleeping bag, 3 minutes for any other XP buff. They
  work from the last buffs read, so they also fire in combat.
- **Missing buffs**: every XP buff a character has had is remembered. When one is not on, the
  footer says so ("No Hearty Stew (+3% XP)"), and its ending is announced once in chat and on
  screen. The options menu has one switch per XP buff ("Remind: <buff> on/off") that turns off all three
  reminders for it; the buff still counts in the plan. A buff the addon has never recognised
  cannot be missed: `/ls buffs` lists every buff with its id and description, to find out why.
- The window's footer shows "Rested" and "+N% XP" when they apply; the XP-per-hour tooltip names
  the buffs.

## The hearthstone (`Planner.HEARTH`)

**On by default** (`Planner.HEARTH = true`, since 2026-11-19): benched "better", not yet tried in the game. Turn it off
with `/run LevelScout.Planner.HEARTH = false` (until `/reload`). The planner, the bench and the tests take the stone as `state.hearth`; in
the game the Engine reads it (see "In the game" below). With the flag off nothing is read, kept or shown.

Benched (2026-11-19, `ONLYSET=1 CHARS=all SALTS="0 1 2 3 4" SET="hearth:Planner.HEARTH=true"`; each character
bound in its own town, the stone ready): itinerary XP +0.86% (SE 0.29, bar 0.62), "better", no character harmed
(worst -0.6%); top zone's first 120 minutes +2.1%; mean zone score +8.2% against +6.8% without. The stone is used in
41 of 80 runs' itineraries (0.96 uses, 228 s saved per run) and 3.5 times per run over the ranked zones' plans
(1,089 s). Work is unchanged (the search is the same), and with it off the step dumps of the 8 characters over 2
salts are identical to before. The pairing is tight (base-to-hearth correlation +0.89), since the search is the
same. Not measured: another bind point, a stone not ready at the start, the game's real cooldown and load time.

The route is searched as before. When it is described, the stone is used on it: on the first leg, once the
stone is ready, that it makes at least `Planner.HEARTH_MIN_SAVE` (2 minutes) shorter. Such a leg is the cast and
the loading screen (`HEARTH_CAST`, 10 s, or what the game says; `HEARTH_LOAD`, 20 s), then the way from where
the stone is bound. Each use starts the cooldown again (`HEARTH_COOLDOWN`, an hour, or what the game has shown).

- **What it changes**: the times of the steps, so the score, the moment to leave, the slow tail, the zone
  ranking, the next hours and the banner. Not the order of a route: the search, the insertion of stops and the
  tidy-up do not see the stone. Without a search a zone's route is the same with and without it.
- **Why not in the search**: a prototype used the same rule in every evaluation the search makes. The search then
  took other paths, and the next hours earned no more (+0.3%, 5 of 16 characters lower).
- **The stone's state** (`state.hearth`, `ctx.stone` from `Zones.Stone`): where it takes you, the seconds until it
  is ready (rounded up to 30 s, `HEARTH_READY_STEP`), the cooldown, the cast. It is part of the plan memory's
  key and of a snapshot. A plan with a use has `plan.hearth` (`uses`, `from`) and the step has `hearth`.
- **Across zones**: `Zones.Project` carries the cooldown on to the next zone. A later zone planned again from where
  the zone before is left, whose first leg is the stone, has that leg as its trip (`Zones.HearthLead`). The
  trip to a zone of today's plans may go by stone too, when it is ready by then and saves at least
  `Planner.HEARTH_MIN_SAVE` (`Zones.STONE_TRIPS`, see "The hearthstone on the way to the next zone" under
  "Itinerary"), so the choice of zones and their order sees the stone.
- **Measured** (prototype; bound in the character's town, ready; 16 characters, 2 salts): about one use per
  itinerary, 200 s saved of 2.5 hours, itinerary XP +0.7% (SE 0.3). Bound in the side's capital: +1.8%. A
  shorter cooldown, a later ready time or a longer cast gained less. Using the stone on the leg that saves most,
  instead of the first, gained less too. The bench itself has not run it yet.
- **Bench**: `SET="hearth:Planner.HEARTH=true"`; `BIND=town|capital|none` (default town: the hub of the side
  nearest to the character), `HEARTH_READY=` (seconds), `HEARTH_CD=`. Every config gets the same `state.hearth`;
  it is used only where the flag is on. A "HEARTH" line gives the uses and the seconds saved.
- **In the game** (flag on): `Game.GetHearth` reads where it is bound (`GetBindLocation`), whether it is in the
  bags, its cooldown (`C_Container.GetItemCooldown`; 1.5 s or less is the global cooldown and counts as ready) and
  its cast. The Engine gives the planner `state.hearth` only when the stone is in the bags, bound, its cooldown read
  and the player alive, and the place of the bind is known: learned (`chardb.hearthSpot`, from `HEARTHSTONE_BOUND`
  or from where a cast of spell 8690 lands: a position over `Engine.HEARTH_MOVED` (200 yd) away within
  `Engine.HEARTH_ARRIVE` (60 s)) or the hub of that name (`Zones.BindSpot`). The full cooldown seen is kept
  (`chardb.hearthCooldown`). The five-second check (`Engine.CheckBuffs`) plans again when the stone becomes ready,
  or is used without a cast seen. The way to the current step is worked out live (`Travel:Route(a, b, stone)`): the
  current row reads "hearth to X" when the stone is ready, "hearthstone ready in N min" when the plan had it but it is
  not; the waypoint is the step, titled "Hearth to X: ...". Later rows say "hearth to X" in blue; the
  "XP per hour" tooltip names the bind and the route's uses. Flight points close to the route are judged from the inn
  for a leg that goes by stone. A timed step with a teleport in it is logged with `h = 1` (a jump of over
  `Tracker.JUMP_YARDS` and `JUMP_SPEED`, the cast, or a plan that had the stone), and only its work is learned;
  without the flag an unplanned hearth teaches a travel speed that is too low. The play log has a "hearth"
  event (not an overrule). `/ls status` names the bind and the stone's state.
- **Limits**: the stone goes on the first leg that is good enough, not the best one. Where to bind is not
  suggested. Other teleports (Astral Recall, mage teleports) are not used.

## Which zones are offered (`Zones.Shortlist`)

A zone of the character's side is offered from `Zones.EARLY` (1) level before its suggested range starts until two levels past its end, when it has a quest that gives XP now; the zone the character stands in and the one chosen by hand always. Up to `Zones.SHORTLIST` (9; 6 until 2026-11-18, raised at the user's request) are planned, those with most such quests first. A zone offered early never takes a place from a zone in its range: early zones come last, fill the places left, and get `Zones.EARLY_EXTRA` (1) more.

History: at first zones were offered one level early; on 2026-11-14 the user asked for none above their level (Swamp of Sorrows, 35-43, was offered at 34), and they were offered only from the bottom of their range. On 2026-11-18 two published Alliance guides (Sage, solo; MarkyMark, for a group) were compared with the planner section by section: Sage enters a zone before its range in 10 of 42 zone visits, 7 of them by one level; neither goes to Swamp of Sorrows or Arathi at 34. The user chose one level early again. Measured on that comparison (the guide's zone: our best start / in our top three / offered at all; the guide's turn-ins our route for the zone has), before and after: Sage 26% / 47% / 70%, 40% and 30% / 53% / 79%, 49%; MarkyMark 34% / 50% / 95%, 52% and 29% / 50% / 95%, 53%. Without the extra place (early zones taking a place in the six) a zone in its range was pushed off the list in several sections. Not benchmarked.

Nine against six (with the early rule, same comparison): Sage 33% / 56% / 84%, 50%; MarkyMark 29% / 50% / 95%, 53%. The level window, not the cap, is what usually limits the list: four imagined characters (levels 12, 24, 34, 44, nothing done, dungeons included) had 6, 8, 10 and 8 zones planned with six, and 7, 8, 11 and 8 with nine, in the same time within the machine's noise. In-game cost not measured.

## Dungeons

A dungeon run is planned like a zone and ranked with the zones (it shows as "Dungeon" in the
Zones tab). This reverses the original design, which left dungeons out.

- **Which dungeons**: 5-player dungeons with a known entrance and at least one quest: 18 on
  2026-11-13. Raids are left out. Sunken Temple, Blackrock Depths and Spire, Scholomance and
  Dire Maul are missing: their quests could not be matched to a dungeon (shared entrances, or no
  quests confirmed in Forever yet).
- **Which quests**: the ones ForeverDB players confirmed in Forever, plus the ones QuestieDB
  files under the dungeon's area. The two sources are matched by where the entrance is.
- **Wings** (`adapters/Wings.lua`, applied by `Merge.DungeonsFrom`): ForeverDB has one dungeon for
  Scarlet Monastery (Graveyard, Library, Armory, Cathedral), Dire Maul (East, West, North),
  Blackrock Spire (Lower, Upper) and Stratholme (Live, Undead). Each wing is planned as a dungeon
  of its own, under its own zone id (`-(100000 + 10 * instance map + n)`), with its own name
  ("Scarlet Monastery: Library"), level range, boss count (what a run costs), quests and door. The dungeon as a whole is no
  longer in `world.dungeons`, unless the wings' encounters do not add up to ForeverDB's boss count
  for it: then it stays whole.
  - *Levels*: T is the highest level among the wing's bosses (ForeverDB's observed level, else
    QuestieDB's). The range ends at min(60, T) and starts at the dungeon's start level moved the same
    way (T minus the dungeon's whole span), at least 2 under the end and never under the entrance
    minimum, which the wings share with the dungeon. A wing can set its own `lo` and `hi`.
  - *Doors*: a wing uses the dungeon's door, or the one QuestieDB has for it (Dire Maul's three, the
    Stratholme service gate).
  - *Quests*: every wing gets the dungeon's whole quest list and `Zones.WingSplit` shares it out, once
    per session, by the NPCs and objects each objective happens at (the wing's bosses, NPCs and
    objects in `adapters/Wings.lua`). A quest is in the earliest wing that can do all of it. One with
    nothing at any wing is in its giver's wing, else its turn-in's, else the first; one with no
    objectives and no giver in a wing is a lead-up, planned like any quest outside.
  - *A quest done in several wings* (the Scarlet Monastery's, with a kill in each of three) goes by
    objective: each objective in the earliest wing that can do it. Not taken yet, it is only in the
    first of them, accepted before the run and kept in the log (no turn-in), and worth that wing's
    share of its reward (`Zones.WING_SHARE`, false: nothing there). Taken, it is in every wing whose part
    is still to do, for no reward and no turn-in there. Once the other parts are done, a run of this wing
    completes it: a dungeon quest like any, with its turn-in. A wing's part never raises the level the
    wing is offered from (`Zones.DungeonFrom`).
  - *Class quests* inside a wing (see below) go by the same NPCs and objects; an NPC no wing lists
    counts for the first wing.
  - *Saved state*: a zone, route, quests taken along, way across or commitment saved under a dungeon
    that is wings now is dropped at login.
- **Prerequisites**: every quest that has to be done first to get a dungeon quest is planned too,
  wherever it is, up to 8 links back.
- **The plan**: lead-up quests, then every dungeon quest accepted, then one "Run <dungeon>" step
  at the entrance for all of them, then the turn-ins. A quest given or turned in inside the
  dungeon is placed at the entrance.
- **Shortlist**: up to 3 dungeons whose level range fits: from a quarter of the way into the
  suggested range (`Zones.DUNGEON_FROM`; 29-38 is offered from 31), or from the highest level
  one of its quests still to do asks for when that is more (`Zones.DungeonFrom`), to 2 above
  its top and that still have quests to do, or that have a quest in your log.
- **Assumptions, not measurements**: a run takes 15 minutes plus 6 per boss (30 minutes to 2
  hours); it has 20 kills plus 12 per boss, each paying an elite's XP at the dungeon's middle
  level shared by five. No time is charged for finding the group. Loot is not valued.
- Inside the dungeon the planner is paused, as in any instance.
- Zone plans still never include dungeon quests, with one exception: a dungeon or raid quest
  that is in the log and complete has only its turn-in left, and that is planned like any other
  turn-in (in the zone where it is, or carried along in an itinerary).
- A quest of the dungeon you have taken is never dropped from its plan as slow (`held`).
- A quest you have taken is planned in a dungeon's plan at today's level even when it is red, and red mobs are not looked at there: that plan takes no quest for a later level.
- **Class quests done inside** (`Zones.ClassInside`): a class quest of this class with an
  objective that can only be done in the dungeon (every NPC or object for it stands there and
  nowhere else, `Data.InstanceOf`, from QuestieDB's spawn areas; a dungeon whose door was not
  matched is matched by name for this) is planned with that dungeon, whatever dungeon it is
  filed under, with its lead-up. Done wholly inside, it is a dungeon quest like the others.
  Done only partly inside (`keep`), it is accepted before the run ("for the run; the rest is
  done elsewhere") and kept in the log: no turn-in step, no reward counted, never dropped as
  slow; once its part inside is done, it has nothing more to do there. Example: the paladins'
  The Test of Righteousness (1654) needs lumber from the Deadmines and a hammer from Shadowfang
  Keep: either dungeon's plan takes it in.
- A quest filed as a dungeon quest but with no objectives (a talk, like the first Test of
  Righteousness in Ironforge) is planned like any other quest: nothing of it is done inside.
- A dungeon plan also takes such a finished quest when it is not on the dungeon's own list (a
  follow-up started inside, like Return of the Ring): when its turn-in is on the map of the
  dungeon's door or on the map you stand on, or the quest belongs to the door's zone. Where
  in the route it is turned in is the planner's choice, like any turn-in.

## Class quests (`core/Classes.lua`)

A class quest chain that becomes available is suggested: one line in chat, and a row on the
window's Class tab, whose title glows until the tab is opened. Picked, it is the plan shown
until it is done, then the zones take over again.

- **What a chain is**: quests only some classes can take, this class among them (a classes mask
  that names every class does not count). They are found through the index (`Data.ClassQuests`,
  the mask is read in `Data.BuildIndex`) and grouped by what links them: prerequisites, next in
  chain, breadcrumbs, either-or siblings. A group is one chain, under its lowest quest id. Its
  name is its last quest within reach at your level. Repeatables and seasonal quests are left
  out, and so are quests this character can never take (race, side, a sibling taken, the chain
  done further on).
- **Available**: a quest of the chain is in the log, or can be taken now (level reached, the
  quests before it done, seen by Forever players). `sig` is the list of such quests; it changes
  when the chain moves on, and that makes the chain news again (chat once more, the tab glows).
- **Named** after the last quest of the chain its plan turns in, with that quest's level
  ("[12] Dead-tooth Jack"). A chain with a variant per race (the level 10 warrior quests of
  Stormwind, Ironforge and Darnassus are linked as either-or quests) is named after the variant
  planned.
- **Offered**: when something of it can be planned and the zone's route does not already do one
  of its quests (`Classes.InPlan`). Each offered chain is planned once, again when it moves on,
  when the level changes, or after 5 minutes (`Engine.CHAIN_REPLAN_AGE`); that plan gives the
  tooltip its figures. "Lost against leveling" is the chain's time less the time its XP would
  take at the best zone's XP per hour.
- **The plan** (`Classes.Plan`, `Planner.Plan` with `ctx.chain`): like a dungeon plan, from where
  you stand. The chain's quests and every quest that has to be done first (8 links back) are
  must-dos: placed whatever they pay, never dropped as slow. Nothing else is taken, not even a
  quest whose giver stands at one of the chain's stops, nor one in the log (decided 2026-11-15:
  an extra quest taken at a chain stop could lead away from the chain once accepted); the quests
  left out are not listed. No search: the route is built, improved and put in order as usual. A quest of the chain for a
  higher level waits under "Later" until you have taken it; an elite one is routed or listed as any elite quest is (routed once taken).
- **The Class tab**, shown only while it has something (a chain followed, on offer or turned
  off; the other tabs share the width): the chain followed ("Following"; right-click: back to the leveling plan),
  the chains on offer ("Available", lowest level first, the new ones marked "New" while the tab
  stays open; click: plan it, right-click: don't suggest it again; the tooltip gives where it
  starts, its quests and time, the zones, XP, the leveling time it costs and what needs a group
  or a higher level), and the ones turned off ("Not suggested"; click: suggest it again).
  The tab's title glows (a slow gold pulse and "New") while a chain on offer has not been seen
  there; opening the tab marks them all seen (`Engine.ChainsSeen`).
- **Following it**: the window's title is "Class quest: [level] name", the summary counts the chain's
  quests left. The move-on banner and the itinerary are off. The shown order is kept unless a
  new one is 5% better, as for a zone. The chain is planned before the zones are ranked; on
  the first plan of a session (login, /reload) it is shown at once, in the order saved with the
  character (`chainRoute`), and the zones are ranked behind it. The zone chosen before stays chosen and is where leveling
  goes on ("Then: back to leveling in ...", the best-ranked zone when none was chosen). Picking
  a zone on the Zones tab, or "Back to the leveling plan" in the options menu, leaves the chain.
- **The end**: when the chain's plan has no steps. Chat says why: done, the rest opens at level
  N, the next part is a group quest, or nothing more of it can be planned. Leveling goes on in
  the same job. A quest of the chain that leaves the log and is not done 2 seconds later
  (`C_QuestLog.IsQuestFlaggedCompleted`) was dropped: the chain is left, and offered again.
- **Saved with the character**: `chain` (the chain followed), `chainName`, `chainRoute` (its
  order: { chain, order }), and per chain
  `classChains[id]` = { told (chat said so for this `sig`), seen (the Class tab was open with
  this `sig`), never }.

## How a quest is modelled (`core/Model.lua`)

**Quests started by an item.** A quest that only an item starts (a dropped letter, a head, a deed) has no quest giver. The data's start spots for such a quest are where players happened to start it, so they are not used as a place to accept it: without the item it is listed with "starts from an item" and not planned. The addon looks at the bags (`Game.GetBagItems`, on `BAG_UPDATE_DELAYED`): while an item that starts a quest is there (the game names the quest where it can, otherwise the data does, `Data.QuestsStartedByItem`), the quest is planned with a "Start: <quest>" step where you stand, and the usual value check decides whether it stays. The first time such an item turns up, the chat says so once. The waypoint, the way there and the live distance go with the next step, since there is nowhere to walk for the Start step. Items already in the bags when the addon starts are not announced.


- **Pickup and turn-in**: Forever-observed spots first, then the NPC's or object's spawns. A
  quest with no known turn-in is assumed to end at its giver (marked as a guess).
- **Objectives**: for a quest in the log, remaining counts and finished objectives come from the
  game; the reward too when the client reports it. Otherwise counts come from data, then a
  default per kind (marked as a guess).
  - Kill: at the densest camp of the target, preferring camps near the giver. A quest's later
    objectives prefer the camp its earlier ones are in.
  - Item: the cheapest of its sources (drop, object, vendor). Kills needed for drops are the
    70th percentile for the drop rate. Without a rate, players' typical seconds per item.
  - Object: count x players' typical seconds per object.
  - Event and other: only where Forever players saw it done. An escort is an event of its own
    kind: see "Escort quests". One that only a player capture lists (QuestieDB and CMaNGOS list
    none for the quest) and that nobody saw done is taken as part of the turn-in, so the quest is
    planned as a talk. On Forever it is nearly always the talk or the delivery at the turn-in
    ("Deliver X to Y", "Speak with Y"), now and then an escort that ends there. 163 quests on
    ForeverDB 0.77.1 are like this; one is the paladin chain A Strange Artifact (78088), whose
    ForeverDB capture "x:1" made it unplannable. A dungeon-tagged quest with only such objectives
    is a talk on the way.
- **XP**: quest XP scaled for the level (classic rule), plus XP from the kills (classic formula,
  doubled while rested).
- **Not confirmed in Forever**: a quest that no ForeverDB player has seen and that has no reward
  in Questie's player traces is not planned until it is in the log (438 quests on 2026-11-13).
  Unless a quest that needs it is confirmed (it is all of that quest's prerequisites, or the
  only one): a follow-up seen in Forever shows the quest before it exists too, followed up to 8
  links (`Model.CONFIRM_DEPTH`). The paladin quest A Second Opinion (78090) is confirmed so by
  Earning Your Salt (78091), which lets its chain be planned to the end.
  QuestieDB carries such quests over from other versions of the game, for example Season of
  Discovery's "Duskwood Mission" quests. They are listed under Quests.
- **Red quests**: a quest 5 or more levels above you (red in the quest log) waits until it is orange
  (its level minus 4), also when you have taken it: it is planned after that level-up when the route
  gets there (see "Level-ups along the route"), else listed under "Later". Once complete, its turn-in
  is planned (the game lets you turn in a red quest). The game will not give you a red quest when its
  required level is above yours. Where the data has no required level (most Forever-only quests), it is
  taken to be 4 below the quest's level, or the lowest level a player was seen completing it at
  when that is lower (`Model.MinLevel`; Forever's "WANTED: Ghostmaw", level 42, shows a grey "!"
  at 36). Before 2026-11-28 a red quest was taken along at today's level when at least half of its
  objectives were in camps another planned quest visits anyway; that is gone (it worked a red quest
  while red, and flipped once the quest was accepted).
- **Red mobs where a quest is done** (2026-11-28, asked by the player: "look not only on quest when
  asserting whether the quest is red, but also the mobs that are around the location where the quest is
  done. if there are regular (non elite) red mobs - postpone the quest"). A quest waits, as for a later
  level, while a regular mob 5 or more levels above you (`Cost.RED_MOB`) spawns within 80 yards
  (`Cost.RED_MOB_YARDS`) of a stop of its work, its own targets included: until the level at which none of
  them is red (their highest level minus 4). Only work stops count, not where a quest is accepted or
  turned in. Regular: in QuestieDB rank 0 (not elite, rare elite, boss or rare), no services (vendor,
  trainer, quest giver...), friendly to neither faction (QuestieDB marks neutral beasts such as Stonetusk
  Boars friendly to both), known levels at most 5 apart (`Data.MOB_LEVEL_SPREAD`), at least 3 spots on
  the map (`Data.MOB_MIN_SPOTS`: a single named NPC is no camp). Its highest level counts (ForeverDB's
  observed levels first), since a 40-42 camp shows red 42s to a 37. QuestieDB also carries NPCs of other
  versions of the game: one outside the original game's ids (20000 on, `Merge.CLASSIC_NPC_TOP`) counts
  only when ForeverDB saw it in Forever or it belongs to one of Forever's own areas
  (`Merge.FOREVER_AREA_FROM`, 15000 on: Riverglades is area 16591). That leaves out, for example,
  Ashenvale's level-41 Nightmare invaders and Westfall's level-60 SI:7 Agents. Why 80 yards: a stop of
  work is the middle of the densest 150-yard cell of its spawns, so its camp's spawns are mostly within
  75 yards; further out is the next camp, which the route does not take you through. In Riverglades
  every Eastsea Buccaneer (41-42) has an Eastsea Musketeer (42-43) within 80 yards, and 56 of 189 an
  Eastsea Raider (44-45). Not looked at: mobs on the way to a stop, mobs across a zone border from it,
  and a dungeon's plan. Cost: the index learns which NPCs stand on which map in one pass over QuestieDB's
  NPCs (`Merge.MobNpcMaps`: 15,571 NPCs, four small fields each, 0.19 s on a desktop; QuestieDB's cache
  of them, about 5 MB, is handed back after); each map's spawns are read the first time a plan needs them
  (`Data.MobSpawns`) and kept in 20-yard cells with the highest level each (`Model.HighestMobNear`), so a
  check is 81 table reads. Not benchmarked.
- **Drops from several kinds of mob**: an item is taken from the kind another planned quest
  already has you killing, so both quests share one stop and one set of kills.
- **Left out of zone plans**: dungeon and raid quests (dungeon quests are planned under their
  dungeon, and a finished one gets its turn-in planned, see above), elite and escort quests when their options are off and you have not taken them, quests and mobs for a
  higher level, repeatables and seasonal quests, quests that start from an item, quests with an
  objective no database can locate.

## Play log (`core/Play.lua`)

The planner is judged on its own forecasts (`tests/bench.lua`). The play log is the other side: the same forecasts next to what play brought, and the moments the player overruled the plan. It is kept with the character (`LevelScoutCharDB.play`); `/ls play` prints it, `/ls play reset` empties it.

- **Forecasts.** When an itinerary comes in (so after a full plan), at most every `Play.FORECAST_EVERY` (600) seconds of play for the same zone, the XP the path promises inside 15, 30 and 60 minutes (`Play.WINDOWS`) is written down with the XP earned in the session so far. The path is the shown route up to where the itinerary leaves it, then the itinerary's later zones with their trips (`Play.Within`); a camp being worked when the window ends counts for the share done, the end-of-horizon credit for quests under way does not. When that much play has passed (`Play.Tick`, once a second from `Engine.TrackMove`), the XP earned since is written next to it, and how often the plan was overruled in between. A forecast whose path covers less than 90% of a window (the route ran out) is not compared for that window.
- **Time** is the Tracker's active clock: standing still for more than 15 seconds is not play. That clock starts anew with each game session, so a forecast is only settled in the session it was made in.
- **XP** is counted from `PLAYER_XP_UPDATE` (`Play.XP`): the difference to the last look; over a level-up the rest of the old level and the new XP, whether the game reports the new level first or the new XP first.
- **Events.** `zone` (the shown zone changed by hand: `Engine.SetZone`; `banner` when the banner had suggested it; older logs also have `back`), `stay` (the banner answered with "stay here": `Engine.StayHere`; `zone`, `to`, `reached`), `skip` / `unskip` (`Engine.Ignore`), `order` (a turn-in more than `Play.ORDER_FRONT` = 5 steps down the shown route), `extra` (a turn-in the shown route does not have), `banner` (the move-on banner came up or names another zone), `moved` (only in logs of older versions: the shown zone no longer changes by itself). `zone`, `stay`, `skip`, `order` and `extra` count as overruling the plan. `/ls play` says "stayed against the banner N times".
- **Snapshots by themselves** (`Engine.AUTO_SNAPSHOT`). A zone chosen by hand against the plan (not when the banner suggested it) and a skipped quest take a snapshot (see below), quietly, at most one every `Engine.AUTO_SNAPSHOT_EVERY` (900) seconds. It is asked for before the change is made, so its `before` view is what the player rejected; its `input` is the state the plan after the change was made from. The event carries the snapshot's id (`snap`), the snapshot `auto = true`. The last `Engine.AUTO_SNAPSHOTS` (3) are kept, apart from the ones asked for. The tests' game has this off (`game_env`'s `start`, `opts.autoSnapshot`): each one plans once more in full.
- **What it does not say.** Why the XP differs (slower kills, a death, a detour for a vendor, a quest that was not there): only that it does, and by how much when the plan was kept to. Accepting a quest the route does not have is not an event. A class quest chain being followed writes no forecasts.

## Snapshots and replay (`core/Snapshot.lua`, `tests/replay.lua`)

`/ls snapshot [note]` saves what a plan was made from and what was shown for it, with the character
(`LevelScoutCharDB.snapshots`, the last `Engine.SNAPSHOTS` = 5; written to disk at logout or `/reload`).
It cannot just copy the screen: the zones, the shown route and the itinerary usually come from different
runs (a quick re-plan changes the route only, the itinerary follows a full run), and the sets a state holds
(`completed`, `knownNodes`, `ignored`) are live tables that change in place. So the command notes a light
view of what is on screen (`before`), then asks for one full re-plan. That run's state is copied to plain
data as it is gathered (only while a snapshot is pending); when its plan job and its itinerary job have
both finished, what came out (`shown`) is recorded and saved. A run that is stopped is simply taken again,
so while the player is questing a snapshot can take a while; the chat message advises standing still. A
`/reload` before "saved" loses the pending snapshot.

The format is described in the header of `core/Snapshot.lua`. It holds no reference to a live table, no
function and no cycle (`Snapshot.Copy`); ids are written as differences ("12,3,1,40"), the account's drop
counts as one string, and the functions of a state (`tagOf`, `partyOn`) as their answers for the quests in
the log. `Snapshot.State` turns an input back into a planner state. Size: about 30-60 KB a snapshot.

`tests/replay.lua <SavedVariables file> [id]` loads the planner offline (the real QuestieDB, as the game
tests do), applies the settings that were saved, plans the input again as the Engine's full run does and
lists what differs: the zones (score, rate, route), the shown route step by step, the itinerary and the
banner. Exit code 0 when nothing differs, 1 when something does, 2 when it could not run. Options:
`--list`, `--settings=code`, `--zone=MAP`, `--cold`, `--account=PATH`, `--drops=account`.

What makes a replay exact: the search is seeded from its input (the zone, the level, the number of
candidates), the planner sorts what it iterates, and what is not an input is recorded. The warm start
each zone had is stamped on its plan (`warmSeed`, `warmWeights`) and replayed through a fresh memory; the
shown route's recipe is stamped by `Zones.PlanZone` (`seedOrder`, `seedFront`, `seedFirst`) and read as
`shown.made` (a ranked plan, a kept order with stops brought forward or the step in hand pinned, or a
fresh plan); a route with quests taken along is recorded as the recipe of the route without them plus the
set (`made.border`), and the set on screen before the run as `borderWas`, and the replay makes both again; a route with the
way across planned together is recorded as the recipe of the route without it plus the way across
(`made.seam`, `made.seamFront`), and the one on screen before the run as `seamWas`;
the previous itinerary's zones and the previous banner (`itineraryWas`, `moveOnWas`) are
what `Zones.Itinerary` and `Zones.MoveOn` read of the past. The commitment to the shown zone before the run
(`commitWas`, optional: older snapshots have none, which reads as a zone not picked by hand) is what `Zones.Commit` and
`Zones.MoveOn` read besides; the path in `itineraryWas` is the commitment's (`Zones.CommitPath`).
A snapshot's `shown` view also has `moveOn.reached` and `starts[].rough`. So with the same code, data, QuestieDB and
settings the figures agree to the last bit, and the tolerances (`R.TOL`) allow only for how numbers are
saved and the C library's rounding.

What is not replayed: the Engine's decisions (which zone is shown, whether its route was kept, pinned or
fresh or held, `Engine.KEEP_GOAL`, `Engine.HOLD_ROUTE`; a held route is replayed with `hold`) and class chain offers and flight stops are taken from the
snapshot; the view before the command (`before`) is shown and never compared; the answers of `tagOf` and
`partyOn` are frozen when the state is gathered (in the game they are asked a few frames later); zones
handed out again from an earlier ranking (`Zones.REUSE`, off) are flagged as not comparable. The script
prints both sets of versions: with other code, data or QuestieDB a difference may come from that alone
(check out the tag in `version.addon` for an exact replay). Not checked: that the game's Lua and libm round
as this one does (they can flip a near-tie), and that QuestieDB's race- or locale-dependent corrections do
not reach planning (offline QuestieDB runs as a Human on an enUS client).

Automatic snapshots are not built. They would call `Engine.Snapshot` from the end of the plan job in
`Engine.run`, for example when the shown zone changes by itself or the banner turns on, or from
`Tracker.OnPlan` when a finished step took far longer than planned. Such a trigger must be rate-limited
and must not fire from a snapshot's own re-plan.

## Files

| Path | Contents |
|---|---|
| `LevelScout/adapters/Merge.lua` | Builds the quest, NPC, object and item records at runtime from QuestieDB and the baked ForeverDB layer (docs/data-format.md) |
| `LevelScout/adapters/Wings.lua` | Hand-made: the wings of Scarlet Monastery, Dire Maul, Blackrock Spire and Stratholme (which bosses, NPCs and objects belong to which), split from their dungeons by Merge |
| `LevelScout/adapters/Data.lua` | The only reader of the records: getters, eligibility, the zone index, where regular mobs stand (`MobSpawns`), world tables |
| `LevelScout/core/Geo.lua` | Map points to world yards (and back, for a harbour), distance, spawn clustering |
| `LevelScout/core/Cost.lua` | XP scaling, mob XP, kill time, kills for drops, pace |
| `LevelScout/core/Learn.lua` | Online estimates: own pace, travel speed, drop rates (with a correction per data source), step-time model |
| `LevelScout/core/Roads.lua` | The walk graph: decoding `data/Roads_<continent>.lua`, the nearest node of a place, the yards along the graph between two nodes (balls and the portal overlay), the overlay's builder (also used by the import), the way itself between two nodes for the waypoint (`Path`, `Exit`) |
| `LevelScout/core/Travel.lua` | Walking, known flight paths, boats and zeppelins: the seconds (`Seconds`) and the legs behind them (`Route`) |
| `LevelScout/core/Model.lua` | One quest as stops and tasks; red mobs where it is done |
| `LevelScout/core/Planner.lua` | The route for one zone |
| `LevelScout/core/Objective.lua` | What the search maximises (the evaluator interface) |
| `LevelScout/core/Search.lua` | The search loop over a zone's route |
| `LevelScout/core/Memory.lua` | Plan memory between re-rankings |
| `LevelScout/core/Zones.lua` | Planning context, shortlist, ranking, move-on, order stability |
| `LevelScout/core/Classes.lua` | Class quest chains: which are available, the plan for one |
| `LevelScout/core/Play.lua` | The play log: forecasts against the XP that came in, and the events where the player overruled the plan |
| `LevelScout/core/Snapshot.lua` | A snapshot of the planning input and what was shown, and back to a planner state |
| `LevelScout/Engine.lua` | Reads game state, runs the planner in the background, publishes the view |
| `LevelScout/Tracker.lua` | Turns quest-log progress, kills, positions and finished steps into samples for `Learn`; keeps the step log |
| `LevelScout/Guide.lua` | The one waypoint (TomTom arrow, else the game's map pin) and the way to the current step from where the player stands, on foot along the walk graph (a spot 35 yards ahead) |
| `LevelScout/ui/Format.lua` | Step titles, durations, numbers, the way to the current step in words |
| `LevelScout/ui/Window.lua` | The window |
| `LevelScout/ui/Debug.lua` | The search view: the route on the map, numbered, with its steps listed, frame by frame |
| `tests/sim.lua` | Plans for an imagined character on the real data and prints the result |
| `tests/replay.lua` | Plans a snapshot from the game again and lists what differs |
| `tests/bench.lua` | Compares planner settings on eight imagined characters: route worth and CPU time |

## The window

**Inside an instance** the game gives no usable position, so nothing is planned and the waypoint is removed. The last route stays on screen, with "Paused inside an instance · the route goes on outside" above it, and its steps are brought up to date from the quest log on every log change: counts on work steps, "ready to turn in" on turn-ins, and on the dungeon's run step one line per quest ("Kobold Camp Cleanup: 3/10", "done", "not in the log"). Leaving the instance plans again as usual.

`/ls` shows or hides it. So does the round button on the minimap's edge (drag it to move it
around the minimap; the options menu can hide it), and the entry in the minimap addon list.

- **Header**: zone name ("Class quest: [level] name" while a class quest chain is followed);
  options, collapse, close. Drag to move (position is saved).
- **Quest levels**: an accept or turn-in step names its quests with their level in front, as
  the quest log does ("Accept: [12] Wolves Across the Border"): on the rows, the waypoint's
  title, the minimap button's tooltip and `/ls plan` (`Format.QuestName`).
- **Summary**: steps, time and XP of the route; XP per hour on the right.
- **Banner** (only when it applies): starting in another zone is at least 20% better over the
  next two and a half hours, after a zone you picked has been played in for 40 minutes; or the
  path planned for the zone is done ("Done here as planned"); or nothing is left here (see
  "Itinerary"). Click to switch, right-click to stay.
- **Route**: the current step on top with a live distance, then the rest. Quests accepted or
  turned in one after another at the same NPC are one row. Click a step to point
  the arrow at it; right-click to skip its quest. Steps after "Low value from here" are the slow
  tail. Where the current step is and how to get there: see "Getting to the current step".
- **Quests whose giver is in another zone or city** are planned like any other: the trip to
  the giver is part of the route, and the usual value checks decide. A quest worth the trip
  gets its accept step in the route; one that is not is left out as slow (Quests tab).
  - A step outside the zone being planned names its zone in a pale mint green ("In Alterac
    Mountains  ·  ..."), on every such row; on the current row the way there starts with it.
    The zone is the one the step's spot lies in (`Zones.ZoneAt`), not the map the spot was
    recorded on: Forever-observed objective spots can be on the continent map, which made
    camps in Stranglethorn read "In Eastern Kingdoms". Zone maps are rectangles and
    neighbours overlap (the north of Stranglethorn lies inside Westfall's rectangle), so the
    zone being planned and the zone you stand in win when their map contains the spot; only
    then the smallest map that does. In the game this is only the fallback: the game is asked
    first (`C_Map.GetMapInfoAtPosition` on the spot's map, up through parent maps to a zone
    of the data), which knows the real borders.
  - There was a "Get before you go" list: these quests named above the route, not weighed.
    Standing at the giver then moved the quest into the route, where it could be weighed out
    and vanish from both (Ansirem's Key). Removed: a quest is either in the route or left out.
- **Zones**: the zone you are working in is always first. The others follow, best first, with
  XP per hour over the next two and a half hours starting there, a bar, and what starting there
  would gain or lose against starting with your zone ("+12%", "-8%"; not shown under 5%). The
  best three other zones are planned again like your zone's path; the rest show "~" before the
  figure (a rough one) and no percentage. While you are inside your zone, the other zones are judged as if you left from its
  main hub, so walking around in it does not move their figures. Once you leave it, your real
  position counts. Click a zone to plan it.
- **Quests**: what the route leaves out, by reason. Click a quest to point at its giver; click a
  quest you skipped to bring it back.
  - **Search box** on top: type part of a quest's name to find it among the quests you can
    accept now (`Engine.FindQuests`, `Data.FindQuests`): your side, race and class, not done,
    not in the log, prerequisites done, seen in Forever, not repeatable, and your level: its
    required level, or, where the data has none, not 5 or more levels above you. Case,
    punctuation and spaces do not matter, and a few typos per word are forgiven (1 in words of
    4-6 letters, 2 in longer ones; `core/Find.lua`): the name itself first, then the typed text
    inside it, the whole name with typos, then every typed word at the start of a word of the
    name or within its typos. The index keeps every quest's name, required level, side and
    races (read in its one pass at login), so a search decodes only the best 300 matches
    (`Data.FIND_CHECK`); it takes 10-60 ms and runs 0.15 s after the last key. Up to 12 are
    listed, each with its giver, zone and the size of its chain.
  - Click one (Enter: the best): it becomes the plan with its chain (`Engine.PickQuest`,
    `Classes.ChainOf`: the quests linked to it by prerequisites, follow-ups, next in chain,
    breadcrumbs and either-or siblings, up to 40, through quests this character can take),
    followed like a class quest chain (only its quests) until done: the title reads
    "Quest: [level] name", and the Quests tab shows it on top (right-click: back to leveling).
- **Options**: re-plan, let LevelScout pick the zone, lock, size (4, 7 or 12 rows, or "Custom" after dragging the corner grip; picking it again returns to the presets), scale, reset
  position.

**Getting to the current step** (`Travel:Route`, `Guide.lua`, `ui/Format.lua`): the arrow
shows a direction; the window also says which zone the step is in and, when the planned way
uses a flight path, a boat or a zeppelin, where to board and where to get off.

- **How long a walk is** (`Travel:WalkYards`): a walk of 120 yards or more in a straight line
  (`ROADS_MIN`) is its length along ForeverDB's walk graph (`core/Roads.lua`, the data in
  `data/Roads_<continent>.lua`, format in docs/data-format.md). The graph is the Forever client's
  terrain as nodes and edges: no way into a mountain, round deep water, 28,845 nodes and 40,956
  edges on the Eastern Kingdoms, 30,158 and 43,622 on Kalimdor, 2,333 and 3,696 on the starting
  island. A place is reached from the nearest node (within 150 yards, `ROADS_SNAP`; dry first),
  and the walk is those yards, the way along the graph, and the yards from the last node. A
  shorter walk, and any walk the graph has no answer for, is what it was before (below).
  - What a yard costs: a yard along the graph counts 1; swimming (a water edge) counts
    `Travel.SWIM` (1.5) and deep water a further `Travel.ROADS_DEEP` (1.5); an edge off the roads
    counts `Travel.OFFROAD` (1: no bonus and no penalty for roads, a knob that may not go below 1,
    since a walk must never be shorter than the straight line). The seconds are the old ones: the
    yards at the character's speed, or mounted when that is faster (`walkSeconds`). A walk costs
    the same both ways: ForeverDB's one-way edges (a drop, a jump; 9% of its edges) are left out.
    Steep edges cost nothing extra; swims are counted at mount speed when the walk is ridden.
  - Why: the straight line times 1.25 made a long way round look short, and chose the wrong
    boat. Stormwind to the entrance of Razorfen Downs, with the flight points of the Eastern
    Kingdoms known, was planned by the boat from Menethil Harbor to Theramore Isle (976 seconds):
    Theramore's dock is 2,299 yards from the entrance in a straight line (2,874 with the detour)
    and Ratchet's 3,885 (4,856). On the graph the walks are 5,236 yards from Theramore's dock and
    5,761 from Ratchet's, only 525 apart, and the way to Ratchet's dock (flight to Booty Bay, boat)
    is about 114 seconds shorter than to Theramore's: 1,119 seconds against about 1,170. The route
    is now Booty Bay, then the boat to Ratchet.
  - How the graph's walks compare with the straight line (random pairs of nodes, exact search):
    the median is 1.5 to 1.8 times the straight line (1.4 on the starting island), and one pair in
    ten is 2 to 5 times when the pair is under 8,000 yards apart (a mountain or a bay in
    between). So 1.25 was short for the typical walk, not only for the ones round a mountain.
  - How it is fast enough. The planner asks for thousands of pairs per plan, and a search of the
    whole graph takes about 26 ms (Kalimdor). So every place gets one search of at most 2,000
    yards of walk around it (a ball, `ROADS_RADIUS`, about 200 nodes, 2 to 3 ms): it gives the
    walk to every other place it reaches, exactly, and the portals inside it. Places further apart
    go by the overlay: the import picks one portal per 400-yard square (on a road where there is
    one) and joins portals by arcs holding the real walk between them (about 1,100 portals and
    6,800 arcs on Kalimdor after a spanner has dropped an arc the others join within 1%); the
    walk is the cheapest way out of one ball by a portal, along the overlay, and in at the other
    (a short search over the overlay, kept for a place that is asked about again). The
    answer is the same whichever order places are asked in and from which end. Costs are whole
    half-yards, rounded up, so the walk is never shorter than the straight line. Measured against
    the exact search on random pairs of nodes (60 a band, three continents): inside a ball exactly
    right; by the overlay the walk is 0.4 to 1.6% too long on average and 3 to 4% for one pair in
    ten, from 2,000 to 16,000 yards and beyond; the worst of about 800 pairs was 27% (a pair 1,900
    yards apart in a straight line with a long way round, a long way from the nearest portal).
    A pair costs 5 to 8 ms the first time and nothing after; the caches hold 60,000 pairs a
    continent and start afresh when full. A graph is decoded the first time a long walk on its continent is
    asked (87 ms for the Eastern Kingdoms, 138 for Kalimdor, 14 for the island; about 2.6 to 3 MB
    each as numbers, and the data files are 1.1 MB), in slices at the plan's checkpoints.
  - `Land` and `NearestNodes` do not work out a walk they do not need: they look at the flights
    first, and at the flight masters nearest first (by straight line), and a walk is worked out
    only when no flight beats the straight line's seconds, which no walk can beat. Their answer is
    the same as working out every walk (a test checks it). The first ranking of a bench character
    is expected to take 15 to 50% longer (graphs and the first balls), and later rankings less,
    from standalone measurements; the benches were not run for this change.
  - Where the graph is not used (the old estimate below): no graph for the continent (an
    instance, a map the data does not know, so also the cities' insides that have none), a place
    more than 150 yards from every node, two places in different parts of the graph (the mesa of
    Thunder Bluff is its own part, an island) or that the overlay does not join, and walks under
    120 yards. A place with no node within 40 yards (in a cave, a building) is reached from the
    nearest entrance node within 200 yards instead, when there is one.
  - `Travel.ROADS = false` gives the walks as they were; so does a world without `roads` (the
    fixtures of most tests). The settings are part of the chain key, so changing one is seen.
  - Not done: steep edges cost nothing (not checked in the game); lifts are not edges of the graph
    (they are `links`); the walk is the path itself: stairs, doors and the real width of a
    street are not in it.
  - The bench cannot judge this change: each setting scores XP with its own walk times. What
    does is `/ls learn`, the "getting there" line, before and after: it should come closer to
    100% (and the travel factor closer to 1).
  - The old estimate, for the cases above and `ROADS = false`: the straight line times `DETOUR`
    (1.25), and for a walk of 1,000 yards or more in a straight line (`HUB_WALK_MIN`) also what
    ForeverDB's walk table says, when that is more. The table (`world.travel.hubs` and
    `world.travel.walk`) has the yards on foot along the terrain between pairs of nearby hubs:
    flight masters, quest hubs and transport ends, 291 hubs and 1,225 pairs; far hubs are joined
    by the shortest chain of pairs. A walk from a to b is at least the table's walk between the hub
    nearest a and the hub nearest b, less 1.25 times the two straight lines to those hubs. Where an
    end has a second hub within 1,000 yards (`HUB_SECOND_MAX`), the pair that says least is
    believed, so a hub behind a ridge does not make a walk look long.
    - Why it was added: the straight line made a walk over mountains look short. Stormwind to the
      door of Gnomeregan came out as 652 seconds on foot against 693 by flying to Ironforge, so no
      flight was suggested; the real walk goes round through the Burning Steppes. With the table it
      is 1,765 seconds on foot, and the flight is taken. (With the graph it is 14,543 yards, 2,078
      seconds at 7 yards a second, and the flight is taken too.)
    - It only ever makes a walk longer, and changes nothing inside one area (Ironforge to that
      door is the straight line as before). The danger tiers in the table are not used.
    - The walk to a flight master is checked against the table whatever its length. From the
      north of Ironforge, Menethil Harbor's flight master is under 1,000 yards away in a
      straight line and a long way on foot: the way to Hillsbrad came out as "fly Menethil
      Harbor to Southshore". Now it is the Ironforge flight master. (Checking every walk from
      300 yards was tried: it moved enough routes to break five real-data tests, for one case.)
    - `Travel.HUB_WALK = false` gives the straight line everywhere, as before.
    - Not done: the tram and the lifts are still not taken (see below), so Stormwind to
      Ironforge is always the flight.
- `Travel:Route(a, b)` gives the legs behind `Travel:Seconds(a, b)`: the same choice (both use
  `Land` and the same search over the links) and the same total.
  `{ seconds, mode, legs = { { kind = "walk"|"fly"|"boat", from, to, seconds, name, transport } } }`;
  `from` and `to` are `{ name, loc, node }` for a flight point or a harbour, `{ loc }` for the
  two ends. `Seconds` builds no legs and costs what it did before.
  - A flight is one leg from the first flight point to the last, however many points the path
    passes: the flight map takes a click on the far end and flies through the points between.
  - A flight ends at a flight point the character knows, and passes only known ones. It can
    start at a flight master of the character's side that is not known yet (`Travel.UNLOCK`):
    walking there and talking unlocks the point, and the flight goes on from it. Such a start
    is taken when the whole way (walk, 20 seconds, flight, walk) is shorter than every way from
    a known point; its leg's `from` has `unlock = true`, and the window and the waypoint say
    "unlock Lakeshire and fly to Darkshire", "New flight master: Lakeshire, fly to Darkshire".
    The planner's travel times use the same choice. Not counted: that the point, once unlocked,
    can be flown to later in the route (the plan is made again when it is unlocked). With no
    flight point known at all nothing changes; the "Flight paths unknown" tip is unchanged.
  - Links (boats, zeppelins, ferries, lifts, the tram) can follow one another, with a walk or a
    flight between them, and are used inside a continent too when the way without them takes
    `Travel.MIN_FOR_LINK` seconds or more (`Travel.CHAIN`; off: one crossing between continents).
    The times between the links are worked out once per set of flight points (`hops` in Travel.lua).
  - Flights before ships (2026-11-29, the player: "always prefer flights to ships if it is possible to get
    somewhere by flights rather ships"; `Travel.PREFER_FLIGHTS`): a ship (a link whose name starts with a word of
    `Travel.SHIPS`, "Boat", "Zeppelin", "Airship", or has "ferry" in it; lifts, the tram and portals are not
    ships) costs `Travel.SHIP_PENALTY` (300) seconds more when the way is chosen, so a flight is taken over a
    ship when it is at most that much slower for each ship it does without. Two gates: with no flight point
    known the penalty is 0 (the fastest way, as before), and when the way on land is a walk the links compete on
    real seconds, so a ship is given up for a flight, never for a walk. Only the choice is penalised: `Seconds`
    and `Route` report the real seconds of the way chosen. In `hops`, `between` holds the cost and `secs` the real
    seconds; the penalty and which links are ships are part of `chainKey`. Off: the fastest way, as before.
  - Land masses (`world.travel.comps`, a grid of land-mass ids per continent): there is no walk
    between two land masses that links of our side join, directly or through a third (the
    mainland, Rut'theran Village and Teldrassil; for the Alliance the mainland and Feathermoon's
    island). `Walk` is `math.huge` there and only flights and links make the trip
    (`Travel.LAND_MASSES`, `T:Apart`). An island nothing goes to is still walked (swum) to.
  - Round the water (`Travel.LAND_PATH`): when the straight line of a walk of up to 4,000 yards
    leaves the land on the land-mass grid, the cheapest way over the grid's 400-yard cells is
    found (A*; a cell of water or a step between two masses costs `Travel.SWIM` = 1.5 times its
    length, swimming being two thirds as fast), less one cell for where the ends are in theirs,
    times `DETOUR`; the walk is at least that. Remembered per pair of cells. In 7,200 sample
    walks in eight coastal zones it made 9% of them longer, by up to 50% (walks across open
    sea); none of the walks along a coast or over a lake changed: the grid is too coarse for those.
  - On foot or mounted (`Travel.New`'s `ride`, `Travel.MOUNT_UP`): the speed on a mount is
    learned apart from the speed on foot (`Learn.RIDE_KEY`; the Tracker's samples say which).
    Once the character has been seen riding, a walk takes the shorter of on foot and 3 seconds
    plus the ride. Not known: where mounts cannot be used (caves, buildings), and that a mount
    comes at a level later in the plan.
  - The Deeprun Tram is a setting (`chardb.tram`, the window's menu): on, off, or auto, which
    takes it only while the flight between Stormwind and Ironforge is not known (`Travel.New`'s `tram`).
  - A boat leg's kind and ends come from the link's name ("Boat between Menethil Harbor and
    Theramore Isle"). A link named otherwise ("Freewind Post lift") has no end names.
  - As before, links are only used between continents (the tram and the lifts are in the data
    but `Seconds` never takes them).
- The way is worked out for the current step, from the player's live position, with the
  travel object of the shown plan. It is not stored in the plan.
- **Flight points to unlock** (`Zones.FlightStops`, shown by the window, not part of the plan):
  a flight point of your side that the character does not know and that the route passes
  close to gets a row of its own in the route, "Flight point: Thelsamar". It is listed when
  the smallest detour anywhere in the route (on foot, the 20 seconds with the flight master
  included) is at most 3 minutes (`Zones.FLIGHT_DETOUR`), at the first place within 30
  seconds of that smallest detour (`FLIGHT_SOON`): a route often passes a flight master
  several times, and the sooner it is unlocked the sooner it is used.
  - A stop before the first step is where the waypoint goes ("New flight point: Thelsamar"),
    and its row is the highlighted one. Once the point is learned the route is planned again
    and the row is gone.
  - Click: point the arrow at it. Right-click: leave it out (`LevelScoutCharDB.skippedNodes`).
  - Nothing is listed while no flight point is known at all (the flight map has not been
    read: every point would look new).
  - Limits: it earns no XP and is not weighed by the planner, so the route's times and XP per
    hour do not include the detour. It is worked out when the route is planned, from where
    you stood then.
- **A row clicked in the window** (`Guide.Show`: a later step, a flight point) gets
  the same treatment: the way to it is worked out with the last plan's travel object, the
  waypoint goes to the flight master or harbour first, and to the step once the ride has
  begun. That row is the highlighted one while the arrow is on it (`Guide.Pointed`), not the
  route's first step. It stays so through
  new plans (a flight, a zone change and quest events all plan again) as long as what was
  clicked is still in the plan: the same flight point, a step with the same title or at the
  same spot, on the same map. Once it is gone (the quest
  was accepted) the arrow and the highlight go back to the route's first step.
  - `Guide.Follow(step, title, travel, keepPointed)`: the Engine names the current step on
    every publish, and says whether the step pointed at by hand is still in the plan.
  - `Guide.Tick()`: once a second (the Engine's frame timer, the one that samples the travel
    speed) the way is worked out again. `Guide.Trip()` is the result, for the window.
- **Waypoint**: when the way has a flight or boat leg, the waypoint points at where the first
  one starts, titled "Flight master: Lakeshire, fly to Darkshire" or "Boat: Menethil Harbor,
  ride to Theramore Isle". Once that leg is behind (the way from the new position is a walk), it
  points at the step, with the step's title. A harbour's map point comes from `Geo.OnMap` (the
  smallest map that contains it).
- **Along the walk** (`Guide.PATH`): on foot the waypoint is not the place itself (the step, or the flight master
  or harbour the way starts at) but a spot 35 yards ahead on the way there along the walk graph
  (`Guide.LOOK_AHEAD`, the figure of ForeverDB's arrow), so it leads round a hill or a lake, not into it. Its
  title is the place's, as before; only where it is changes.
  - The way: from the node nearest to where you stand to the place's node (`Roads.Snap`), by an exact search
    (`Roads.Path`, A*: the straight line is a lower bound, since no yard costs less than one), then on to the
    place itself (a step in a cave lies past its entrance). You are put on the way at its nearest point among the
    35 yards behind where you were and the 105 ahead, so a nearest node behind you does not turn the arrow round.
    A place further than a ball (2,000 yards of walk, `ROADS_RADIUS`) is searched only as far as where the
    planner's own way leaves the ball (`Roads.Exit`: of the portals its overlay way can go out by within 1% of the
    least (`Roads.EXIT_SLACK`), the furthest), and again from where you are when you are within 140 yards of that
    end: every search stays inside one ball. (An exit closer than 140 yards, never seen in the data, gives way to
    a search of the whole way within `Guide.PATH_EXPAND`.)
  - Worked out again for another place, and when you are more than 35 yards off the way (`Guide.OFF_PATH`) and
    nearest another node than it started from, at most every 3 seconds (`Guide.RETRY`; so too a place that had no
    way). A new plan for the same place keeps the way.
  - Straight at the place, as before: within 35 yards of it, in the air, while the way starts with the
    hearthstone, inside an instance or on a map the data does not know, a continent without a graph, you or the
    place more than 150 yards from it, two parts of it, `Travel.ROADS` or `Guide.PATH` off. The graph is the
    plan's own (`Travel:RoadGraph`): the guide never decodes one (a hitch of about 0.1 s).
  - The waypoint moves once the spot has moved 10 yards (`Guide.NUDGE`): a move is a remove and an add in TomTom,
    or a new map pin, about once a second or two while you walk. TomTom's arrival distance (15 yards) is never
    reached at a spot ahead and its clear distance is 0, so it never removes one. TomTom's distance under the
    arrow and its pins on the world map and the minimap are the spot's; the distance on the current row is the
    walk to the step along the way (`Guide.Distance`), or the straight line while the waypoint goes elsewhere
    first (a flight master) or straight.
  - Cost (standalone, this machine; timings varied threefold between runs): a search inside a ball 0.1 to 0.5 ms
    on average on the three continents, at most 2 ms and 805 nodes (300 pairs each, always the exact search's
    yards); a far place's exit and the search to it 0.05 to 0.3 ms after the walk the guide works out anyway, up
    to 3 ms with a new overlay tree. Far pairs: the spot 35 yards ahead is the whole exact way's in 95 to 100% of
    them, more than 20 yards off in 0 to 4% (at most 70). A search of the whole way would cost a median 8 to 10 ms
    from 3,000 yards and up to 50 ms, and a cap of 4,000 nodes would give up on a quarter of them (12 ms each):
    that is why a far way goes by parts. `Guide.PATH_EXPAND` (4,000 nodes) is a guard the data never reaches.
  - Not done: the step itself has no pin of its own on the maps while the arrow is on a spot (a second, arrow-less
    TomTom waypoint could keep one).
- **No flicker**:
  - the waypoint is set again only when its place or title changes (`Guide`'s key), so a
    changed time moves nothing; on foot the spot ahead moves it only once it is 10 yards on
    (`Guide.NUDGE`, see Along the walk);
  - a different way (other flight points, another harbour, no flight any more) is taken up
    only when it has come out twice in a row (`Guide.SETTLE`), so about two seconds after it
    first shows; a new current step is taken up at once;
  - once a flight has begun the waypoint goes to the step itself (the flight master is behind
    you), and nothing is worked out in the air, so the flight points passed underneath are
    not offered. A flight is recognised from the game (`UnitOnTaxi`) or, where that is
    missing, from moving faster than 20 yards per second between two looks
    (`Guide.FLIGHT_SPEED`). On landing the way from there is taken at once;
  - a click on a row points the arrow by hand; it stays there until the next plan is
    published, while the way goes on being worked out for the window.
- **Current row**: a line of its own above the step's detail, only when there is something to
  say:
  - another zone, on foot: "In Duskwood";
  - a flight: "In Duskwood  ·  fly Lakeshire to Darkshire  ·  4 min" (the time is the whole way
    from here); without "In ..." when the step is in the zone you are in;
  - a boat: "In Dustwallow Marsh  ·  boat Menethil Harbor to Theramore Isle  ·  9 min";
    several legs are joined with "then";
  - the step is in the zone you are in and the way is a walk: no line.
  The zone is the map name of the step's location (`Game.MapName`; `Zones.Name` first). The
  line coming or going changes the row's height, so the list is drawn again then (`UI.Tick`);
  a change of words is put in place. A long line is given the room it wraps into, from an
  estimate of the small font's character width (`TRIP_CHAR_W`): not checked in the game.
- **Tooltip** of the current step, under "Travel", when the way is more than a walk: "From
  where you are" with the total, then the legs with their times: "Walk to the flight master in
  Lakeshire (Redridge Mountains)", "Fly Lakeshire to Darkshire", "Walk to the boat in Menethil
  Harbor", "Boat Menethil Harbor to Theramore Isle", "Walk to the step".
- **Later rows**: "In Westfall  ·  " in front of the detail of a step whose zone is not the
  zone of the step before it (worked out when the list is drawn; no flights).
- Limits: the live distance on the current row is still the straight line to the step, not to
  the flight master. The row's time is the planned one (from where the plan was made); the
  trip line's time is from where you stand now. The way is a walk again as soon as walking is
  under four minutes (`MIN_WALK_FOR_FLIGHT`), as in the planner. None of this has been tried in
  the game: that `UnitOnTaxi` exists, that the flight master's map point from the data is where
  he stands, how the harbour pin lands, the height of the row.

**Progress while planning**: a 3-pixel gold bar along the footer's top edge, and in the footer
(in place of "Planning...") what the planner is doing: "Ranking zones: Duskwood (3 of 9)",
"Searching for a better route: round 40 of 120", "Putting stops in their best order",
"Checking the shown route", "Planning the next two hours". Collapsed, the bar sits at the
window's bottom edge without text. It lies over the layout and moves nothing.

- The planner reports through an optional callback (`ctx.progress(stage, done, total, what)`,
  set from `state.progress` in `Zones.Context`); the core files know nothing of the window, and
  plans are the same with and without it.
- `Engine.lua` turns the reports into `view.progress = { fraction, text }`. On a full re-plan
  the bar is shared out as: ranking the zones 75% (equal parts per zone; inside a zone a tenth
  for building, most for the search, the rest for tidying), the check of the shown route 5%,
  the itinerary 20% (`Engine.SHARE_RANK`, `SHARE_CHECK`). Measured on six characters, the
  itinerary took 1% to 40% of the ranking's time and the check under 10%, so the bar can jump
  or pause near the end. A quick re-plan: the shown zone's plan 70%, the check 30%. The
  fraction never goes backwards.
- The zones and the route are shown as soon as the ranking and the check are done; the bar stays
  while the itinerary (and the search view's recording) is worked out in a job of its own, and
  the move-on banner uses the itinerary from before until the new one is in. A new plan job
  stops that job, and it is worked out again afterwards from the newest plan.
- `view.progress` is updated on every report, but the window is told at most every 0.15 s
  (`Engine.PROGRESS_EVERY`, by `Game.Now()`), through `Engine.OnProgress`. That call
  (`UI.Progress`) only sets the bar's width and the footer text: no redraw of the rows.
- It is cleared when the job ends, also when it fails. `Engine.PROGRESS = false` switches it off.
- Only a plan that may change the route shows it. A plan while the route on screen is held is quiet
  (see "The route is held"): no bar, no "Planning..." in the footer, and the next hours after it are
  worked out quietly too. When such a plan finds the route broken, well ahead or used up, the bar
  comes on at that moment ("Planning the route") and stays to the end, as for any plan. A bar left by
  the next hours of an earlier plan goes at once when a quiet plan stops them.

The window uses the game's own look: the tooltip border and background, the quest "!" and "?"
icons and the cursor icons for kill, collect and use, the quest-log highlight, gold titles and
the game's close button. These art files are named by path and have not been checked on the
Forever client: a missing one shows as a solid green square.

**Skipping a quest**: the "Skip" button on the current step, or right-click on any step. An
"Undo" row stays on top of the route for two minutes afterwards. Skipped
quests are listed under Quests ("Skipped by you"); click one to bring it back. A skipped quest
that gets completed anyway has its turn-in planned, and it leaves the skipped list when turned in.

## Search view (debug)

`/ls debug`, or "Search view (debug)" in the options menu, opens a second window that shows how the search arrived at the route (`ui/Debug.lua`).

- **Window**: drag the title area to move it, the bottom-right grip to resize it (from 592 x 382). The size and place are kept across `/reload` in `LevelScoutDB.debugWindow` (`w`, `h`, `pos`); a saved size is clamped to the limits. The map uses the space left of the steps list and keeps the zone map's 3 by 2 shape.
- **Map**: the route drawn over the zone's map, gold at the start to blue at the end. Each place on the route is one marker, coloured by its first step's kind (accept, work, turn in) and labelled with the numbers of the steps done there, in route order: "4", "3,4", "3-5", at most three runs and then "+N". Stops within 0.6% of the map of each other count as one place. The start is the larger white square, unnumbered. Stops on other maps are not drawn and break the line.
- **Steps list** (right of the map): the shown frame's route, step by step: number, kind (ACCEPT, KILL, COLLECT, TURN IN, ...), what to do (`Format.StepTitle`) and, below, the NPC or the quests. It follows the slider; the wheel over the list scrolls it.
- **Hover**: hovering a row lights up its marker; hovering a marker lights up its rows and lists its steps in a tooltip; clicking a marker scrolls the list to its first step.
- **Frames**: the route as first built, one frame per search round, then the final route. A round's frame says what was taken out (marked red on the map), how many of those went out because the removal left them before their level ("2 for a level"), and whether the result was a new best, better, slightly worse but kept, or undone.
- **Slider, Play, mouse wheel over the map**: step through the frames. The view opens on the final route.
- **Curve**: what each round's route was worth (grey) and the best so far (gold), with a marker at the shown frame.
- While the view is open, the engine plans the shown zone once more from scratch on every re-plan to record the search. Closing it stops that. Recording does not change the plan.
- Each recorded stop also carries a short description (kind, target, quests), made once per stop and shared by the frames: about 16 bytes per stop per frame.
- Dungeon plans are not searched, so there is nothing to show for them.

Not verified in the game: the map art (`C_Map.GetMapArtLayers` / `GetMapArtLayerTextures`; a plain dark background is used when they are missing), line drawing (`CreateLine`; without it only the stops are drawn), the slider's look, the resize grip and its art, the wheel reaching the list rather than the window, the markers' outlined numbers and their tooltip, and `OnLeave` when a hovered marker is hidden during Play.

## In-game checks

None of this has run in the game. The tests drive the engine and the window against mocked game
calls, which proves the code paths run, not that the client behaves as mocked.

1. Log in. Expect a LevelScout window with a route within a few seconds, and no Lua error.
   If there is an error, paste it.
2. `/ls status` — expect `planner: ready` and `waypoint: tomtom` (or `map` without TomTom).
3. `/ls plan` — paste the output; the first step should be something sensible near you.
4. Check the window: text not cut off or overlapping, rows readable, tabs switch, the mouse
   wheel scrolls, dragging the header moves it, the position survives `/reload`.
5. Accept a quest, make progress, turn one in. The route should update within about 2 seconds
   each time, and the arrow should follow the first step.
6. Flight paths. Until a flight map has been seen, the Zones tab shows a "Flight paths unknown"
   tip, the current step's way line ends with "on foot: flight paths not known yet" when the
   step is in another zone (its tooltip says to open a flight master's map), and chat says so
   once per character. Discovering a new flight point records it on the spot when you stand within 150 yards
   of its flight master (chat: "Learned flight point: <name>"); otherwise the tip asks you to
   open the flight map. This relies on the `UI_INFO_MESSAGE` event carrying the game's
   `ERR_NEWTAXIPATH` text, which is not verified on this client.
   Open a flight master's map. While it is open (no `/ls replan` needed) the route should be
   planned again with the flight points it lists, and when the way to the current step starts
   with a flight, its destination should be marked on that same map, not only on the next
   opening. The points are read when the map opens, again every 0.3 s for as long as it is open
   (`Engine.TAXI_LOOKS`: a point just discovered can be listed a moment late) and once more when
   it closes, from the flight map's own map, the zone's map and the maps above it. New points
   re-plan the shown route at once (`Engine.ReplanNow`: no debounce, and only the shown route,
   however old the ranking: the zones are ranked right after), and its
   way to the current step is taken at once (`Guide.Follow`, `fresh`), without the usual settling.
   `/dump LevelScoutCharDB.knownNodes` should list node ids.
7. Enter a dungeon: the window should say it is paused, and the waypoint should go.
8. Watch the frame rate while it plans (`/ls replan`). It should not hitch.
9. Learning. Solo, on a "kill N" quest, kill four mobs in a row, then `/ls learn`: expect
   "time per kill: N% of players' typical (3 samples)" or close. On a "collect N" quest whose item
   drops from mobs, kill and loot a few, then `/ls learn`: expect a line such as "Boar Hide from
   Boar: 1 in 4 kills". If no such line appears, `PARTY_KILL` is not usable here (see findings.md
   section 6) and drop rates are not being learned.
   After a few finished steps, `/ls learn` should also show "plan accuracy: N steps took X% of
   the planned time (median)"; paste it.
   Run for a minute without stopping, then `/ls learn`: expect "travel speed: N% of the typical
   run speed, X yards per second (5 samples)" or close, near 100% on foot. Take a flight path:
   the sample count must not go up during the flight. `/dump UnitOnTaxi("player")` in the air
   and `/dump IsMounted()` on a mount should both print true.
10. Getting to a far step. With flight points known, pick a zone a flight away (Zones tab). The
   current row should gain a line such as "In Duskwood  ·  fly Lakeshire to Darkshire  ·  4 min",
   the arrow should point at the flight master with the title "Flight master: Lakeshire, fly to
   Darkshire", and after landing (within a few seconds) the arrow should point at the step and
   the line should go or shrink to nothing. The arrow must not jump during the flight. Check
   that the row's text is not cut off.
11. The earlier `/dump` list in findings.md section 6 is still open, in particular
   `GetQuestLogRewardXP`.
12. Class quests. At a level where a class quest opens (10 for most classes), expect one chat
   line ("Class quest [level] X is now available") and the Class tab's title glowing with "New".
   Open the tab: the glow should stop, and the chain's row should show "New"; its tooltip should
   name the giver and the zones. Click it: the title should read "Class quest: [level] X" and the
   route should start with the chain. Abandon a quest of the chain: chat should say
   "You dropped ...", and the leveling route should come back. Check that the tab titles fit
   (four tabs now) and that the glow is visible but not distracting. This relies on `QUEST_REMOVED`
   passing the quest id and on `C_QuestLog.IsQuestFlaggedCompleted`, neither checked on this
   client.
13. Quest search. On the Quests tab, click the box and type part of a quest's name with a typo
   ("missng diplomt"): the list should show it within a moment, with its giver and chain. Typing
   should not stall the game. Enter, or a click, makes it the plan ("Quest: [level] name"). Check
   that Escape clears the box and leaves it, and that keys typed there do not also move the
   character (the box must take the keyboard while it has focus).
14. Snapshots. `/ls snapshot test`: chat says "Taking a snapshot ...", then within a few seconds
   "Snapshot N saved". `/reload`, then run `tests/replay.lua` on the character's
   `SavedVariables/LevelScout.lua` and paste the RESULT line and any differences.
15. Search view. `/ls debug`: drag the bottom-right corner; the map, the curve and the steps list
   should follow, and the map should keep its shape. The numbers on the map should stay readable
   where steps pile up (one marker for one place: "3-5"). Hovering a row of the list should light
   up its marker, and hovering a marker its rows, with the marker's steps in a tooltip; a click on
   a marker should scroll the list to it. The wheel should scroll the list when the mouse is over
   it and step the frames elsewhere. After `/reload` the window should come back with the same
   size, in the same place.
16. Quests across a zone border (`Zones.BORDER`). At a border with a delivery (Westfall to Redridge,
   Elwynn to Dun Morogh via Stormwind, Hillsbrad Horde to Thousand Needles via Thunder Bluff): the
   accept shows with "finished in <zone>", the turn-in shows under "Then:", and the tooltip of the
   "Next 2 hours" row names how many quests are taken along. The accept stays through quick
   re-plans (kill progress) and keeps its place; it is never put before the step in hand unless you
   stand at its giver. Auto-accept takes it; after moving on, the turn-in is in the new zone's route
   and auto turn-in hands it in. `/reload`: the same route, accept included. Right-click skip removes
   it; walking past it and finishing the zone raises the banner without errors (the zone stays shown). When the next itinerary goes
   elsewhere: the accept disappears at once if not taken; if taken, the quest sits in the log and is
   turned in when its zone is planned. Compare the itinerary job's time ("Planning the next hours")
   with and without a set to take along. `/ls snapshot` with a set on screen, then `tests/replay.lua`:
   no difference reported.
17. The way across a zone border, planned together (`Zones.SEAM`; off by default: turn it on first with `/run LevelScout.Zones.SEAM = true`). With an itinerary into a
   neighbouring zone (Elwynn and Dun Morogh or Westfall, Tanaris and its neighbours): the tooltip of
   the "Next 2 hours" row says the way was planned together; the last steps before "Then:" end nearer
   the border, and quests near the border may be added. Through quick re-plans the order stays and
   the step in hand stays first. When the new last step is done the banner says "Done here as planned" (the zone stays shown). `/reload`: the
   same route. When the next itinerary goes elsewhere the plain route is back at once. Compare
   "Planning the next hours" with and without it. `/ls snapshot`, then `tests/replay.lua`: no
   difference reported.
18. The hearthstone (`Planner.HEARTH`; off by default: turn it on first with `/run LevelScout.Planner.HEARTH = true`).
   Out of combat, `/dump` these and paste the results:
   1. `GetBindLocation()` in a town inn and in a city. Do the names match the hubs ("Lakeshire", "Stormwind City")?
   2. `C_Item and C_Item.GetItemCount(6948), GetItemCount and GetItemCount(6948)`.
   3. `C_Container and C_Container.GetItemCooldown(6948)`, right after a hearth and again when it is ready. This
      gives the cooldown's length on Forever: 3600 in vanilla, 1800 later, or something else. Is any value secret?
   4. `C_Spell and C_Spell.GetSpellInfo(8690)` (`castTime` in ms; expect 10000) and `GetSpellInfo and GetSpellInfo(8690)`.
   5. Do `HEARTHSTONE_BOUND` and `UNIT_SPELLCAST_SUCCEEDED` (unit, castGUID, spellID = 8690) fire?
   6. Is there a loading screen for a hearth on the same continent? How many seconds pass from the end of the cast
      to a readable position at the inn? That is the true `HEARTH_LOAD`.
   7. Does the cooldown run while logged out? (`GetItemCooldown` after a relog.)
   8. Where does the hearth land relative to the hub point?
   9. What do items 282006 ("Crumbling Hearthstone") and 278162 ("Pouch of Chipped Hearthstones") do, and what is
      Astral Recall's cooldown?

   Then bind at an innkeeper: `/ls status` names the inn ("hearthstone: Lakeshire (learned), ready"). With a far
   step and the stone ready, the current row reads "hearth to <inn>", the arrow stays on the step and is titled
   "Hearth to <inn>: ...", and after the hearth the route goes on from the inn (`/ls play` counts the use). With the
   stone on cooldown the row says "hearthstone ready in N min" where the route had it. Check that `/ls learn` is not
   lowered by a hearth taken during a step.
19. The zone you took, and the banner (`chardb.commit`). Pick a zone on the Zones tab. For the next 40 minutes of play
   (or the time its path plans there, if shorter) no banner about a better start should come up; the "Next" row's
   tooltip says when one may ("Another zone is suggested after ..."). Do the planned leave step of the path: chat says
   "Done in <zone> as planned: <next> is next ...", the banner reads "Done here as planned. Next: <next>", and the
   shown zone does not change. Right-click the banner: it goes, and `/ls play` counts "stayed against the banner once".
   Click the banner instead: the next zone is shown and is kept in turn. Skip the leave step's quest by hand: the banner
   must not say the path is done. Use a zone up (all its quests done or skipped): the zone stays shown with "Nothing left
   here" and the next zone's steps under "Then:", the banner says "Done here. Next: ...". `/reload` in the middle: the
   same zone, the same wait (it goes on from the time played), the same order of zones. `/ls snapshot`, then
   `tests/replay.lua`: the banner and "Commitment" line are reported, no difference.
20. The arrow along the walk. With TomTom, walk to a step with a hill, a lake or a river in between: the arrow
   should lead along the way round it, about 35 yards ahead of you, keep the step's title, and move on as you walk
   without flickering; the current row's distance should count down the walk, not stay near 35. Walk 50 yards off
   the way: within a few seconds it should lead from where you are. Within 35 yards of the step it points at the
   step. With the way starting at a flight master it should lead there the same way, titled as before, and point
   straight at the step in the air. Without TomTom the map pin should do the same. Watch the frame rate when a new
   step comes up and when you leave the way: no hitch.

### QuestieDB as a runtime dependency

LevelScout now reads quests, NPCs, objects and items from the installed QuestieDB (it used to
ship a copy). After `/reload`, with QuestieDB 1.1.1 enabled:

1. **No error, one line of status.** No Lua error at login. `/ls status` should print
   `data: client build 1.60.1.70938, ForeverDB 0.60.4 (data ..., baked ...); QuestieDB 1.1.1
   (contract 4)` and, a few seconds after login, `index built: 5133 quests, N ms of work over
   M frames (X s)`. Paste that line: N is the real cost of reading QuestieDB in the game (the
   offline estimate is 100–150 ms of work, half a second or so of wall time; the old build took
   about 15 ms). The window should go from "Reading quest data" to a route within a few seconds,
   as before.
2. **Frame rate.** Watch the frame rate for the first seconds after login and during `/ls replan
   fresh`: no hitch (the index yields every 4 ms; the one-off parse of QuestieDB's drop tables
   runs inside it).
3. **Zone ranking.** Zones tab: the zones and dungeons ranked for your level should be the same
   list, in about the same order, as the build before this change showed for the same character
   (the records are the same, so only the timing can differ). Dungeons should list their quests.
4. **Route and quest givers.** Pick two or three steps of the route and check in the world:
   the pickup and turn-in NPCs are where the arrow points and are the right faction's NPCs
   (`/ls quest <id>` prints the starters, finishers and objectives with their count sources).
   For a Horde character, try quest 84395 (Undead Potatoes): its turn-in should be Oran
   Snakewrithe in Undercity, not Jennea Cannon in Stormwind (QuestieDB's faction correction).
   For a class quest, check that only your class's quests appear.
5. **Drop rates.** On a "collect N" step, `/ls quest <id>` lists the drop sources with rates and
   their source (ForeverDB, QuestieDB correction, CMaNGOS, Wowhead): they should be non-empty for
   ordinary mob drops, and the step's time in the route should look plausible for the rate.
6. **Memory.** `/run UpdateAddOnMemoryUsage() print(GetAddOnMemoryUsage("LevelScout"),
   GetAddOnMemoryUsage("QuestieDB"))` after the first plan: LevelScout should be close to what the
   build before this change showed (offline: about 10% more); QuestieDB's number now includes
   what it decoded for LevelScout (offline: 2–3 MB). Paste both numbers.
7. **QuestieDB disabled.** Disable QuestieDB in the AddOns list and log in. The game's addon list
   shows LevelScout as missing a dependency and does not load it (that is the TOC's
   `## Dependencies: QuestieDB`); no Lua error. When LevelScout does load without a usable
   QuestieDB (for example a QuestieDB too old for contract 4), it prints one red line saying
   which version it needs, the window says the same, and `/ls quest 7` answers "data not usable".
   The message for a missing QuestieDB reads
   "QuestieDB is missing. LevelScout reads its quest data from the QuestieDB addon: install or
   enable QuestieDB (https://www.curseforge.com/wow/addons/questiedb), then /reload."
   Re-enable QuestieDB and `/reload`: everything is back.
8. **With Questie too.** If Questie is installed as well, check both still work after a
   `/reload` (LevelScout leaves QuestieDB's caches alone when Questie is loaded).
