-- adapters/Wings.lua
--
-- Dungeons a group runs as separate instances behind one instance map. ForeverDB keys its
-- dungeons by map, so Scarlet Monastery, Dire Maul, Blackrock Spire and Stratholme come as one
-- dungeon each; adapters/Merge.lua splits them with this table (Merge.DungeonsFrom). Hand-made:
-- neither source says which boss or quest belongs to which wing. Boss NPC ids: ForeverDB's
-- dgClassic[map].npc, in its boss order. The other ids: the quest givers, quest targets and
-- objects of QuestieDB. Quests go to wings by these NPCs and objects (Zones.WingSplit).
-- Not generated, so the import never touches it.

local _, ns = ...

local Wings = {}
ns.Wings = Wings

-- [instance map] = { wing, ... } in the order a group meets them; the first wing takes the quests
-- none claims.
-- wing = { id, name, short, encounters, bosses = { npc } (levels and anchors), npcs = { npc },
--          objects = { object }, door = nil (the instance's ForeverDB door) | { area = QuestieDB
--          dungeon entry, n = which of its entrances (default 1) } }
-- A wing's id is 100000 + 10 * instance map + its number; its zone is the negative of it. Nothing
-- decodes an id: every wing entry in world.dungeons carries its parent and order.
-- `encounters` is what a run costs (Cost.DungeonRun); across a dungeon's wings they must add up to
-- ForeverDB's boss count for it, or Merge keeps the dungeon whole.
Wings.parents = {
  [189] = {
    { id = 101891, name = "Scarlet Monastery: Graveyard", short = "SM Graveyard", encounters = 2,
      bosses = { 3983, 4543 }, npcs = { 3981 } },                                -- Vishas, Thalnos; Vorrel Sengutz
    { id = 101892, name = "Scarlet Monastery: Library", short = "SM Library", encounters = 2,
      bosses = { 3974, 6487 }, objects = { 19283, 19284, 20726, 650929 } },      -- Loksey, Doan; the books
    { id = 101893, name = "Scarlet Monastery: Armory", short = "SM Armory", encounters = 1, bosses = { 3975 } },
    { id = 101894, name = "Scarlet Monastery: Cathedral", short = "SM Cathedral", encounters = 2,
      bosses = { 4542, 3976, 3977 } },                                           -- Fairbanks, Mograine (one encounter with Whitemane), Whitemane
  },
  [429] = {
    { id = 104291, name = "Dire Maul: East", short = "DM East", encounters = 5,
      bosses = { 11490, 13280, 14327, 14354, 11492 }, npcs = { 16097 }, door = { area = 10026 } },
    { id = 104292, name = "Dire Maul: West", short = "DM West", encounters = 7,
      bosses = { 11489, 11488, 11487, 11496, 11486 }, npcs = { 14506, 11467, 14358, 14368, 16032 },
      objects = { 179544, 179545 }, door = { area = 10023 } },
    { id = 104293, name = "Dire Maul: North", short = "DM North", encounters = 7,
      bosses = { 14326, 14322, 14321, 14323, 14325, 14324, 11501 }, npcs = { 14338 },
      objects = { 179485, 179499, 179501 }, door = { area = 10022 } },
  },
  [229] = {
    { id = 102291, name = "Lower Blackrock Spire", short = "Lower BRS", encounters = 9,
      bosses = { 9196, 9236, 9237, 10596, 10584, 9736, 10220, 10268, 9568 },
      objects = { 175949, 175950, 175588, 175606, 175334, 175382, 175385, 175785 } },
    { id = 102292, name = "Upper Blackrock Spire", short = "Upper BRS", encounters = 5,
      bosses = { 9816, 10429, 10430, 10363 }, npcs = { 16042, 16080, 10899 }, objects = { 175124, 175970 } },
  },
  [329] = {
    { id = 103291, name = "Stratholme: Live", short = "Strat Live", encounters = 11,
      bosses = { 10558, 10808, 11032, 10997, 10811, 10813, 10516 },
      npcs = { 11120, 11143, 10393, 11058, 11122, 10917 }, objects = { 176112, 176224, 181085, 176245, 177287 } },
    { id = 103292, name = "Stratholme: Undead", short = "Strat Undead", encounters = 8,
      bosses = { 10436, 10437, 10438, 10435, 10439, 10440 }, npcs = { 11121, 10809, 16031 },
      objects = { 176249 }, door = { area = 2017, n = 2 } },
  },
}
