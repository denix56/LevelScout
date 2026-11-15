# LevelScout

Leveling planner addon for WoW: Forever (client 1.60.1, Interface 16001). Formerly
ForeverLeveling (and before that ZoneRouter); see "Upgrading from ForeverLeveling" below.

CurseForge: [LevelScout](https://www.curseforge.com/wow/addons/levelscout) (project 1806231).
Source: https://github.com/denix56/LevelScout

## Layout

| Path | Contents |
|---|---|
| `LevelScout/` | The addon folder. Link or copy it into `Interface/AddOns`. |
| `LevelScout/data/` | Generated game data (QuestieDB + ForeverDB). Do not edit; re-run the import |
| `LevelScout/adapters/Data.lua` | Reads the generated data: quests, NPCs, items, variants, eligibility, zone index |
| `LevelScout/adapters/Game.lua` | The only code that touches the game API |
| `LevelScout/adapters/TomTom.lua` | The only code that touches TomTom (optional) |
| `tools/import/` | Build-time import from QuestieDB and ForeverDB (Lua 5.1, sandboxed) |
| `LevelScout/core/` | Pure Lua 5.1, no WoW API calls: cost model, learning from play, quest model, route planner, zone ranking |
| `LevelScout/Engine.lua`, `Guide.lua` | Keeps the plan current in the background; the waypoint for the current step |
| `LevelScout/AutoQuest.lua` | Talking to an NPC accepts and hands in the plan's quests there (Shift skips; a reward to choose is left to the player; both switchable in the window menu) |
| `LevelScout/Tracker.lua` | Collects pace and drop samples from quest progress and kills |
| `LevelScout/ui/` | The window (`/ls`) |
| `docs/planner.md` | How the planner works, what is not built, in-game checks |
| `tests/` | Standalone Lua 5.1 harness with mocks of the client and the dependencies |
| `docs/findings.md` | Verified facts about the client and the data sources, plus open decisions |
| `docs/data-format.md` | Record layouts, source priorities, how to run the import |

## Running tests

```
./run_tests.sh                       # every test file in its own process, one per core
./run_tests.sh -j 4                  # at most 4 processes at once
./run_tests.sh "planner"             # only tests whose name contains "planner"
TEST_FILES="test_core test_game" ./run_tests.sh   # only these files (tests/run.lua lists them all)
TIMES=1 ./run_tests.sh               # each file also lists its 25 slowest tests and its total
SERIAL=1 ./run_tests.sh              # everything in one process, one file after another
```

This uses `.tools/bin/lua5.1`, a local build of Lua 5.1.5. To use a different interpreter,
set `LUA=/path/to/lua5.1 ./run_tests.sh`. The tests use a mocked clock, so running files side
by side changes nothing but the wall time. The long files are split in parts that take about
as long as each other (`test_game.lua` to `test_game_4.lua`, `test_objective.lua` and
`test_objective_2.lua`; their shared setup is in `tests/game_env.lua` and `tests/objective_env.lua`),
and `tests/run.lua` lists the files longest first. A test that filters by name may need the
tests before it in its file: some files plan once and check the plans in several tests.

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
back. `--commit` commits the regenerated files, and
`--force` re-imports even when nothing is newer. It needs `curl`, `jq` and `unzip`.

To run the import by hand, both QuestieDB and ForeverDB are required:

```
.tools/bin/lua5.1 tools/import/import.lua --questiedb <AddOns>/QuestieDB --foreverdb local/sources/ForeverDB
```

The import prints a coverage report, also saved to `tools/import/last_report.txt`. LevelScout
itself needs no other addon at runtime. TomTom is optional.

## Licence

GPL-3.0 ([LICENSE](LICENSE)). Data from ForeverDB.net (https://foreverdb.net), QuestieDB and
CMaNGOS classic-db; see [NOTICE.txt](NOTICE.txt) and [CREDITS.md](CREDITS.md).

## Releasing

Release zips are built with the [BigWigs packager](https://github.com/BigWigsMods/packager)
(`release.sh`), configured by `.pkgmeta`. The zip has one top folder, `LevelScout/`, with
the addon, `LICENSE`, `NOTICE.txt`, `CREDITS.md` and `CHANGELOG.md`; tests, tools, docs and this
README are left out. The version is the git tag: the TOC's `## Version` is the packager's
`@project-version@` keyword (unpackaged, `/ls about` shows `dev`). The release notes are
`CHANGELOG.md`.

To build the zip locally (no upload, no API key needed):

```
mkdir -p .tools/packager
curl -fsSLo .tools/packager/release.sh https://raw.githubusercontent.com/BigWigsMods/packager/v2.7.0/release.sh
.tools/bin/bash .tools/packager/release.sh -d
unzip -l .release/LevelScout-*.zip
```

- `-d` skips every upload. Do not add `-z`: that skips making the zip.
- `release.sh` needs bash 4.3 or newer. macOS ships 3.2; `.tools/bin/bash` is a local build.
- It packs only committed files (untracked files are left out), so commit first.
- It finds the checkout by its `.git` folder, so it does not work inside a git worktree (where
  `.git` is a file). There, build from a plain clone:
  `git clone --branch <branch> <path to this repo> /tmp/ls-build && cd /tmp/ls-build` and run
  `release.sh` from that folder by its full path.
- The zip and the unpacked folder land in `.release/` (git-ignored), named
  `LevelScout-<version>-forever.zip`. On a tagged commit (`git tag -a v0.1.0`) the version is
  the tag; otherwise it is the commit hash and the build counts as an alpha.

Upload ids: the CurseForge project id (1806231) is in `LevelScout/LevelScout.toc` as
`## X-Curse-Project-ID:`. The Wago project id goes there as `## X-Wago-ID:` once the project
exists (a commented placeholder is there to fill in). Both can also be given on the command line
as `-p` and `-a`. Dependencies
(QuestieDB required, ForeverDB optional) go in `.pkgmeta` as CurseForge slugs once known.
Uploads to CurseForge, Wago and GitHub will be done by CI later (the packager's GitHub Action,
with the API tokens as repository secrets); nothing here uploads.

## Installing for in-game testing

```
ln -s "$PWD/LevelScout" "/Applications/World of Warcraft/_forever_/Interface/AddOns/LevelScout"
```

If the old link is still there, remove it first (this removes only the link, not the repository
folder):

```
rm "/Applications/World of Warcraft/_forever_/Interface/AddOns/ForeverLeveling"
```

`/ls` (or `/levelscout`) shows or hides the window. Debug commands: `/ls status`, `/ls plan`,
`/ls replan [fresh]`, `/ls learn [reset]`, `/ls buffs`, `/ls debug`, `/ls quest <id>`,
`/ls zone [uiMapID]`, `/ls log`, `/ls pos`, `/ls taxi`, `/ls about`. The old commands `/fl`,
`/leveling` and `/zr` still work.

### Upgrading from ForeverLeveling

The game keeps each addon's saved settings in files named after its folder:
`WTF/Account/<account>/SavedVariables/<folder>.lua` (account-wide) and
`WTF/Account/<account>/<realm>/<character>/SavedVariables/<folder>.lua` (per character). After the
folder rename the game looks for `LevelScout.lua` and never reads `ForeverLeveling.lua`, so the
window position, learned pace, drop counts, step log, known flight points and ignored quests
would start from nothing. To keep them, copy the old files to the new name once, with the game
closed and before the first login with LevelScout:

```
find "/Applications/World of Warcraft/_forever_/WTF/Account" -type d -name SavedVariables |
while IFS= read -r dir; do
    for old in ForeverLeveling ZoneRouter; do
        if [ -f "$dir/$old.lua" ] && [ ! -e "$dir/LevelScout.lua" ]; then
            cp -p "$dir/$old.lua" "$dir/LevelScout.lua"
        fi
    done
done
```

This covers every account and every character folder, takes `ForeverLeveling.lua` where it
exists (else the older `ZoneRouter.lua`), never overwrites a `LevelScout.lua` and leaves the old
files in place. The copied file still defines `ForeverLevelingDB` / `ForeverLevelingCharDB`; the
TOC declares those names too, and at login LevelScout moves them into `LevelScoutDB` /
`LevelScoutCharDB` (only into an empty table) and clears the old names, so they are not saved
again. If you already logged in with LevelScout before copying, its fresh `LevelScout.lua` files
block the copy. They are listed by

```
find "/Applications/World of Warcraft/_forever_/WTF/Account" -path '*/SavedVariables/LevelScout.lua'
```

Delete those (with the game closed) and run the copy again.

To see what the planner would do for any character without the game:

```
.tools/bin/lua5.1 tests/sim.lua 12 Alliance WARRIOR 1 1436 55.7 47.5
```

(level, faction, class, race id, uiMapID, x, y).
