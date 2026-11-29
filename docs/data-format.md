# LevelScout data format

LevelScout's records come from two sources, merged **at runtime** in the addon:

- **QuestieDB**, the installed addon (a required dependency, `## Dependencies: QuestieDB`). It is
  read only through its public `LibQuestieDB` API (contract 4; see findings.md section 1.1).
  QuestieDB applies its own corrections for the logged-in character's faction and class when it
  loads, so every read is already right for that character.
- **The ForeverDB layer**, baked into `LevelScout/data/` by `tools/import/import.lua` from
  ForeverDB alone (ForeverDB.net data, including CMaNGOS classic-db data). Do not edit these
  files by hand.

`LevelScout/adapters/Merge.lua` builds each quest, NPC, object and item record from the two;
`LevelScout/adapters/Data.lua` is the only reader of the records (its interface did not change
when the merge moved from build time into the addon).

## Design: why the merge runs in the addon

The build-time importer already read QuestieDB only through the same `LibQuestieDB` API that
exists in the game, so its per-record builders were moved into the addon unchanged
(`adapters/Merge.lua`) and now run against the real `LibQuestieDB` plus the baked ForeverDB
layer. This means:

- QuestieDB data is always the installed version, and QuestieDB's faction/class corrections are
  its own, for the character being played. The 18 faction × class "variant" passes and
  `ns.data.variants` are gone.
- The records are byte-for-byte what the importer used to write (checked for all 18 faction ×
  class combinations against the last build-time data; `tests/test_realdata.lua` keeps a
  sample).
- No ForeverDB-to-QuestieDB join happens at build time. The few tables that need every quest
  (the XP estimates, the dungeons' quest lists) are computed by the index pass at runtime.

**When records are built.** Lazily: a record is built the first time `Data.GetQuest`,
`GetNpc`, `GetObject` or `GetItem` (or the index) needs it, and its packed string is kept for
the session. Decoded records are cached on top, as before. QuestieDB's reads each cost a CBOR
decode (native in the game), so nothing is read twice.

**The index** (`Data.BuildIndex`, run at login as the existing async job, yielding every few
milliseconds) reads only what it needs of each quest through `Merge.QuestIndex`: zone, starters,
prerequisites, start spots, and what the XP estimates and dungeon lists need (level, XP, kind,
area). It builds no quest record. It does build the records of the NPCs and objects that start
quests (to know where they stand). It also reads, for every NPC, QuestieDB's rank, npcFlags,
friendlyToFaction and zoneID, to learn which may be regular hostile mobs and on which maps they stand
(`Merge.MobNpcMaps`; the red-mob check reads their records per map, `Data.MobSpawns`), and hands back
QuestieDB's cache of those NPC fields too (`InvalidateCache("Npc")`, not when Questie itself is
loaded). At its end it computes `world.xpEstimate` and
`world.dungeons`, parses QuestieDB's drop-rate tables once, and hands back QuestieDB's cache of
the quest fields it read (`LibQuestieDB.InvalidateCache("Quest")`; not when Questie itself is
loaded, which reads those quests all session). Reading `world.xpEstimate` or `world.dungeons`
before the index exists builds the index on the spot.

**Startup.** `Data.Init` checks that `LibQuestieDB` exists, that `RequireContract(4)` passes
(QuestieDB accepts any contract from its `minSupportedContract` up to its own `contractVersion`,
so a newer QuestieDB with additive changes, such as 1.1.7's contract 5 pet food tables, still
passes) and that the entity and support API is there (`Merge.Check`). If not, `Data.status`
says what is missing (states `questiedb-missing`, `questiedb-version`, `questiedb-broken`), one chat message
is printed at login, and the addon stays inert.

**Tests.** Unit tests give Data ready-made records in `ns.data.quests`, `npcs`, `objects`,
`items`, `questText`, `questSpots` ("records mode": no merge), or a ForeverDB layer plus a small
fake `LibQuestieDB` (`tests/mocks.lua`). The real-data tests load the real QuestieDB through the
import tools' sandbox (`tools/import/questiedb.lua`, folder from `QUESTIEDB`).

## Running the import

```
.tools/bin/lua5.1 tools/import/import.lua --foreverdb local/sources/ForeverDB --out LevelScout/data
```

The walk graph alone (`Roads_<continent>.lua`, see "Walk graph" below) can be made from a folder that
holds just ForeverDB's `Data/Routes_*.lua`, which is how a newer download of the routes is brought in
without the rest of ForeverDB:

```
.tools/bin/lua5.1 tools/import/import.lua --only roads --foreverdb <folder> --out LevelScout/data
```

It writes only the Roads files (no `Meta.lua`, no report); the build in their credit line is the one the
Routes files name in their first line. A full import makes them too, from the same ForeverDB folder, and adds
their counts to the report.

Only ForeverDB is needed. ForeverDB is not installed in the game folder; a copy is kept in
`local/sources/ForeverDB` (git-ignored) and refreshed by `tools/update.sh`. The import stops with
a specific message if ForeverDB has changed format.

**How ForeverDB is read.** Its `Data/*.lua` files are run in a sandbox (`tools/import/sandbox.lua`:
no io, os or module loading); its code files are not run. `tools/import/layer.lua` keeps the
tables the runtime merge reads, in ForeverDB's own record layouts (the legend at the top of each
ForeverDB data file), trimmed to what is used. A short report is written to
`tools/import/last_report.txt`.

## Common encodings

- **Spot:** base-36 of `uiMapID * 1e6 + round(x*10) * 1e3 + round(y*10)`, where x and y are
  0–100 on that map. This is the same packing ForeverDB uses. Spots are space-separated.
- **Record:** fields separated by `|`. Free text is kept in separate tables, so a record never
  contains free text.

## The baked ForeverDB layer (`LevelScout/data/`)

| Table | Contents (ForeverDB's layout unless noted) |
|---|---|
| `ns.data.meta` | `{ build, generated, sources = { ForeverDB, ForeverDBData }, requires = { QuestieDBContract }, counts }` |
| `fdb.qcQuests[id]` | CMaNGOS classic quests in the Forever client: `title\|level\|min\|side\|classes\|races\|needsAll\|needsOne\|excl\|starts\|ends\|objectives\|skill\|flags` (quests players were never offered are left out) |
| `fdb.qcGone[id]` | classic quests players have never been offered in Forever |
| `fdb.qcExcl[group]` | CMaNGOS exclusive groups |
| `fdb.qfQuests[id]` | Forever quests: `title\|level\|min\|text\|starts\|ends\|seen\|new\|prev\|lowest\|side` |
| `fdb.questXP[id]` | XP captured by ForeverDB players (ForeverDB `qxp.q`) |
| `fdb.qobj[id]` | captured objective counts (`c:8,i:5`) |
| `fdb.groupSize[id]` | group size (field 16 of ForeverDB's quest guide; import-made) |
| `fdb.startMap[id]` | the uiMap where ForeverDB saw the quest start (from `qcByMap`/`qfByMap`; import-made) |
| `fdb.qfPoi`, `fdb.qfSeen`, `fdb.qfArea` | client quest POI points, players' observations (`{ s, e, o = {...} }`), area-trigger spots |
| `fdb.qcNpc`, `fdb.qfNpcNames`, `fdb.qfNpcSpots`, `fdb.npcLv` | NPC names and spots (CMaNGOS, Forever), observed levels |
| `fdb.npcSpot[id]` | an NPC's own spot from ForeverDB's NPC table (import-made; last fallback) |
| `fdb.qcObj[id]` | CMaNGOS object names and spots |
| `fdb.qfItems`, `fdb.qdrop`, `fdb.qcItem` | Forever item names, drop rates measured in Forever, CMaNGOS drop rates |
| `fdb.dungeons[instanceId]` | 5-player dungeons with an entrance: `{ n, lo, hi, min, ent, bosses, q }` (import-made from ForeverDB's dungeon table) |
| `ns.data.world` | see below |
| `ns.data.roads[continent]` | the walk graph of a continent (0 Eastern Kingdoms, 1 Kalimdor, 2991 the Forever starting island; `Roads_<continent>.lua`), see "Walk graph" below |

Every data file starts with the line `-- Data: ForeverDB.net (https://foreverdb.net), build ...`
(a test enforces it).

## Walk graph (`LevelScout/data/Roads_<continent>.lua`)

`ns.data.roads[c]` is ForeverDB's walk graph of one continent (its `Routes_<c>.lua`: the Forever client's
terrain as nodes and edges, never into a mountain, round deep water), trimmed to what LevelScout uses and
sorted so that a place's neighbours are found without a search. `core/Roads.lua` reads it; the file's format
is made by `tools/import/roads.lua`. ForeverDB's numbers: Eastern Kingdoms 30,249 nodes and 45,147 edges,
Kalimdor 31,293 and 47,400, the starting island 2,391 and 4,083.

What is left out: one-way edges (so a walk costs the same both ways; about 9% of the edges, and they make a
drop-off walk up to 18% longer at the 99th percentile), the danger of each edge, nodes with no edge, and every
part (connected piece) of fewer than 50 nodes. At most 16 parts remain; the import stops otherwise.

The record: `v = 1`, `c`, `src` (ForeverDB's routes build and date), `cell = 256` (yards, the grid the nodes
are sorted into), `x0`, `y0`, `cols`, `rows` (the grid: `x0 = floor(minX / 256) * 256`), `factors` (`"1.5|1.5|1"`:
swim, deep and off-road weights the overlay was made for, `Travel.SWIM`, `Travel.ROADS_DEEP`, `Travel.OFFROAD`),
`portalCell = 400`, `overlayRadius = 2000`, `nearest = 4`, `spanner = 1.01`, and five strings. All numbers are
written in the alphabet `0-9A-Za-z-_` (value 0 to 63), most significant digit first, zero-based:

| String | Layout |
|---|---|
| `nodes` | 7 characters per node: X (3), Y (3), flags (1). X and Y are `(yards + 32768) * 2` (half-yards), so every node lies within +-32768 yards. Flags: 1 water, 2 cave or building entrance, `4 * part` (part 0 to 15, 0 the largest). Nodes are in the order of their 256-yard cell (`col * rows + row`, columns along X), then in ForeverDB's order. At most 32,767 nodes |
| `edges` | 7 characters per edge: the two node numbers (3 each, `i < j`), flags (1): 1 water, 4 road, 8 steep, 32 deep. Sorted by `(i, j)`. The weight is worked out when the graph is decoded (see below) |
| `cells` | 3 characters per cell and one more: the number of the first node of the cell, the last entry being the number of nodes |
| `portals` | 3 characters per portal: its node number. Fewer than 4,096 |
| `overlay` | 7 characters per arc between two portals: portal a (2), portal b (2), `a < b`, half-yards of walk (3). Sorted by `(a, b)` |

**Weights** (`Roads.Weight`): an edge costs its length in yards times `Travel.SWIM` (1.5) when it is water,
times a further `Travel.ROADS_DEEP` (1.5) when it is deep, times `Travel.OFFROAD` (1) when it is not a road;
in half-yards, rounded up (so a walk is never shorter than the straight line), at least 1. Steep edges cost
nothing extra.

**Portals and the overlay.** Searching the graph for every pair is far too slow, so the import also makes a
small second graph. A portal is one node per 400-yard square of the same origin (and per part): the dry node
first, on a road second, nearest the square's centre third, then the lowest number. Arcs join portals: a
search from each portal takes every portal within 2,000 yards of walk and, however far they are, the first 4;
then a greedy spanner drops an arc when the arcs already kept join its two ends within 1.01 times its weight.
The walk between two places is then found by two short searches and the overlay (see `docs/planner.md`, "How
long a walk is"). The overlay is made by `Roads.BuildOverlay`, the code the addon runs; the addon makes it
again at run time only when `Travel.SWIM`, `Travel.ROADS_DEEP` or `Travel.OFFROAD` is not what `factors` says
(tests and benches that change one).

## Records (built at runtime by `adapters/Merge.lua`)

### Quest record: 30 fields

| # | field | source priority |
|---|---|---|
| 1 | name | ForeverDB (Forever client) > QuestieDB > CMaNGOS |
| 2 | quest level | ForeverDB > QuestieDB > CMaNGOS |
| 3 | minimum level | ForeverDB > QuestieDB > CMaNGOS |
| 4 | maximum level (0 = none) | QuestieDB |
| 5 | side: `a`, `h` or empty for both | from the race mask, else ForeverDB/CMaNGOS side |
| 6 | race mask (QuestieDB PlayableRaceBit masks; bit 32 Skyborne Alliance, bit 33 Skyborne Horde) | QuestieDB > CMaNGOS |
| 7 | class mask | QuestieDB > CMaNGOS |
| 8 | uiMapID of the quest's zone (0 = none) | QuestieDB zoneOrSort mapped to uiMap, else the map where ForeverDB saw it start |
| 9 | quest sort (negative category, e.g. -666 Camping) | QuestieDB |
| 10 | flags | see below |
| 11 | base XP (empty = unknown) | ForeverDB player captures > QuestieDB trace table |
| 12 | XP source: `f` ForeverDB, `q` QuestieDB | |
| 13 | starters: `n<npc> o<object> i<item>` | QuestieDB > CMaNGOS > ForeverDB |
| 14 | finishers | same |
| 15 | objectives | see below |
| 16 | prerequisites, all of (comma list) | QuestieDB; CMaNGOS only for quests QuestieDB lacks |
| 17 | prerequisites, one of | same |
| 18 | mutually exclusive quests | QuestieDB exclusiveTo ∪ CMaNGOS exclusive group |
| 19 | breadcrumb for quest | QuestieDB |
| 20 | next quest in chain (blocks this one when active or done) | QuestieDB |
| 21 | parent quest (must be active) | QuestieDB |
| 22 | minimum reputation `faction:value` | QuestieDB |
| 23 | maximum reputation | QuestieDB |
| 24 | skill `skill:value` | QuestieDB > CMaNGOS |
| 25 | item provided by the quest giver | QuestieDB |
| 26 | group size | ForeverDB quest guide |
| 27 | number of ForeverDB players who saw it | ForeverDB |
| 28 | previous quest players saw (soft hint, not a requirement) | ForeverDB |
| 29 | lowest player level seen completing it | ForeverDB |
| 30 | QuestieDB AreaTable zone id (raw) | QuestieDB |

**Flags (field 10):**

| Letter | Meaning |
|---|---|
| `d` | dungeon (QuestieDB dungeon zone or CMaNGOS flag) |
| `r` | raid |
| `g` | group/elite (CMaNGOS) |
| `p` | repeatable |
| `y` | daily |
| `w` | weekly |
| `n` | new in Forever |
| `u` | unseen by ForeverDB players (QuestieDB only) |
| `v` | seasonal/event category |
| `s` | escort: a QuestieDB "party accept" quest (questFlags 2) whose trigger text says an NPC is escorted, protected, defended, rescued, led, helped or taken somewhere, or one of Merge.ESCORT_EXTRA. Never a dungeon quest. |

**Objectives (field 15):** entries separated by `;`, in quest-log order (Questie's order,
including its "objective first" hints). Each entry is `<kind><ids>:<count>:<countSource>`.

| Part | Values |
|---|---|
| kind | `c` kill (ids = every NPC that gives credit), `o` object, `i` item, `e` event/area, `r` reputation (id = faction, count = value), `x` other |
| countSource | `C` CMaNGOS (via ForeverDB), `F` ForeverDB player capture, `Q` QuestieDB (events, reputation), empty = unknown |


### Quest text

The objective text (QuestieDB's, else ForeverDB's), used for display and as a last-resort count
parse.

### Quest spots

`{ s = spots, e = spots, [objectiveIndex] = spots }`. These are Forever-observed locations: the
client's quest POI points and ForeverDB players' observations. Event objectives fall back to
QuestieDB's trigger area and ForeverDB's area triggers.

### NPC record

`name|minLevel|maxLevel|rank|npcFlags|friendly|spots`

| Field | Values and sources |
|---|---|
| levels | ForeverDB observed levels > QuestieDB |
| rank | 0 normal, 1 elite, 2 rare elite, 3 boss, 4 rare (QuestieDB) |
| npcFlags | QuestieDB, with values from `world.enum.npcFlags` |
| friendly | `A`, `H`, `AH` or empty |
| spots | QuestieDB spawns ∪ ForeverDB Forever-observed spots; CMaNGOS spots only when neither has any |

Any NPC either source knows is built on request (the importer used to keep only those quests
referenced, plus service NPCs).

### Object record

`name|spots` (QuestieDB spawns ∪ CMaNGOS spots).

### Item record

`name|drops|objects|vendors`

- **drops:** `npc:percent:source` entries, space-separated. Rate priority:

  | Priority | Source | Code |
  |---|---|---|
  | 1 | ForeverDB (Forever-measured, else CMaNGOS) | `f` |
  | 2 | QuestieDB manual correction | `c` |
  | 3 | CMaNGOS via QuestieDB | `m` |
  | 4 | Wowhead via QuestieDB | `w` |
  | 5 | CMaNGOS via ForeverDB | `k` |

  Rates are capped at 100%. An empty rate means the NPC drops the item at an unknown rate.
- **objects:** `object:percent:source` entries.
- **vendors:** comma list of NPC ids.

### `ns.data.world` (from ForeverDB unless noted)

| Table | Contents |
|---|---|
| `pace[floor(level/5)]` | `{ c, i, o, e, x = seconds per kill / item / object / event / other, r = run speed }`: the median of ForeverDB installs' observations |
| `xpCurve[level]` | typical full XP of a quest at that level |
| `xpDungeonMultiplier` | Forever dungeon/raid quest XP ÷ classic |
| `xpEstimate[kind][level]` | `{ median, lower quartile, upper quartile }` of recorded quest XP, computed at runtime by the index from every quest. Kinds: `d` dungeon/raid, `o` has objectives, `t` no objectives. A level with fewer than 5 recorded quests borrows from levels up to 5 away. `Data.GetQuestXP` uses it for quests with no recorded XP and falls back to `xpCurve` |
| `zones[uiMap]` | ForeverDB zone levels, hubs and flight nodes (`continent\|side\|src\|lo-hi\|...`) |
| `travel` | flight nodes, paths (yards, copper), measured flight times, hubs, a hub-to-hub walk matrix with danger tiers per faction, and land masses |
| `enum` | QuestieDB's `raceMaskById`, `classKeys`, `factionRaceMasks`, `npcFlags` (QuestieDB's own tables, set at Init) |
| `dungeons[instanceId]` | `{ name, lo, hi, min (levels), ent (entrance spots), bosses, quests, confirmed (comma lists) }` from ForeverDB's dungeon table; `quests` also has the quests QuestieDB files under the dungeon's area (matched by entrance position; computed at runtime by the index). A dungeon that ForeverDB has as one but a group runs as wings (the hand-made `adapters/Wings.lua`: Scarlet Monastery, Dire Maul, Blackrock Spire, Stratholme) is not there: each wing is an entry under its own id (`100000 + 10 * instance + n`) with the same fields (`min` the dungeon's, `bosses` the wing's encounters, `ent` its one door, `quests` and `confirmed` the dungeon's whole lists) and `short` (a name for one line), `parent` (the dungeon's instance id), `order` (its place among the wings), `npcs` (comma list: the wing's bosses and other NPCs) and `objects` (comma list), by which `Zones.WingSplit` shares the quests out. The dungeon stays whole when its wings' encounters do not add up to its `bosses` |
| `maps[uiMap]` | `{ c = continent, t, l = world X/Y of the top-left corner, h, w = yards }` from the client's map table (ForeverDB `routeMaps`); turns map points into yards |
| `links` | boats, zeppelins and the tram: `{ name, side, a = {continent, X, Y}, b, wait, ride }` (ForeverDB `routeLinks`) |

## Known gaps (from the 2026-11-12 import; the merge is the same at runtime)

- Some item objectives have no known source in either database: crafted, gathered, PvP marks,
  or items the quest gives you. They cannot be routed by location.
- Objective counts are complete for 97% of classic-range quests with objectives (2,543 of 2,628),
  but only 41% of Forever-range quests (408 of 1,005). Most of the gap is quests no ForeverDB
  player has captured yet, for example Riverglades. Those fall back to the in-game quest log,
  remembered counts, the objective text, then a default per kind.
- Questie's own hidden-quest list and quest-tag corrections are not read, since they live in
  Questie rather than QuestieDB. Classic quests not in the Forever client are excluded using
  ForeverDB's client-filtered list instead. Tags come from the game API at runtime, with data
  flags and an elite-mob heuristic as fallback.
- NPC patrol paths (QuestieDB waypoints) are not read. Spawn points only.
- QuestieDB names follow the client's locale (its l10n overlay); ForeverDB titles are English and
  win for quests ForeverDB knows.
