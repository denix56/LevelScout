# ForeverLeveling planner, guidance and window

Written 2026-11-13. Describes what is built, where it departs from the original design and why,
and what has to be checked in game.

## Design review

The original design was reviewed for speed and for the quality of its results before the core
was written. These are the changes that came out of it.

| Design | Problem | What is built |
|---|---|---|
| Zone score = peak XP/hour over the first N steps | N is arbitrary, and one cheap turn-in can make a zone look great | The best XP/hour reachable by following the route and leaving at the best moment, judged on at least 60 minutes of play. The trip to the zone and a 2-minute switch cost are on the clock |
| Order by cheapest insertion (shortest route) | The goal is XP per hour, not distance; a short route can still be full of poor quests | Quests are added in order of XP per added second, each stop at its cheapest place. Quests that pay less than half of what the rest of the route earns per second are dropped and listed as "left out as slow" |
| Chain bonus: a share of the value of follow-ups | A guess where the real thing is available | Follow-up quests are planned for real: accepted after their prerequisite is turned in, with their own XP and time |
| Re-plan on every quest progress event | A kill quest updates the log on every kill | Events are debounced (0.5 s), plans are at least 2 s apart, and a log update re-plans only when progress really changed. Other zones are re-ranked at most every 45 s |
| Plan 5-8 zones on every change | Too much work for a change that only affects one zone | Only the shown zone is re-planned on progress. All shortlisted zones (6) are re-planned on login, level-up, zone change, and when the ranking is older than 45 s |
| Kill time = kills x cycle time | A camp of 5 mobs cannot be killed 20 times in a row | Kills beyond the camp's size wait for respawns (about 300 s per mob) |
| (not in the design) | Inserting stops one at a time can leave an accept for a later visit to the same NPC | After routing, every accept moves to the first visit of its place (within 40 yards), as far forward as its prerequisites allow. This never lengthens the route |
| (not in the design) | The shortest order is not always the best: batching turn-ins saves walking but pays out later | After routing, runs of up to three consecutive stops are moved together to shorten the route (this is what lets a work-and-turn-in pair move to where the giver is passed anyway). Each such move is kept unless it would cost more than 5% of the route's peak XP per hour: working a camp while you are there beats coming back for it |
| A zone's plan holds the zone's quests | A quest can send you into the next zone, where another quest starts in the very camp you are clearing (a letter on a table); it belongs to that other zone, so it was never considered | Quests that start within 80 yards of a stop the plan makes in another zone are added as candidates. The usual value check decides whether they stay |
| Stability threshold | Not specified | The shown order is rebuilt as it was (minus finished steps). A fresh plan replaces it only when it scores 5% better |
| Move-on with hysteresis | Not specified | Both choices are valued over the same hour: leaving now (an hour of the other zone, trip included) against staying (what is left here, then the other zone for the rest of the hour). Suggested when leaving is worth 20% more; the suggestion stays until that falls under 5%. A short remainder never triggers it by itself |

**Speed, measured** on the real data in standalone Lua 5.1 (`tests/sim.lua`): planning all
shortlisted zones takes 30-190 ms of CPU in total, and the longest stretch without a yield point
is 1-4 ms. In game the work is cut into 4 ms slices per frame, so a full re-rank spreads over
roughly 10-50 frames. In-game Lua speed is not measured yet.

**Result quality** has only been judged by reading simulated plans (level 2 Northshire, level 7
Elwynn, level 12 Westfall, level 22 Barrens, levels 34-58). They read like sensible routes: hub
pickups first, shared camps merged, turn-ins batched. It has not been compared against a
leveling guide or against play.

## Search (stage 1 of the better-planner work)

A fresh plan is built in four steps. A kept plan (the order on screen, minus finished steps) skips 2 to 4.

1. **Build**: quests are added one at a time, best XP per added second first, each stop at its cheapest place.
2. **Search** (`Planner.SEARCH_ITERATIONS`, 120 rounds): each round takes 2 to 8 quests out of the route and puts them back.
   - What is taken out: any quests, quests close to each other, the quests that pay least, or everything on one stretch of the route. Follow-ups leave with their prerequisite.
   - Putting back uses **regret insertion**: a quest that would lose much if its best place were taken goes first. Three strengths (none, 1, 2.5) are tried.
   - A quest goes back only if it pays at least half the route's rate (the same bar as the "left out as slow" rule). A quest already finished in the log always goes back.
   - The ways of taking out and putting back are chosen by how well each has worked so far.
   - A round is kept when the route is worth more. Early rounds are also kept when it is worth up to 1.5% less (`SEARCH_TEMPERATURE`); the allowance shrinks to nothing by the last round.
   - "Worth" is the peak XP per hour, plus 15% of the route's surplus: all its XP, less its time valued at half the peak rate.
3. **Drop and tidy**, as before: slow quests are dropped, accepts are batched, runs of up to three stops are moved.
4. **Exact windows** (`Planner.EXACT_WINDOW`, 8 stops): each stretch of 8 stops in a row is put in its best possible order, found by trying every valid order through a table of "stops visited, last stop" states. Two orders are produced (quickest through the stretch; best rate soonest, then quickest finish) and the one that makes the route worth most is kept. The window slides on by 4 stops.

Not searched: dungeon plans (one run with its lead-up). No beam search was built: the sliding window covers routes of any length.

The search uses its own random numbers, seeded from the zone, the level and the number of quests, so the same situation always gives the same plan. Before this work the planner did not have that property: quests were walked in memory order, and plans for identical input differed by up to 9%. Quests are now always walked by id.

### Measured (`tests/bench.lua`)

Eight imagined characters (levels 7 to 42, both sides), every shortlisted zone planned from scratch with all flight paths known. Score is XP per hour leaving at the best moment.

| Settings | Mean zone | Worst zone | Best-ranked zone | CPU per character |
|---|---|---|---|---|
| Before (no search) | 0% | 0% | 0% | about 0.25 s |
| Search, 120 rounds, exact windows | +8% | -2% | +11% | about 0.8 s |
| Search, 300 rounds | +9% | -2% | +12% | about 2 s |
| Search, 1500 rounds (reference) | +11% | -2% | +16% | about 8 s |

- Part of the gain is a better order with the same quests, and part is leaving out more slow quests, which shortens the route.
- One zone in the set ends about 2% lower than before: the steps after the search (dropping, tidying) are not re-checked against the old route.
- CPU times were measured on a busy machine and vary by a factor of two between runs.

Run it with `.tools/bin/lua5.1 tests/bench.lua` (`VERBOSE=1` for a line per zone, `ROUNDS="40 300"` to compare search lengths, `REF=1500` for a reference run). To run only some tests: `./run_tests.sh "planner search"`.

## Level-ups along the route (stage 2)

The route is valued level by level instead of at today's level throughout (`Planner.LEVELS_AHEAD`, 3 level-ups; 0 switches it off).

- **When a level is reached**: the XP still needed comes from the game (`UnitXP`, `UnitXPMax`). Later levels use the classic XP table, scaled by how the game's figure for the current level compares with it. Nothing levels up at the level cap.
- **After a level-up**: kills are valued at the new level (less XP per kill, quicker kills) and a quest that has fallen six or more levels below pays less.
- **Quests for a later level**: a quest that needs a level the route reaches (its own minimum level, a red quest, or mobs that are too strong today) is built as it will be at that level and may be placed only after that level-up. Before, it was only listed under "later".
- **If the level-up moves**: dropping or moving stops can push a level-up back. A quest left before the level it needs is taken out again and listed under "later".
- **In the window**: a heading "Level N from here" after the step that levels you up, and "needs level N" on the accept step of such a quest.

Limits: XP from exploring and from kills on the way is not counted, so level-ups come a little earlier in play than planned. Insertion estimates and the exact windows use the values of the stretch's starting level; the route's score uses the real level at every stop. Dungeon plans do not take quests for a later level.

## Itinerary: the next two hours across zones (stage 3)

`Zones.Itinerary` (in `core/Zones.lua`) answers "which zones, in which order, and when to move on" for the next two hours (`Zones.HORIZON`). It is worked out with the ranking (at most every 45 s) and kept in between.

- **What is tried**: every order of up to three of the five best-ranked zones and dungeons. A zone's route may be left at its best moment, at the first turn-in after each quarter of an hour, or at its end. A stay is at least 10 minutes. The trip to the next zone (2 minutes to switch plus travel from the stop where you leave) is on the clock.
- **What wins**: the itinerary that earns the most XP inside the two hours. A camp being worked when time runs out counts for the share done.
- **The second zone, as you will find it**: the winner's second zone is planned again from where the first is left, at the level reached by then, with the first zone's turned-in quests done. The itinerary is kept only if it still beats the best single zone.
- **Stability**: the shown order of zones is kept unless another earns 5% more.
- **In the window**: on the Zones tab, a "Next 2 hours" row (zones with their times, XP per hour over the two hours, the gain against one zone), shown when it says more than "stay here". On the Route tab, a heading "Then: zone (about N min there)" after the step where the itinerary leaves; what follows is dimmed.

Measured on six imagined characters (all flight paths known): four get a two-zone itinerary worth 7%, 15%, 19% and 21% more XP over two hours than their best single zone; two stay in one zone. No character got three zones. Finding it takes 1 to 300 ms of CPU, most of it planning the second zone again.

Limits:
- Quests are not moved between zones, and turn-ins are not combined across zones (a city both routes pass through is visited by each).
- The first zone and a third zone are valued from plans made for today's level and position; only the second is planned again.
- Quests accepted in a zone but not turned in before leaving are not counted against the itinerary.
- The move-on banner still uses its own one-hour rule (leave now for the best other zone at 20% more), so it can name a different zone than the itinerary.

## Not built (by decision or deferred)

- **Learning travel times per zone or per flight**: not built. Own pace, drop rates and a
  correction of step times (with one factor for all travel) are learned (see "Learning from play").
- **Party handling**: built as a simple model, re-planned whenever the group's size changes.
  - XP from kills is shared by the classic rule (half each for two; a bonus from three members).
  - Time per kill is the solo time x (0.3 + 0.7 / members): an assumption, not a measurement.
  - Kill credit is shared (the kill count does not change).
  - Quest drops are split between the members in turn, so the group needs the count once per
    member on the quest (the round-robin default from findings.md section 5).
  - Not modelled: where the other members are, their levels.
- **Elite quests** are routed (option "Group quests: in the route", on by default; off lists
  them under "Needs a group"). These are assumptions, not measurements:
  - an elite is fought by the group you are in, or by an assumed group of three;
  - an elite takes 2.5 times a normal mob's fight, then the group speed-up applies;
  - elites up to 5 levels above you are allowed (normal mobs: 3);
  - no time is charged for finding a group;
  - the design's single "party block" (all elite quests routed as one unit) is not built: elite
    stops are placed like any other stop.
- **Who is on the quest**: for a quest in your log, the game is asked which party members are on
  it, and drops are split between those only. For quests not yet accepted, every member is
  assumed to take them. Not available in a raid.
- **Hearthstone** as a free return trip.
- **Death risk**: only the cutoff exists (mobs 4+ levels above wait for later).
- **Town trips** (vendor, repair, trainer).
- **Mount speed**: travel uses ForeverDB's observed run speed for the level band.
- **Weapon upgrade bonus.**
- Wowhead's NPC and object zones, spawn points and levels are scraped but not merged.

## Learning from play (`core/Learn.lua`, `Tracker.lua`)

The planner starts from database figures and moves them towards what this player sees. Small
online estimators, updated one sample at a time. Solo play only: in a group
kills are quicker and drops are shared out. `/fl learn` shows what has been learned; `/fl learn reset`
forgets it.

**Pace** (per character, `ForeverLevelingCharDB.pace`): seconds per kill, per collected item and per
object, as a ratio to ForeverDB's median for the level band (`Cost.Pace`).

- A sample is the time between two counts of the same objective in the quest log, when both
  happened within 240 seconds and 250 yards. A kill sample is divided by the usual scaling for the
  mob's level difference (`Cost.KillSeconds`), so it compares like with like. Elites are left out.
- The estimate is the running mean of log(own / typical). The typical pace counts as 3 samples
  (`PACE_PRIOR`); after 20 samples (`PACE_MEMORY`) older ones fade. A sample counts as at most 4
  times faster or slower than typical.
- Because it is a ratio, it carries over to the next level band.
- Events, "other" objectives and run speed are not learned.

**Drop rates** (per account, `ForeverLevelingDB.drops`): kills and drops per item and mob.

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

**Step log** (per character, `ForeverLevelingCharDB.steps`): planned against real time, per
finished step. It measures how far off the plans are, and the step-time model below is fitted on
each line as it is written.

- Timing starts when a step becomes the first step of the shown plan and ends at the first plan
  in which it is no longer first. The planned time is the one from the plan that first showed it
  (travel plus the step).
- A line is written only if the step is finished: an accept when the quest is in the log, a
  turn-in when the quest is completed, work when every objective it was for is finished. A step
  that left the top for another reason (new route, skipped quest, zone change) is dropped, as is
  one that took over two hours.
- A line: `k` kind, `w` action, `p` planned seconds, `pt` its travel part, `a` seconds taken,
  `lv` level, `g` group size, `e` elite step, `n` planned kills, `d` mob level minus own level
  (when the step started). The newest 300 are kept.
- `/fl learn` shows the median of taken / planned, overall and by kind of step.
- Both ends are read when a plan is published, up to about 3 seconds after the fact. Time spent
  on something other than the first step counts towards it. Once pace is learned, the planned
  times already include it, so the log then shows what is left over.

**Step-time model** (per character, `ForeverLevelingCharDB.stepModel`): a correction of planned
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
- Fitted by recursive least squares (`Learn.AddStep`), one finished step at a time:
  - weights start at 0 (no correction) with a prior variance of 0.05 each, so the first steps move
    them only a little;
  - older steps fade by 1% with each new one (about 100 remembered);
  - a single step counts as at most 3 times off, and as taking at most 4 times the planned time;
  - what is known about a weight fades only down to a floor (variance 0.2, `STEP_DOUBT`), so a
    feature that goes unseen for a long time (no elites for ten levels) moves by at most about a
    fifth of the error on the first step when it returns. The floor also pulls every weight
    slightly towards "no correction" (worth about 5 steps against the 100 remembered).
- **Used inside the search** (`core/Planner.lua`, `newRoute`): travel between stops (`R:tt`) is
  multiplied by the travel factor, accepting and turning in by the talk factor, and the work at a
  stop (`taskTotals`) by its work factor. Every time the search looks at comes from those, so the
  corrected times decide the order of stops, which quests are dropped as slow, the route's XP per
  hour and the zone ranking. A model that has seen no step is not used.
- A stop shared by several quests counts as its most telling kind of work (killing, else
  collecting, else using), whichever quest was put on it first; the step log records the same
  kind (`workAs`).
- The step log and the model are fitted against the uncorrected planned time (`rawTravel`,
  `rawSeconds` on the step), so the model does not chase its own correction.
- `/fl learn` prints the model as factors: "elite x1.40" means the work at an elite stop takes
  1.4 times the planned time, other things equal.
- Limits:
  - For a step that is part travel and part work, the planner adds the two corrected parts; the
    model was fitted on the product form. The two agree when the step is all travel or all work,
    and differ by a few percent in between unless the travel and work factors are far apart.
  - Not corrected: the trip to another zone and the zone-switch overhead (`Zones`), and the choice
    between drop sources of an item (`Model`).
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
  cannot be missed: `/fl buffs` lists every buff with its id and description, to find out why.
- The window's footer shows "Rested" and "+N% XP" when they apply; the XP-per-hour tooltip names
  the buffs.

## Dungeons

A dungeon run is planned like a zone and ranked with the zones (it shows as "Dungeon" in the
Zones tab). This reverses the original design, which left dungeons out.

- **Which dungeons**: 5-player dungeons with a known entrance and at least one quest: 18 on
  2026-11-13. Raids are left out. Sunken Temple, Blackrock Depths and Spire, Scholomance and
  Dire Maul are missing: their quests could not be matched to a dungeon (shared entrances, or no
  quests confirmed in Forever yet).
- **Which quests**: the ones ForeverDB players confirmed in Forever, plus the ones QuestieDB
  files under the dungeon's area. The two sources are matched by where the entrance is.
- **Prerequisites**: every quest that has to be done first to get a dungeon quest is planned too,
  wherever it is, up to 8 links back.
- **The plan**: lead-up quests, then every dungeon quest accepted, then one "Run <dungeon>" step
  at the entrance for all of them, then the turn-ins. A quest given or turned in inside the
  dungeon is placed at the entrance.
- **Shortlist**: up to 3 dungeons whose level range fits (from the dungeon's minimum level to 2
  above its top) and that still have quests to do, or that have a quest in your log.
- **Assumptions, not measurements**: a run takes 15 minutes plus 6 per boss (30 minutes to 2
  hours); it has 20 kills plus 12 per boss, each paying an elite's XP at the dungeon's middle
  level shared by five. No time is charged for finding the group. Loot is not valued.
- Inside the dungeon the planner is paused, as in any instance.
- Zone plans still never include dungeon quests.

## How a quest is modelled (`core/Model.lua`)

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
  - Event and other: only where Forever players saw it done.
- **XP**: quest XP scaled for the level (classic rule), plus XP from the kills (classic formula,
  doubled while rested).
- **Not confirmed in Forever**: a quest that no ForeverDB player has seen and that has no reward
  in Questie's player traces is not planned until it is in the log (438 quests on 2026-11-13).
  QuestieDB carries such quests over from other versions of the game, for example Season of
  Discovery's "Duskwood Mission" quests. They are listed under Quests.
- **Red quests**: a quest 5 or more levels above you (red in the quest log) waits under "Later"
  until it is no longer red, also when it is already in your log. Once complete, its turn-in is
  planned. Exception: a red quest is taken along when at least half of its objectives are in
  camps another planned quest visits anyway (the same mobs, or within 80 yards), unless its own
  targets are 4 or more levels above you.
- **Drops from several kinds of mob**: an item is taken from the kind another planned quest
  already has you killing, so both quests share one stop and one set of kills.
- **Left out of zone plans**: dungeon and raid quests (dungeon quests are planned under their
  dungeon, see above), elite quests when the option is off, quests and mobs for a
  higher level, repeatables and seasonal quests, quests that start from an item, quests with an
  objective no database can locate.

## Files

| Path | Contents |
|---|---|
| `ForeverLeveling/core/Geo.lua` | Map points to world yards, distance, spawn clustering |
| `ForeverLeveling/core/Cost.lua` | XP scaling, mob XP, kill time, kills for drops, pace |
| `ForeverLeveling/core/Learn.lua` | Online estimates: own pace, drop rates (with a correction per data source), step-time model |
| `ForeverLeveling/core/Travel.lua` | Walking, known flight paths, boats and zeppelins |
| `ForeverLeveling/core/Model.lua` | One quest as stops and tasks |
| `ForeverLeveling/core/Planner.lua` | The route for one zone |
| `ForeverLeveling/core/Zones.lua` | Planning context, shortlist, ranking, move-on, order stability |
| `ForeverLeveling/Engine.lua` | Reads game state, runs the planner in the background, publishes the view |
| `ForeverLeveling/Tracker.lua` | Turns quest-log progress, kills and finished steps into samples for `Learn`; keeps the step log |
| `ForeverLeveling/Guide.lua` | The one waypoint (TomTom arrow, else the game's map pin) |
| `ForeverLeveling/ui/Format.lua` | Step titles, durations, numbers |
| `ForeverLeveling/ui/Window.lua` | The window |
| `ForeverLeveling/ui/Debug.lua` | The search view: the route on the map, frame by frame |
| `tests/sim.lua` | Plans for an imagined character on the real data and prints the result |
| `tests/bench.lua` | Compares planner settings on eight imagined characters: route worth and CPU time |

## The window

`/fl` shows or hides it. So does the round button on the minimap's edge (drag it to move it
around the minimap; the options menu can hide it), and the entry in the minimap addon list.

- **Header**: zone name; options, collapse, close. Drag to move (position is saved).
- **Summary**: steps, time and XP of the route; XP per hour on the right.
- **Banner** (only when it applies): another zone is at least 20% better; click to switch.
- **Route**: the current step on top with a live distance, then the rest. Quests accepted or
  turned in one after another at the same NPC are one row. Click a step to point
  the arrow at it; right-click to skip its quest. Steps after "Low value from here" are the slow
  tail.
- **Get before you go**: quests for the shown zone whose giver is in another zone or city are
  named in the Route tab, one row per place: above the route while you are not in the zone yet,
  below it once you are. The Zones tab shows the count per zone.
- **Zones**: the zone you are working in is always first. The others follow, best first, with
  XP per hour, a bar, and what leaving now would gain or lose over the next hour ("+12%",
  "-8%"). While you are inside your zone, the other zones are judged as if you left from its
  main hub, so walking around in it does not move their figures. Once you leave it, your real
  position counts. Click a zone to plan it.
- **Quests**: what the route leaves out, by reason. Click a "Get before you go" quest to point
  at its giver; click a quest you skipped to bring it back.
- **Options**: re-plan, let ForeverLeveling pick the zone, lock, size (4, 7 or 12 rows, or "Custom" after dragging the corner grip; picking it again returns to the presets), scale, reset
  position.

The window uses the game's own look: the tooltip border and background, the quest "!" and "?"
icons and the cursor icons for kill, collect and use, the quest-log highlight, gold titles and
the game's close button. These art files are named by path and have not been checked on the
Forever client: a missing one shows as a solid green square.

**Skipping a quest**: the "Skip" button on the current step, or right-click on any step. An
"Undo" row stays on top of the route for two minutes afterwards. Skipped
quests are listed under Quests ("Skipped by you"); click one to bring it back. A skipped quest
that gets completed anyway has its turn-in planned, and it leaves the skipped list when turned in.

## Search view (debug)

`/fl debug`, or "Search view (debug)" in the options menu, opens a second window that shows how the search arrived at the route (`ui/Debug.lua`).

- **Map**: the route drawn over the zone's map, gold at the start to blue at the end. Stops are coloured by kind (accept, work, turn in). Stops on other maps are not drawn and break the line.
- **Frames**: the route as first built, one frame per search round, then the final route. A round's frame says what was taken out (marked red on the map), and whether the result was a new best, better, slightly worse but kept, or undone.
- **Slider, Play, mouse wheel**: step through the frames. The view opens on the final route.
- **Curve**: what each round's route was worth (grey) and the best so far (gold), with a marker at the shown frame.
- While the view is open, the engine plans the shown zone once more from scratch on every re-plan to record the search. Closing it stops that. Recording does not change the plan.
- Dungeon plans are not searched, so there is nothing to show for them.

Not verified in the game: the map art (`C_Map.GetMapArtLayers` / `GetMapArtLayerTextures`; a plain dark background is used when they are missing), line drawing (`CreateLine`; without it only the stops are drawn), and the slider's look.

## In-game checks

None of this has run in the game. The tests drive the engine and the window against mocked game
calls, which proves the code paths run, not that the client behaves as mocked.

1. Log in. Expect a ForeverLeveling window with a route within a few seconds, and no Lua error.
   If there is an error, paste it.
2. `/fl status` — expect `planner: ready` and `waypoint: tomtom` (or `map` without TomTom).
3. `/fl plan` — paste the output; the first step should be something sensible near you.
4. Check the window: text not cut off or overlapping, rows readable, tabs switch, the mouse
   wheel scrolls, dragging the header moves it, the position survives `/reload`.
5. Accept a quest, make progress, turn one in. The route should update within about 2 seconds
   each time, and the arrow should follow the first step.
6. Flight paths. Until a flight map has been seen, the Zones tab shows a "Flight paths unknown"
   tip. Discovering a new flight point records it on the spot when you stand within 150 yards
   of its flight master (chat: "Learned flight point: <name>"); otherwise the tip asks you to
   open the flight map. This relies on the `UI_INFO_MESSAGE` event carrying the game's
   `ERR_NEWTAXIPATH` text, which is not verified on this client.
   Open a flight master's map once, then `/fl replan`. Travel estimates should start using
   flight paths (`/dump ForeverLevelingCharDB.knownNodes` should list node ids).
7. Enter a dungeon: the window should say it is paused, and the waypoint should go.
8. Watch the frame rate while it plans (`/fl replan`). It should not hitch.
9. Learning. Solo, on a "kill N" quest, kill four mobs in a row, then `/fl learn`: expect
   "time per kill: N% of players' typical (3 samples)" or close. On a "collect N" quest whose item
   drops from mobs, kill and loot a few, then `/fl learn`: expect a line such as "Boar Hide from
   Boar: 1 in 4 kills". If no such line appears, `PARTY_KILL` is not usable here (see findings.md
   section 6) and drop rates are not being learned.
   After a few finished steps, `/fl learn` should also show "plan accuracy: N steps took X% of
   the planned time (median)"; paste it.
10. The earlier `/dump` list in findings.md section 6 is still open, in particular
   `GetQuestLogRewardXP`.
