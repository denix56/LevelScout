# ForeverLeveling

Leveling planner addon for WoW: Forever (client 1.60.1, Interface 16001).

## Layout

| Path | Contents |
|---|---|
| `ForeverLeveling/` | The addon folder. Link or copy it into `Interface/AddOns`. |
| `ForeverLeveling/data/` | Generated game data (QuestieDB + ForeverDB). Do not edit; re-run the import |
| `ForeverLeveling/adapters/Data.lua` | Reads the generated data: quests, NPCs, items, variants, eligibility, zone index |
| `ForeverLeveling/adapters/Game.lua` | The only code that touches the game API |
| `ForeverLeveling/adapters/TomTom.lua` | The only code that touches TomTom (optional) |
| `tools/import/` | Build-time import from QuestieDB and ForeverDB (Lua 5.1, sandboxed) |
| `ForeverLeveling/core/` | Pure Lua 5.1, no WoW API calls: cost model, learning from play, quest model, route planner, zone ranking |
| `ForeverLeveling/Engine.lua`, `Guide.lua` | Keeps the plan current in the background; the waypoint for the current step |
| `ForeverLeveling/AutoQuest.lua` | Talking to an NPC accepts and hands in the plan's quests there (Shift skips; a reward to choose is left to the player; both switchable in the window menu) |
| `ForeverLeveling/Tracker.lua` | Collects pace and drop samples from quest progress and kills |
| `ForeverLeveling/ui/` | The window (`/fl`) |
| `docs/planner.md` | How the planner works, what is not built, in-game checks |
| `tools/scrape/` | Local-only Wowhead tooltip scrape (Python 3). Output goes to `local/wowhead/`, which is git-ignored and must not be distributed |
| `tests/` | Standalone Lua 5.1 harness with mocks of the client and the dependencies |
| `docs/findings.md` | Verified facts about the client and the data sources, plus open decisions |
| `docs/data-format.md` | Record layouts, source priorities, how to run the import |

## Running tests

```
./run_tests.sh
```

This uses `.tools/bin/lua5.1`, a local build of Lua 5.1.5. To use a different interpreter,
set `LUA=/path/to/lua5.1 ./run_tests.sh`.

## Regenerating the data

The usual way is one command, which fetches the current ForeverDB data and rebuilds:

```
tools/update.sh           # update if ForeverDB published something newer
tools/update.sh --check   # only say whether the mod's data is behind (exit 1 when it is)
```

It reads ForeverDB's manifest (`https://foreverdb.net/downloads/addon-manifest.json`), downloads
the addon zip and the changed data files into `local/sources/ForeverDB` (each checked against the
manifest's SHA-256), runs the import, compares the coverage counts with the previous report and
runs the tests. If a count falls by more than 5% or a test fails, it puts the old source and data
back. `--release` builds without Wowhead counts, `--commit` commits the regenerated files, and
`--force` re-imports even when nothing is newer. It needs `curl`, `jq` and `unzip`.

To run the import by hand, both QuestieDB and ForeverDB are required:

```
.tools/bin/lua5.1 tools/import/import.lua --questiedb <AddOns>/QuestieDB --foreverdb local/sources/ForeverDB
```

For a personal local build, add `--wowhead local/wowhead` to fill missing objective counts from
the Wowhead tooltip scrape. That build is marked "do not distribute", and
`RELEASE=1 ./run_tests.sh` fails on it.

The import prints a coverage report, also saved to `tools/import/last_report.txt`. ForeverLeveling
itself needs no other addon at runtime. TomTom is optional.

## Licence

GPL-3.0 ([LICENSE](LICENSE)). Data from ForeverDB.net (https://foreverdb.net), QuestieDB and
CMaNGOS classic-db; see [CREDITS.md](CREDITS.md).

## Installing for in-game testing

```
ln -s "$PWD/ForeverLeveling" "/Applications/World of Warcraft/_forever_/Interface/AddOns/ForeverLeveling"
```

`/fl` shows or hides the window. Debug commands: `/fl status`, `/fl plan`, `/fl replan`, `/fl quest <id>`,
`/fl zone [uiMapID]`, `/fl log`, `/fl pos`, `/fl about`.

To see what the planner would do for any character without the game:

```
.tools/bin/lua5.1 tests/sim.lua 12 Alliance WARRIOR 1 1436 55.7 47.5
```

(level, faction, class, race id, uiMapID, x, y).
