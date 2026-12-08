#!/usr/bin/env python3
"""Build LorePath's quest data from AllTheThings' WoW Forever database.

AllTheThings (https://github.com/ATTWoWAddon/AllTheThings) is MIT-licensed. Its
WoW Forever data lives in db/Camelot ("camelot" is the game type Forever uses).

This script loads ATT's zone, instance, profession and PvP files (and header names
from NameDB.lua or LocalizationDB.lua) inside a sandboxed Lua runtime (no os/io/load), walks
them, and writes the quest records LorePath needs to Data/Quests.lua and ATT's
notes about quests to Data/QuestNotes.lua.

Usage:
    pip install lupa
    git clone --depth 1 --filter=blob:none --sparse https://github.com/ATTWoWAddon/AllTheThings.git att
    (cd att && git sparse-checkout set db/Camelot)
    python3 tools/extract_att.py att

Run it again whenever ATT updates its Forever data.
"""

import collections
import os
import re
import shutil
import subprocess
import sys

from lupa import LuaRuntime

FOREVER_BUILD = 16001  # quests added after this build (awp) or removed by it (rwp) are skipped

LOADER = r"""
local src = ...
local env = {
  pairs = pairs, ipairs = ipairs, type = type, tostring = tostring, tonumber = tonumber,
  select = select, next = next, table = table, string = string, math = math,
  unpack = table.unpack, setmetatable = setmetatable,
}
-- ANY stands in for ATT helpers this script does not model: every index or call
-- returns ANY and writes are ignored, so helper lookups never fail.
ANY = setmetatable({}, {
  __index = function() return ANY end,
  __call = function() return ANY end,
  __newindex = function() end,
})
local handlers = {}
local ns = setmetatable({}, {__index = function(_, k)
  if k == "AddEventHandler" then
    return function(event, fn) handlers[event] = fn end
  end
  -- ResolveQuestData({aqd = {...}, hqd = {...}, shared fields}): one quest with
  -- Alliance and Horde versions (different givers, start points, prerequisites).
  if k == "ResolveQuestData" then
    return function(t) t.__rqd = true return t end
  end
  if type(k) == "string" and k:sub(1, 6) == "Create" then
    local kind = k:sub(7)
    return function(id, a, b)
      local t
      if type(a) == "table" and a ~= ANY then t = a
      elseif type(b) == "table" and b ~= ANY then t = b
      else t = {} end
      -- A header given a plain list uses that list as its children.
      if t.g == nil and t[1] ~= nil then
        local kids = {}
        for i, v in ipairs(t) do kids[i] = v end
        t = {g = kids}
      end
      t.__kind = kind
      t.__id = id
      if type(a) ~= "table" then t.__arg2 = a end
      return t
    end
  end
  return ANY
end})
local chunk = assert(load(src, "Zones.lua", "t", env))
chunk("AllTheThings", ns)
local categories = {}
for _, fn in pairs(handlers) do fn(categories) end
return categories
"""


def lua_list(table):
    """Lua array/table of numbers -> sorted Python list of ints."""
    if table is None:
        return None
    values = [int(v) for v in table.values() if isinstance(v, (int, float))]
    return sorted(set(values)) or None


def first_coord(coords):
    """ATT coords {[mapID] = {{x, y}, ...}} -> (mapID, x, y) of the first point."""
    if coords is None:
        return None
    for map_id in sorted(coords.keys()):
        points = coords[map_id]
        if points is None:
            continue
        for _, point in points.items():
            if point is not None and point[1] is not None and point[2] is not None:
                return int(map_id), round(float(point[1]), 1), round(float(point[2]), 1)
    return None


def number(value):
    if isinstance(value, (int, float)):
        return int(value)
    # lvl can be a {min, max} table
    if value is not None and hasattr(value, "values"):
        nums = [v for v in value.values() if isinstance(v, (int, float))]
        return int(nums[0]) if nums else None
    return None


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    att_root = sys.argv[1]
    zones_path = os.path.join(att_root, "db", "Camelot", "Categories", "Zones.lua")
    with open(zones_path, encoding="utf-8-sig") as f:
        source = f.read()

    lua = LuaRuntime(unpack_returned_tuples=True)
    lua_type = lua.eval("type")
    categories = lua.execute(LOADER, source)

    quests = {}
    zones = {}  # zone mapID -> continent mapID (or 0)
    map_icons = {}  # mapID -> ATT's icon (a texture file ID), for the zone list
    notes = {}  # questID -> ATT's note about it ("For this to drop, you need to be on ...")
    skipped = {"removed": 0, "unavailable": 0}
    unavailable_pre = {}  # questID ATT marks unavailable -> its own prerequisites
    vendor_items = collections.defaultdict(set)  # itemID -> factions of the vendors selling it

    def vendor_stock(node, faction):
        """Items an NPC with a faction (r=1 Horde, 2 Alliance) sells or holds."""
        kids = node["g"]
        if kids is None or lua_type(kids) != "table":
            return
        for _, child in kids.items():
            if lua_type(child) != "table":
                continue
            if child["__kind"] == "Item":
                vendor_items[int(child["__id"])].add(faction)
            if child["__kind"] != "Quest":
                vendor_stock(child, faction)

    # Some places aren't zones: Timbermaw Hold, the furbolg cave between Felwood
    # and Winterspring, is a header right under Kalimdor, with the maps it
    # spans (maps={1448, 1452}). Its quests would land on the continent's page;
    # instead each goes in the zone it starts in, if that's one of the header's
    # maps, else the header's first map.
    def walk(node, continent, zone, area_maps=None):
        if lua_type(node) != "table":
            return
        kind = node["__kind"]
        if kind == "Map":
            map_id = int(node["__id"])
            if isinstance(node["icon"], (int, float)):
                map_icons.setdefault(map_id, int(node["icon"]))
            if node["isContinent"]:
                continent = map_id
            elif zone is None:
                zone = map_id
        elif kind == "NPC" and number(node["r"]) in (1, 2):
            vendor_stock(node, number(node["r"]))
        if kind not in ("Map", "Quest") and zone is None and continent is not None and area_maps is None:
            maps = [m for m in (lua_list(node["maps"]) or []) if m != continent]
            if maps:
                area_maps = maps
        if kind == "Quest":
            if zone is None and area_maps:
                coord = first_coord(node["coords"])
                start = coord[0] if coord else None
                add_quest(node, continent, start if start in area_maps else area_maps[0])
            else:
                add_quest(node, continent, zone)
        children = node["g"]
        if children is not None and lua_type(children) == "table":
            for _, child in children.items():
                walk(child, continent, zone, area_maps)

    def add_quest(node, continent, zone):
        qid = int(node["__id"])
        if node["u"] is not None:
            skipped["unavailable"] += 1
            unavailable_pre.setdefault(qid, lua_list(node["sourceQuests"]) or [])
            return
        rwp, awp = number(node["rwp"]), number(node["awp"])
        if (rwp and rwp <= FOREVER_BUILD) or (awp and awp > FOREVER_BUILD):
            skipped["removed"] += 1
            return
        if qid in quests:
            return
        zone_id = zone or continent
        if zone_id is None:
            return
        zones.setdefault(zone_id, continent or 0)
        if node["__rqd"]:
            quests[qid] = faction_record(node, zone_id)
        else:
            quests[qid] = make_record(node, zone_id)
        if isinstance(node["description"], str) and node["description"].strip():
            notes[qid] = node["description"].strip()

    def faction_record(node, zone_id):
        """A quest with Alliance (aqd) and Horde (hqd) versions: fields both share
        stay on the record; the rest go in fv = {[1] = Horde, [2] = Alliance}."""
        versions = {}
        for faction, key in ((2, "aqd"), (1, "hqd")):
            if node[key] is not None:
                versions[faction] = make_record(merge(node, node[key]), zone_id)
        if len(versions) == 1:
            (faction, rec), = versions.items()
            rec["f"] = faction
            return rec
        a, h = versions[2], versions[1]
        rec = {k: v for k, v in a.items() if h.get(k) == v}
        fv = {}
        for faction, version in versions.items():
            diff = {k: v for k, v in version.items() if k not in rec}
            if diff:
                fv[faction] = diff
        if fv:
            rec["fv"] = fv
        return rec

    def make_record(node, zone_id):
        rec = {"z": zone_id}
        level = number(node["lvl"])
        if level and level > 1:
            rec["l"] = level
        coord = first_coord(node["coords"])
        if coord:
            rec["m"], rec["x"], rec["y"] = coord
        faction = number(node["r"])
        if faction in (1, 2):
            rec["f"] = faction  # 1 = Horde, 2 = Alliance
        for key, field in (("rc", "races"), ("cl", "c"), ("pre", "sourceQuests"),
                           ("alt", "altQuests"), ("nx", "nextQuests")):
            values = lua_list(node[field])
            if values:
                rec[key] = values
        givers = lua_list(node["qgs"]) or ([number(node["qg"])] if number(node["qg"]) else [])
        if givers:
            rec["qg"] = givers[0]  # the NPC who gives the quest (the first one ATT lists)
        needed = number(node["sqreq"])
        if needed:
            rec["prn"] = needed
        if node["isBreadcrumb"]:
            rec["bc"] = 1
        if node["repeatable"]:
            rec["rp"] = 1  # daily/weekly/repeatable: the game never marks it done
        start_items = lua_list(node["qss"])  # items that start the quest (a dropped note, say)
        if start_items:
            rec["si"] = start_items[0]
        for key, field in (("mr", "minReputation"), ("xr", "maxReputation")):
            rep = node[field]  # {factionID, standing}: 0 Neutral, 3000 Friendly, ... 42000 Exalted
            if rep is not None and lua_type(rep) == "table" and rep[1] is not None and rep[2] is not None:
                rec[key] = [int(rep[1]), int(rep[2])]
        skill = number(node["requireSkill"])
        if skill:
            rec["sk"] = skill
            skill_level = number(node["learnedAt"])
            if skill_level:
                rec["sl"] = skill_level
        rewards = []
        children = node["g"]
        if children is not None and lua_type(children) == "table":
            for _, child in children.items():
                if lua_type(child) != "table":
                    continue
                if child["__kind"] == "Item":
                    rewards.append(int(child["__id"]))
                elif child["__kind"] == "ItemSource" and isinstance(child["__arg2"], (int, float)):
                    rewards.append(int(child["__arg2"]))
                elif child["__kind"] in ("Recipe", "Mount", "Toy") and number(child["itemID"]):
                    # r(spellID, {itemID=...}): the recipe (or mount/toy) item the quest gives you.
                    rewards.append(number(child["itemID"]))
        if rewards:
            rec["rw"] = rewards
        return rec

    merge = lua.eval("""function(base, over)
      local t = {}
      for k, v in pairs(base) do t[k] = v end
      for k, v in pairs(over) do t[k] = v end
      t.aqd, t.hqd, t.__rqd = nil, nil, nil
      return t
    end""")

    walk(categories["Zones"], None, None)

    # Profession quests that live only in Professions.lua (issue #8).
    profession_added = extract_professions(att_root, lua, lua_type, add_quest, quests, zones)

    # Dungeons and raids (issue #2): see extract_instances below.
    instance_zones, instance_info = extract_instances(att_root, lua, lua_type, add_quest, quests)
    # Battlegrounds: one page each, beside the dungeons and raids.
    for page, icon in extract_battlegrounds(att_root, lua, lua_type, add_quest, quests).items():
        instance_zones[page] = "battleground"
        if icon:
            map_icons.setdefault(page, icon)
    # And the PvP Season Journey's quests, on the zone they start in.
    pvp_added = extract_pvp_headers(att_root, lua, lua_type, add_quest, quests, zones)

    # Live quests ATT keeps in ExpansionFeatures.lua (see extract_expansion_features).
    expansion_added = extract_expansion_features(att_root, lua, lua_type, add_quest, quests, zones, unavailable_pre)

    fixed = settle_chains(quests, unavailable_pre, vendor_items)

    try:
        # "<short hash> (<commit date>)", so a release can be traced to its data.
        att_commit = subprocess.check_output(
            ["git", "-C", att_root, "log", "-1", "--format=%h (%cs)"], text=True).strip()
    except Exception:
        att_commit = "unknown"

    out_dir = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Data"))
    out_path = os.path.join(out_dir, "Quests.lua")
    write_lua(out_path, quests, zones, att_commit)
    append_instance_tables(out_path, instance_zones, instance_info)
    # Icons for the zone list (issue #15): zones and continents that have quests.
    wanted = set(zones) | {c for c in zones.values() if c}
    zone_icons = {k: v for k, v in map_icons.items() if k in wanted}
    append_zone_icons(out_path, zone_icons)
    write_notes(os.path.join(out_dir, "QuestNotes.lua"), notes, att_commit)
    # Re-copy ATT's licence on every run, in case it changes.
    shutil.copyfile(os.path.join(att_root, "LICENSE"), os.path.join(out_dir, "AllTheThings-LICENSE.txt"))

    print(f"Wrote {len(quests)} quests in {len(zones)} zones to {out_path}")
    print(f"Profession quests: {sum(1 for q in quests.values() if q.get('sk'))} "
          f"({profession_added} from Professions.lua)")
    print(f"From ExpansionFeatures.lua: {expansion_added} quests")
    print(f"PvP Season Journey: {pvp_added} quests")
    print(f"Notes: {len(notes)} quests")
    print(f"Repeatable: {sum(1 for q in quests.values() if q.get('rp'))}")
    print(f"Skipped: {skipped}")
    print(f"Chains: {fixed['pre']} quests given the prerequisites behind an unavailable one; "
          f"faction from a vendor's start item: {fixed['vendor']}, from prerequisites: {fixed['chain']}")
    print(f"Battlegrounds: {sum(1 for k in instance_zones.values() if k == 'battleground')} pages, "
          f"{sum(1 for q in quests.values() if instance_zones.get(q['z']) == 'battleground')} quests")
    print(f"Instances: {len(instance_zones)} pages "
          f"({sum(1 for k in instance_zones.values() if k == 'raid')} raids), "
          f"{sum(1 for q in quests.values() if q['z'] in instance_zones)} quests")
    print(f"Zone icons: {len(zone_icons)} of {len(wanted)} zones and continents; "
          f"instance icons: {sum(1 for e in instance_info.values() if 'ic' in e)} of {len(instance_info)}")
    print(f"Size: {os.path.getsize(out_path) / 1024:.0f} KB (ATT commit {att_commit})")


# The faction each race belongs to (1 Horde, 2 Alliance), including WoW
# Forever's own two races, both starting on Zephras Isle.
RACE_FACTION = {1: 2, 3: 2, 4: 2, 7: 2, 11: 2, 95: 2, 2: 1, 5: 1, 6: 1, 8: 1, 10: 1, 96: 1}


def settle_chains(quests, unavailable_pre, vendor_items):
    """Fill in what ATT leaves implicit in a chain, in place. Returns counts.

    - A prerequisite ATT marks unavailable (u=1) isn't in the data, so the chain
      breaks there and the quest after it waits on a quest nobody can see. Its
      own prerequisites are added beside it: A Quick Craft (95818) needs 95817,
      unavailable, which needs 95816, so 95818 needs 95816, then 95817. The game
      can still mark the hidden quest done, so it stays a prerequisite. Not for
      quests that need only some of their prerequisites (prn).
    - A quest started by an item that only one faction's vendors sell is that
      faction's: 95816's item is sold by an Alliance (r=2) vendor in Redridge.
    - A quest with no faction whose known prerequisites are all one faction's
      is that faction's too, since nobody else can get to it: 95818 in
      Ironforge. Only one step from a faction ATT or a vendor gives, not from
      one inferred here: one Alliance quest at the start of Desolace's long
      Gelkis chain would otherwise make the whole chain Alliance, and ATT says
      it's open to both. Not when its races include the other faction's either:
      finishing one version of a quest marks every version done in WoW
      Forever, so a Horde Skyborne druid can take 94638 after the Alliance 92840.
    """
    fixed = {"pre": 0, "vendor": 0, "chain": 0}

    def behind(pre, seen):
        """Quests in the data that lead to an unavailable quest."""
        out = []
        for p in unavailable_pre.get(pre, []):
            if p in seen:
                continue
            seen.add(p)
            out.extend([p] if p in quests else behind(p, seen))
        return out

    for q in quests.values():
        for rec in [q] + list(q.get("fv", {}).values()):
            if not rec.get("pre") or "prn" in rec:
                continue
            new = []  # what's behind an unavailable quest goes before it, so it's named first
            for pre in rec["pre"]:
                if pre not in quests:
                    new.extend(p for p in behind(pre, {pre}) if p not in new and p not in rec["pre"])
                new.append(pre)
            if new != rec["pre"]:
                rec["pre"] = new
                fixed["pre"] += 1

    def can_take(q, faction):
        if "f" in q or "fv" in q:
            return False
        return all(RACE_FACTION.get(r, faction) == faction for r in q.get("rc", []))

    for q in quests.values():
        factions = vendor_items.get(q.get("si"), set())
        if len(factions) == 1 and can_take(q, next(iter(factions))):
            q["f"] = next(iter(factions))
            fixed["vendor"] += 1

    given = {qid: q.get("f") for qid, q in quests.items()}  # before inferring any from chains
    for q in quests.values():
        factions = {given[p] for p in q.get("pre", []) if p in quests}
        if len(factions) != 1 or None in factions:
            continue
        faction = factions.pop()
        if can_take(q, faction):
            q["f"] = faction
            fixed["chain"] += 1
    return fixed


# ============================================================================
# Profession quests (db/Camelot/Categories/Professions.lua)
# ============================================================================
#
# Most profession quests are in Zones.lua already. Professions.lua holds a few
# more (Blacksmithing and Leatherworking specialisations). They go on the page of
# the zone where they start, and keep their profession (requireSkill, which may
# be set on a header above them) and skill level (learnedAt).

# ATT keeps some live quests in ExpansionFeatures.lua (its 2026-11-30 data moved
# A Quick Craft's starts there, and the Undermine Trader's quests live there).
# Most of the file is Trade Logistics, Craftsman's Writs and Waylaid Crates, which
# LorePath leaves out, so only two kinds of quest are taken from it: those under
# the Undermine Trader header, and any that a quest LorePath has names as a
# prerequisite (followed back until none is new). Each is placed by its first
# coordinate, on a zone LorePath already has, as with Professions.lua.
EXPANSION_HEADERS = {-825}  # Undermine Trader


def extract_expansion_features(att_root, lua, lua_type, add_quest, quests, zones, unavailable_pre):
    path = os.path.join(att_root, "db", "Camelot", "Categories", "ExpansionFeatures.lua")
    if not os.path.exists(path):
        return 0
    with open(path, encoding="utf-8-sig") as f:
        loaded = lua.execute(LOADER, f.read())
    nodes, wanted = {}, []

    def visit(node, keep):
        if lua_type(node) != "table":
            return
        if node["__kind"] == "Quest":
            qid = int(node["__id"])
            nodes.setdefault(qid, node)
            if keep:
                wanted.append(qid)
        keep = keep or number(node["__id"]) in EXPANSION_HEADERS and node["__kind"] != "Quest"
        kids = node["g"]
        if lua_type(kids) == "table":
            for child in kids.values():
                visit(child, keep)

    for root in loaded.values():
        visit(root, False)
    added = 0

    def take(qid):
        nonlocal added
        node = nodes.get(qid)
        coord = node and first_coord(node["coords"])
        if qid in quests or not coord or coord[0] not in zones:
            return
        add_quest(node, zones[coord[0]], coord[0])
        added += qid in quests

    for qid in wanted:
        take(qid)
    while True:
        before = len(quests) + len(unavailable_pre)
        named = {p for q in list(quests.values()) for rec in [q] + list(q.get("fv", {}).values()) for p in rec.get("pre") or []}
        named |= {p for pres in list(unavailable_pre.values()) for p in pres}
        for qid in sorted(named - set(quests)):
            take(qid)
        if len(quests) + len(unavailable_pre) == before:
            return added


def extract_professions(att_root, lua, lua_type, add_quest, quests, zones):
    path = os.path.join(att_root, "db", "Camelot", "Categories", "Professions.lua")
    with open(path, encoding="utf-8-sig") as f:
        root = lua.execute(LOADER, f.read())["Professions"]
    added = 0

    def visit(node, skill):
        nonlocal added
        if lua_type(node) != "table":
            return
        if node["__kind"] == "Profession":
            skill = number(node["__id"]) or skill
        own = number(node["requireSkill"])
        skill = own or skill
        if node["__kind"] == "Quest":
            qid = int(node["__id"])
            coord = first_coord(node["coords"])
            if qid in quests or not coord or coord[0] not in zones:
                return
            if own is None and skill:
                node["requireSkill"] = skill
            add_quest(node, zones[coord[0]], coord[0])
            if qid in quests:
                added += 1
            return
        kids = node["g"]
        if kids is not None and lua_type(kids) == "table":
            for _, child in kids.items():
                visit(child, skill)

    visit(root, None)
    return added


# ============================================================================
# Battlegrounds (db/Camelot/Categories/PVP.lua)
# ============================================================================
#
# PVP.lua lists each battleground as a map (Alterac Valley, Arathi Basin,
# Warsong Gulch, and WoW Forever's own) with its quests. Each gets a page keyed
# by its map ID. A few general PvP quests outside any battleground are left out.

def extract_battlegrounds(att_root, lua, lua_type, add_quest, quests):
    """Adds battleground quests; returns {mapID: icon or None} for pages with any."""
    path = os.path.join(att_root, "db", "Camelot", "Categories", "PVP.lua")
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8-sig") as f:
        root = lua.execute(LOADER, f.read())["PVP"]
    found = {}

    def maps(node):
        if lua_type(node) != "table" or node["__kind"] == "Quest":
            return
        if node["__kind"] == "Map":
            yield node
            return
        kids = node["g"]
        if kids is not None and lua_type(kids) == "table":
            for _, child in kids.items():
                yield from maps(child)

    def collect(node, page):
        if lua_type(node) != "table":
            return 0
        if node["__kind"] == "Quest":
            qid = int(node["__id"])
            if qid in quests:
                return 0
            add_quest(node, None, page)
            return 1 if qid in quests else 0
        added = 0
        kids = node["g"]
        if kids is not None and lua_type(kids) == "table":
            for _, child in kids.items():
                added += collect(child, page)
        return added

    for node in maps(root):
        awp = number(node["awp"])
        if node["u"] is not None or (awp and awp > FOREVER_BUILD):
            continue
        page = int(node["__id"])
        if collect(node, page) > 0:
            found[page] = number(node["icon"])
    return found


# PvP quests outside the battlegrounds that LorePath keeps: the PvP Season
# Journey (ATT's 2026-12-04 data moved Field of Honor's weeks there from
# Tanaris). Each is placed by its first coordinate, on a zone LorePath already
# has, as with Professions.lua; weeks ATT marks unavailable (u=1) are skipped.
PVP_HEADERS = {-840}  # PvP Season Journey


def extract_pvp_headers(att_root, lua, lua_type, add_quest, quests, zones):
    path = os.path.join(att_root, "db", "Camelot", "Categories", "PVP.lua")
    if not os.path.exists(path):
        return 0
    with open(path, encoding="utf-8-sig") as f:
        root = lua.execute(LOADER, f.read())["PVP"]
    added = 0

    def visit(node, keep):
        nonlocal added
        if lua_type(node) != "table":
            return
        if node["__kind"] == "Quest":
            qid = int(node["__id"])
            coord = first_coord(node["coords"])
            if keep and qid not in quests and coord and coord[0] in zones:
                add_quest(node, zones[coord[0]], coord[0])
                added += qid in quests
            return
        keep = keep or number(node["__id"]) in PVP_HEADERS
        kids = node["g"]
        if kids is not None and lua_type(kids) == "table":
            for _, child in kids.items():
                visit(child, keep)

    visit(root, False)
    return added


# ============================================================================
# Dungeons and raids (db/Camelot/Categories/Instances.lua)
# ============================================================================
#
# Instances.lua is a list of inst(journalInstanceID, {...}) nodes. Each instance
# gets its own page in LorePath, keyed by:
#   - the instance's own uiMapID (ATT's `mapID`, e.g. 291 for the Deadmines), or
#   - -journalInstanceID for WoW Forever's new instances, which ATT gives no mapID
#     (the game names them from the Encounter Journal or their area ID).
# A dungeon or a raid is decided by ATT's own `isRaid` flag on the inst() node.
# Quests under a top-level header instead of an instance (Tier 0.5 Sets, the
# Dungeon Set 2 chain that spans several dungeons) get one page keyed by -headerID.

# English names for the header pages (from ATT's NameDB, or LocalizationDB).
HEADER_NAMES = {-318: "Tier 0.5 Sets"}


def read_header_names(att_root):
    """English names of ATT's custom headers ([-361] = "Graveyard", ...). ATT
    keeps them in NameDB.lua's L.HEADER_NAMES block (only that block: the file's
    L.HEADER_DESCRIPTIONS uses the same form); before 2026-11-30 they were in
    LocalizationDB.lua, which is still read for older ATT commits."""
    names = {}
    for fname in ("NameDB.lua", "LocalizationDB.lua"):
        path = os.path.join(att_root, "db", "Camelot", fname)
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8-sig") as f:
            text = f.read()
        block = re.search(r"localize\(L\.HEADER_NAMES,\s*\{(.*?)\n\}\)", text, re.S)
        for key, name in re.findall(r'\[(-\d+)\]\s*=\s*"([^"\n]*)"', block.group(1) if block else text):
            names.setdefault(int(key), name)
    return names


def instance_maps(node, lua_type):
    """Every map ID an instance's own tree uses (its floors and wings)."""
    found = set()
    def visit(n):
        if lua_type(n) != "table":
            return
        if isinstance(n["mapID"], (int, float)):
            found.add(int(n["mapID"]))
        found.update(lua_list(n["maps"]) or [])
        if n["__kind"] != "Quest":
            kids = n["g"]
            if kids is not None and lua_type(kids) == "table":
                for _, child in kids.items():
                    visit(child)
    visit(node)
    return found


def outside_coord(coords, inside):
    """Like first_coord, but prefers a point outside the instance: many dungeon
    quests are given at the entrance or in town, which is where "Show on map"
    should point."""
    if coords is None:
        return None
    best = None
    for map_id in sorted(coords.keys()):
        points = coords[map_id]
        if points is None:
            continue
        for _, point in points.items():
            if point is not None and point[1] is not None and point[2] is not None:
                coord = int(map_id), round(float(point[1]), 1), round(float(point[2]), 1)
                if coord[0] not in inside:
                    return coord
                best = best or coord
                break
    return best


# ATT headers whose NPCs aren't bosses: quest givers and objectives, rares,
# treasures and zone drops.
NOT_BOSSES = {-45, -46, -56, -63}


def instance_bosses(node, lua_type, skip_wings):
    """An instance's (or a wing's) bosses, as NPC IDs in ATT's order. WoW Forever's
    own instances list them as encounters (e(<id>, {npcID=...})); the classic
    ones as NPCs (n(<npcID>, ...)) straight under the instance or its wing. A
    wing's bosses are its own: with skip_wings, wings (headers with a level) are
    left to their pages."""
    found = []

    def removed(n):
        rwp, awp = number(n["rwp"]), number(n["awp"])
        return n["u"] is not None or (rwp and rwp <= FOREVER_BUILD) or (awp and awp > FOREVER_BUILD)

    def visit(n):
        kids = n["g"]
        if kids is None or lua_type(kids) != "table":
            return
        for _, child in kids.items():
            if lua_type(child) != "table" or removed(child):
                continue
            kind = child["__kind"]
            if kind == "Encounter" and number(child["npcID"]):
                npc = int(number(child["npcID"]))
            elif kind == "NPC":
                npc = int(child["__id"])
            elif kind == "CustomHeader" and int(child["__id"]) not in NOT_BOSSES:
                if not (skip_wings and number(child["lvl"]) is not None):
                    visit(child)
                continue
            else:
                continue
            if npc not in found:
                found.append(npc)

    visit(node)
    return found


def extract_instances(att_root, lua, lua_type, add_quest, quests):
    """Adds every instance quest to `quests` (with the same filters as zone quests,
    via add_quest). Quests already found in Zones.lua keep their zone page.
    Returns ({pageKey: "dungeon"|"raid"}, {pageKey: {ej, ar, n}})."""
    path = os.path.join(att_root, "db", "Camelot", "Categories", "Instances.lua")
    with open(path, encoding="utf-8-sig") as f:
        root = lua.execute(LOADER, f.read())["Instances"]

    pages, info = {}, {}
    header_names = read_header_names(att_root)
    # Every instance's maps, for the header pages that span several instances.
    all_inside = set()
    for _, node in root["g"].items():
        if lua_type(node) == "table" and node["__kind"] == "Instance":
            all_inside |= instance_maps(node, lua_type)

    def collect(node, page, inside):
        """Walks one page's tree, adding its quests. Returns how many were added."""
        added = 0
        if lua_type(node) != "table":
            return 0
        if node["__kind"] == "Quest":
            qid = int(node["__id"])
            if qid not in quests:
                add_quest(node, None, page)
                if qid in quests and node["__rqd"]:
                    added += 1  # its start points are per faction (fv); keep them
                elif qid in quests:
                    rec = quests[qid]
                    rec.pop("m", None), rec.pop("x", None), rec.pop("y", None)
                    coord = outside_coord(node["coords"], inside)
                    if coord:
                        rec["m"], rec["x"], rec["y"] = coord
                    elif node["qgs"] is not None or node["qg"] is not None or node["providers"] is not None:
                        # ATT maps no points inside instances, so a quest whose
                        # giver (an NPC, item or object) is listed but has no point
                        # outside was picked up inside. With no giver listed at
                        # all, ATT just doesn't say (some are handed out in town),
                        # so those aren't marked. di is the instance page it's
                        # picked up in (fixed up below for givers in another one).
                        rec["di"] = page
                    added += 1
            return added  # quests inside a quest's g are objectives/rewards, not quests
        kids = node["g"]
        if kids is not None and lua_type(kids) == "table":
            for _, child in kids.items():
                added += collect(child, page, inside)
        return added

    for _, node in root["g"].items():
        if lua_type(node) != "table":
            continue
        kind = node["__kind"]
        node_id = int(node["__id"])
        if kind == "Instance":
            if node["u"] is not None:
                continue
            awp = number(node["awp"])
            if awp and awp > FOREVER_BUILD:
                continue
            map_id = node["mapID"]
            page = int(map_id) if isinstance(map_id, (int, float)) else -node_id
            entry = {"ej": node_id}
            if isinstance(node["icon"], (int, float)):
                entry["ic"] = int(node["icon"])
            area = number(node["zoneTextAreaID"]) or (lua_list(node["zoneTextAreaIDs"]) or [None])[0]
            if area:
                entry["ar"] = area
            inside = instance_maps(node, lua_type) | {page}
            page_kind = "raid" if node["isRaid"] else "dungeon"
            # Wings (Scarlet Monastery's Graveyard, Library, Armory and
            # Cathedral): headers with their own level get their own page,
            # keyed -headerID, collected first so the instance's page keeps
            # only the quests that span it.
            kids = node["g"]
            if kids is not None and lua_type(kids) == "table":
                for _, wing in kids.items():
                    if lua_type(wing) != "table" or wing["__kind"] != "CustomHeader" or number(wing["lvl"]) is None:
                        continue
                    wing_page = int(wing["__id"])
                    if collect(wing, wing_page, inside) > 0:
                        pages[wing_page] = page_kind
                        info[wing_page] = dict(entry, wg=header_names.get(wing_page, f"Wing {-wing_page}"))
                        wing_bosses = instance_bosses(wing, lua_type, False)
                        if wing_bosses:
                            info[wing_page]["bs"] = wing_bosses
            bosses = instance_bosses(node, lua_type, True)
            if bosses:
                entry["bs"] = bosses
        else:
            page = node_id  # a negative header ID
            entry = {"n": HEADER_NAMES.get(node_id, f"Header {node_id}")}
            inside = all_inside
            page_kind = "dungeon"
        if collect(node, page, inside) > 0:
            pages[page] = page_kind
            info[page] = entry
    # Header pages (Tier 0.5 Sets) gather chains given in towns too, so a missing
    # start point there doesn't mean the quest was picked up inside.
    for rec in quests.values():
        if rec.get("di") and "ej" not in info.get(rec["z"], {}):
            del rec["di"]
    # A quest can be filed under one instance but given in another: Quel'Serrar
    # is under Onyxia's Lair, but Lorekeeper Lydros gives it in Dire Maul. A
    # giver stands in the instance where most of its quests are picked up.
    where = {}
    for rec in quests.values():
        if rec.get("di") and rec.get("qg"):
            where.setdefault(rec["qg"], collections.Counter())[rec["di"]] += 1
    for rec in quests.values():
        if rec.get("di") and rec.get("qg"):
            rec["di"] = where[rec["qg"]].most_common(1)[0][0]
    return pages, info


def append_instance_tables(path, pages, info):
    """Writes ns.InstanceZones and ns.InstanceInfo at the end of Data/Quests.lua."""
    lines = [
        "-- Instance pages: \"dungeon\" or \"raid\" (from ATT's isRaid). Keys are the instance's",
        "-- uiMapID, or -journalInstanceID when ATT has no map, or -headerID for a header page.",
        "ns.InstanceZones = {",
    ]
    lines += [f'[{k}]="{pages[k]}",' for k in sorted(pages)]
    lines.append("}")
    lines.append("-- ej Encounter Journal instance ID, ar area ID (for the name), n English name, ic icon file ID,")
    lines.append("-- wg wing name (a wing's page is named \"<instance> - <wing>\"), bs its bosses (NPC IDs, in ATT's order).")
    lines.append("ns.InstanceInfo = {")
    for k in sorted(info):
        e = info[k]
        body = ",".join(f'{f}="{e[f]}"' if f in ("n", "wg") else f"{f}={e[f]}" for f in ("ej", "ar", "n", "ic", "wg") if f in e)
        if e.get("bs"):
            body += ",bs={" + ",".join(str(b) for b in e["bs"]) + "}"
        lines.append(f"[{k}]={{{body}}},")
    lines.append("}")
    with open(path, "a", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def append_zone_icons(path, icons):
    """Writes ns.ZoneIcons (mapID -> texture file ID, from ATT) at the end of Data/Quests.lua."""
    lines = ["-- Zone list icons: mapID -> texture file ID (ATT's map icons).", "ns.ZoneIcons = {"]
    lines += [f"[{k}]={icons[k]}," for k in sorted(icons)]
    lines.append("}")
    with open(path, "a", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


# LorePath's own notes, for things seen in game that ATT doesn't say. Where ATT
# has a note too, ours goes after it. Keep them short and factual.
LOREPATH_NOTES = {
    2842: "Sovik doesn't offer this straight away: talk to him and pick his conversation option first, then the quest appears.",
}


def write_notes(path, notes, att_commit):
    """Writes Data/QuestNotes.lua: ATT's notes about quests, plus LorePath's own
    (LOREPATH_NOTES), shown in the details."""
    notes = dict(notes)
    for qid, ours in LOREPATH_NOTES.items():
        notes[qid] = notes[qid] + "\n\n" + ours if qid in notes else ours
    def lua_string(text):
        return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\r", "").replace("\n", "\\n") + '"'
    lines = [
        "-- Generated by tools/extract_att.py. Do not edit by hand.",
        f"-- Source: AllTheThings WoW Forever data (db/Camelot), commit {att_commit}.",
        "-- AllTheThings is MIT-licensed; see Data/AllTheThings-LICENSE.txt.",
        "-- Notes about quests: where an item drops, what a quest locks you out of, and so on.",
        "-- Includes LorePath's own notes from in game (LOREPATH_NOTES in tools/extract_att.py).",
        "local _, ns = ...",
        "ns.QuestNotes = {",
    ]
    lines += [f"[{qid}]={lua_string(notes[qid])}," for qid in sorted(notes)]
    lines.append("}")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def fmt(value):
    if isinstance(value, dict):  # fv: {faction: {field: value}}
        return "{" + ",".join(
            f"[{k}]={{" + ",".join(f"{f}={fmt(v[f])}" for f in v) + "}" for k, v in sorted(value.items())) + "}"
    if isinstance(value, list):
        return "{" + ",".join(fmt(v) for v in value) + "}"
    if isinstance(value, float):
        return f"{value:g}"
    return str(value)


def write_lua(path, quests, zones, att_commit):
    key_order = ["z", "l", "m", "x", "y", "qg", "f", "rc", "cl", "pre", "prn", "alt", "nx", "bc", "rp", "sk", "sl", "mr", "xr", "rw", "si", "di", "fv"]
    lines = [
        "-- Generated by tools/extract_att.py. Do not edit by hand.",
        f"-- Source: AllTheThings WoW Forever data (db/Camelot), commit {att_commit}.",
        "-- AllTheThings is MIT-licensed; see Data/AllTheThings-LICENSE.txt.",
        "--",
        "-- Quest fields: z zone mapID, l min level, m/x/y quest start (mapID, x, y in %), qg quest giver NPC ID,",
        "-- f faction (1 Horde, 2 Alliance), rc race IDs, cl class IDs, pre prerequisites,",
        "-- prn how many prerequisites are needed (default all), alt alternative quests,",
        "-- nx quests a breadcrumb leads to, bc breadcrumb, rp repeatable, sk/sl profession skill line/level,",
        "-- mr/xr min/max reputation {factionID, standing} (0 Neutral, 3000 Friendly, 9000 Honored,",
        "-- 21000 Revered, 42000 Exalted), rw reward item IDs, si the item that starts it, di the instance page it's picked up inside,",
        "-- fv per-faction fields {[1] = Horde, [2] = Alliance} for quests whose versions differ (start, giver).",
        "local _, ns = ...",
        "ns.ZoneContinents = {",
    ]
    for zone_id in sorted(zones):
        lines.append(f"[{zone_id}]={zones[zone_id]},")
    lines.append("}")
    lines.append("ns.Quests = {")
    for qid in sorted(quests):
        rec = quests[qid]
        body = ",".join(f"{k}={fmt(rec[k])}" for k in key_order if k in rec)
        lines.append(f"[{qid}]={{{body}}},")
    lines.append("}")
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
