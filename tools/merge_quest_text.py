#!/usr/bin/env python3
"""Add players' captured quest text to LorePath's community text.

LorePath saves the text of every quest you see as you play (descriptions,
objectives, progress and completion text). This script takes those saved files
and adds any quest text LorePath doesn't ship yet to Data/CommunityText.lua, so
every LorePath user gets it in the next release.

It reads either:
  - share codes ("LP1:{...}", from /lp share in game), in any text file - for
    example a "Share quest text" issue's body, which is what the
    community-text workflow passes it; or
  - LorePath's saved-variables file (LorePath.lua: LorePathDB.questCache), from
    your own game or a player's, in the game's folder at
    WTF/Account/<account>/SavedVariables/LorePath.lua.

Usage:
    pip install lupa
    python3 tools/merge_quest_text.py FILE [FILE ...]            # merge
    python3 tools/merge_quest_text.py --dry-run FILE [FILE ...]  # just report
    python3 tools/merge_quest_text.py --replace --report out.md FILE  # newest wins, report as Markdown

Rules:
  - Only quests in Data/Quests.lua are kept.
  - Text already in Data/CommunityText.lua is never overwritten; only missing
    fields are added. Use --replace to let newer text replace existing fields
    (the community-text workflow does: wording usually only changes when the
    game does, so the newest submission wins, and a reviewer sees the diff).
    Text that only differs by having a placeholder filled in ("mage" for $c)
    never replaces the placeholder version.
  - Character names found in the file are replaced with $N, colour codes and
    links are stripped, and implausibly long text is rejected.
  - Quest text that the bundled vanilla text (Data/QuestText.lua) already has
    isn't duplicated: word for word, or once its $N/$C/$R/$G placeholders are
    filled in for any class, race or gender (spacing ignored).
  - The report warns about class and race names left in new story text, which
    may be the sharing player's own (the game fills in $C and $R): check them,
    and put the placeholder back by hand if the text was talking to the player.
    It also warns about the opposite: a placeholder inside a phrase ("a great $c
    of Dalaran"), where sharing may have replaced a real class or race word.
    Text that is the bundled text with such words replaced is left out, since
    the bundled text already has it right.
  - Saved gold, XP and reputation rewards are carried over too (m, x, r), within
    sane limits. LorePath doesn't display them yet.
  - Where a quest was offered (s: a creature, object or item, and the map and
    position or instance) is kept the same way the game keeps it: the first one
    seen, unless a later one is from a quest giver and the first wasn't. --replace
    doesn't change that.

Saved-variables files run in a sandboxed Lua state with no libraries, so a
submitted file can't do anything but define data. Share codes are plain JSON.
"""

import argparse
import json
import os
import re
import sys

from lupa import LuaRuntime

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
OUT = os.path.join(ROOT, "Data", "CommunityText.lua")
FIELDS = ("t", "o", "d", "p", "c")  # title, objectives, description, progress, completion
REWARDS = ("m", "x", "r")  # gold (copper), XP, reputation {{factionID, amount}, ...}; saved, not shown yet
MAX_LEN = 4000

HEADER = [
    "-- Quest text collected by LorePath's players (see issue #14), for quests the",
    "-- bundled vanilla text doesn't cover, such as WoW Forever's own. Updated with",
    "-- tools/merge_quest_text.py from players' saved files; edit with care.",
    "-- Fields: t title, o objectives, d description, p progress, c completion;",
    "-- rewards m gold (copper), x XP, r reputation {{factionID, amount}};",
    "-- s where it was offered (issue #37): k \"u\" creature, \"o\" object, \"i\" item;",
    "-- n creature or object ID; m/x/y map ID and position (%), or i the instance.",
    "-- $N/$C/$R/$G/$B are filled in game.",
    "local _, ns = ...",
    "ns.CommunityText = {",
]

# Runs a saved-variables file with no libraries at all: it can only build tables.
SANDBOX = """
local src = ...
local env = {}
local chunk, err = load(src, "saved", "t", env)
if not chunk then error(err) end
chunk()
return env
"""


def lua_string(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n") + '"'


def load_lua_data(lua, path, global_name):
    with open(path, encoding="utf-8-sig") as f:
        env = lua.execute(SANDBOX, f.read())
    return env[global_name] if env is not None else None


def ids_in(path):
    with open(path, encoding="utf-8") as f:
        return {int(m) for m in re.findall(r"^\[(\d+)\]=\{", f.read(), re.M)}


def load_table(lua, path, name):
    """Loads one of LorePath's own data files (local _, ns = ...)."""
    if not os.path.exists(path):
        return {}
    ns = lua.table()
    chunk = lua.eval("function(src, ns) return assert(load(src, '@data'))('LorePath', ns) end")
    with open(path, encoding="utf-8") as f:
        chunk(f.read(), ns)
    out = {}
    for qid, entry in (ns[name] or lua.table()).items():
        out[int(qid)] = {k: entry[k] for k in FIELDS if entry[k]}
        for k in REWARDS:
            value = reward_value(k, entry[k])
            if value is not None:
                out[int(qid)][k] = value
        start = start_value(entry["s"])
        if start is not None:
            out[int(qid)]["s"] = start
    return out


def start_value(value):
    """A sane quest start {k, n, m, x, y, i} from a share code (dict) or a Lua
    table, or None."""
    if value is None:
        return None
    if isinstance(value, dict):
        get = value.get
    elif hasattr(value, "values"):
        get = lambda k: value[k]
    else:
        return None
    kind = get("k")
    if kind not in ("u", "o", "i"):
        return None
    out = {"k": kind}

    def whole(v, top):
        return int(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and 0 < v < top and v == int(v) else None

    n = whole(get("n"), 10_000_000)
    if n is not None and kind != "i":
        out["n"] = n
    instance = whole(get("i"), 100_000)
    m = whole(get("m"), 100_000)
    x, y = get("x"), get("y")
    if instance is not None:
        out["i"] = instance
    elif m is not None and all(isinstance(v, (int, float)) and not isinstance(v, bool) and 0 <= v <= 100 for v in (x, y)):
        out["m"], out["x"], out["y"] = m, round(float(x), 1), round(float(y), 1)
    return out


def better_start(old, new):
    """One start per quest: the first seen, unless a quest giver offers it after
    an item or object did (the same rule LorePath uses in game)."""
    if new is None:
        return old
    if old is None or (old["k"] != "u" and new["k"] == "u"):
        return new
    return old


def lua_number(v):
    return str(int(v)) if v == int(v) else str(v)


def entry_line(qid, entry):
    """One line of Data/CommunityText.lua."""
    parts = [f"{k}={lua_string(entry[k])}" for k in FIELDS if k in entry]
    parts += [f"{k}={entry[k]}" for k in ("m", "x") if k in entry]
    if "r" in entry:
        parts.append("r={" + ",".join(f"{{{f},{a}}}" for f, a in entry["r"]) + "}")
    if "s" in entry:
        s = entry["s"]
        fields = [f'k="{s["k"]}"'] + [f"{k}={lua_number(s[k])}" for k in ("n", "m", "x", "y", "i") if k in s]
        parts.append("s={" + ",".join(fields) + "}")
    return f"[{qid}]={{{','.join(parts)}}},"


def reward_value(kind, value):
    """A sane gold/XP number or reputation list, or None."""
    if kind in ("m", "x"):
        return int(value) if isinstance(value, (int, float)) and 0 < value < 10_000_000 else None
    if value is None or not hasattr(value, "values"):
        return None
    out = []
    for pair in value.values():
        if pair is None or not hasattr(pair, "values"):
            continue
        faction, amount = pair[1], pair[2]
        if isinstance(faction, (int, float)) and isinstance(amount, (int, float)) and 0 < faction < 100_000 and -100_000 < amount < 100_000:
            out.append((int(faction), int(amount)))
    return out or None


SHARE_PREFIX = "LP1:"

# English clients only (see CLAUDE.md). WoW Forever's own race (95 Alliance, 96
# Horde) is the Skyborne; quest text also calls them shen'dorei, but that's
# their people's own word, not what the game fills in for $R. In game,
# Share.lua uses the account's own races.
CLASSES = ("Warrior", "Paladin", "Hunter", "Rogue", "Priest", "Shaman", "Mage", "Warlock", "Druid")
RACES = ("Human", "Dwarf", "Night Elf", "Gnome", "Orc", "Undead", "Tauren", "Troll", "Skyborne")
_WORD = lambda words: "|".join(re.escape(w) for w in words)


def matches_bundled(value, bundled):
    """Whether saved text `value` is the bundled text with its placeholders
    filled in (any class, race or gender), ignoring spacing. Matches
    ns.MatchesBundled in Detail.lua."""
    if not isinstance(value, str) or not isinstance(bundled, str):
        return False
    squeeze = lambda s: re.sub(r"\s+", "", s)
    parts, pos = [], 0
    for m in re.finditer(r"\$[Gg]\s*([^:;]*?)\s*:\s*([^;]*?)\s*;|\$([A-Za-z])", bundled):
        parts.append(re.escape(squeeze(bundled[pos:m.start()])))
        if m.group(1) is not None:
            parts.append("(?:" + re.escape(squeeze(m.group(1))) + "|" + re.escape(squeeze(m.group(2))) + ")")
        else:
            kind = m.group(3).lower()
            if kind == "n":
                parts.append(r"\$N")
            elif kind == "c":
                parts.append(r"(?:\$[Cc]|(?i:" + _WORD(w.replace(" ", "") for w in CLASSES) + "))")
            elif kind == "r":
                parts.append(r"(?:\$[Rr]|(?i:" + _WORD(w.replace(" ", "") for w in RACES) + "))")
            elif kind != "b":
                parts.append(re.escape(m.group(0)))
        pos = m.end()
    parts.append(re.escape(squeeze(bundled[pos:])))
    return re.fullmatch("".join(parts), squeeze(value)) is not None


def same_text(new, old):
    """Whether `new` says the same as `old`, which LorePath already has, apart
    from class, race and gender words against placeholders, and spacing. Then
    `old` is kept even with --replace, both ways round: a code from an older
    LorePath (which left the player's class and race in) can't undo
    placeholders already put back, and a code that turned a real quest word
    into a placeholder ("a great $c and scholar") can't undo the word."""
    return matches_bundled(new, old) or matches_bundled(old, new)


def player_words(value):
    """Class and race names in story text that may be the sharing player's own:
    classes except after an article, races only when said to someone."""
    found = []
    for m in re.finditer(r"\b(" + _WORD(CLASSES) + r")\b", value, re.I):
        before = re.search(r"([A-Za-z]+)\s+$", value[:m.start()])
        word = before.group(1) if before else ""
        if word.lower() in ("a", "an", "the") or (m.group(1)[0].isupper() and word[:1].isupper()):
            continue
        found.append(m.group(1))
    for m in re.finditer(r"(?:,\s+|^)(" + _WORD(RACES) + r")(?=[.!?,;])", value, re.I):
        found.append(m.group(1))
    return found


# A placeholder inside a phrase ("a great $c of Dalaran", "your $c's wand")
# rather than said to you ("Well done, $c."). Sharing replaces every use of the
# sharer's own classes and races, so these may be real quest words.
_PLACEHOLDER = re.compile(r"(?<=[A-Za-z]\s)\$[CcRr](?=\s*[A-Za-z']|'s)")
_ADDRESS = ("you", "young", "dear", "brave", "fellow", "friend", "well", "mistake")


def placeholder_words(value):
    """Placeholders that may stand for a real class or race word."""
    found = []
    for m in _PLACEHOLDER.finditer(value):
        before = re.search(r"([A-Za-z]+)\s+$", value[:m.start()]).group(1)
        if before.lower() not in _ADDRESS:
            after = re.match(r"'s|\s*[A-Za-z]+", value[m.end():]).group(0)
            found.append(before + " " + m.group(0) + after)
    return found


def read_share_codes(text):
    """Every share code in `text` -> {questID: {field: value}}. Raises ValueError
    on a code that doesn't decode."""
    quests = {}
    for line in text.splitlines():
        start = line.find(SHARE_PREFIX)
        if start < 0:
            continue
        payload = json.loads(line[start + len(SHARE_PREFIX):].strip().strip("`"))
        if not isinstance(payload, dict) or payload.get("v") != 1 or not isinstance(payload.get("q"), dict):
            raise ValueError("not a version 1 share code")
        for qid, entry in payload["q"].items():
            if isinstance(entry, dict):
                quests[qid] = {k: entry.get(k) for k in FIELDS + REWARDS + ("s",)}
    return quests


class Plain(list):
    """A JSON list standing in for a Lua table in reward_value."""
    def values(self):
        return [Plain(v) if isinstance(v, list) else v for v in self]

    def __getitem__(self, i):  # Lua tables are 1-based
        return list.__getitem__(self, i - 1) if 0 < i <= len(self) else None


def read_submission(lua, path):
    """Returns ({questID: {field: text}}, character names, format) for one file."""
    with open(path, encoding="utf-8-sig") as f:
        text = f.read()
    if SHARE_PREFIX in text:
        quests = read_share_codes(text)
        for entry in quests.values():
            if isinstance(entry.get("r"), list):
                entry["r"] = Plain(entry["r"])
        return quests, set(), "share code"
    lorepath = load_lua_data(lua, path, "LorePathDB")
    if lorepath is not None and lorepath["questCache"] is not None:
        quests = {}
        for qid, e in lorepath["questCache"].items():
            quests[qid] = {"o": e["obj"], "d": e["text"], "p": e["prog"], "c": e["done"],
                           "m": e["money"], "x": e["xp"], "r": e["rep"], "s": e["start"]}
        names = set()
        if lorepath["characters"] is not None:
            names.update(str(n) for n in lorepath["characters"].keys())
        return quests, names, "LorePath"
    return None, set(), None


def cleaner(names):
    name_re = None
    if names:
        name_re = re.compile(r"\b(" + "|".join(sorted(map(re.escape, names), key=len, reverse=True)) + r")\b")

    def clean(value):
        if not isinstance(value, str):
            return None
        value = re.sub(r"\|c[0-9a-fA-F]{8}|\|r|\|H[^|]*\|h|\|h", "", value)  # colours and links
        value = value.replace("\r", "").strip()
        if not value or len(value) > MAX_LEN:
            return None
        if name_re:
            value = name_re.sub("$N", value)
        return value
    return clean


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("files", nargs="+", help="LorePath.lua saved-variables files")
    parser.add_argument("--dry-run", action="store_true", help="report what would change, write nothing")
    parser.add_argument("--replace", action="store_true", help="let submitted text replace existing fields")
    parser.add_argument("--report", help="also write what happened, as Markdown, to this file")
    args = parser.parse_args()
    report = []

    lua = LuaRuntime(unpack_returned_tuples=True, register_eval=False)
    known = ids_in(os.path.join(ROOT, "Data", "Quests.lua"))
    community = load_table(lua, OUT, "CommunityText")
    bundled = load_table(lua, os.path.join(ROOT, "Data", "QuestText.lua"), "QuestText")

    total_new_quests, total_fields = 0, 0
    for path in args.files:
        try:
            quests, names, kind = read_submission(lua, path)
        except Exception as e:  # a broken or hostile file
            reason = (str(e).splitlines() or ["unknown error"])[0][:120]
            print(f"{path}: couldn't read it ({reason}), skipped")
            report.append(f"- Couldn't read the share code ({reason}). Copy it again with /lp share and paste the whole line.")
            continue
        if quests is None:
            print(f"{path}: not a LorePath saved file, skipped")
            report.append("- No share code found. It starts with `LP1:`; copy it with /lp share in game.")
            continue
        clean = cleaner(names)
        new_quests, fields, skipped, changed, warnings, placeholders = 0, 0, 0, [], [], []
        for key, entry in quests.items():
            try:
                qid = int(key)
            except (TypeError, ValueError):
                continue
            if qid not in known:
                skipped += 1
                continue
            target = community.get(qid, {})
            had = len(target)
            for field in FIELDS:
                value = clean(entry.get(field))
                vanilla = bundled.get(qid, {}).get(field)
                # Either way round: the bundled text with its placeholders filled
                # in, or with real class or race words that sharing turned into
                # placeholders ("The troll $c Deino" for pfQuest's "troll mage").
                if not value or vanilla == value or matches_bundled(value, vanilla) or matches_bundled(vanilla, value):
                    continue
                if field not in target or (args.replace and target[field] != value and not same_text(value, target[field])):
                    if field in target:
                        changed.append(f"{qid}.{field}")
                    target[field] = value
                    fields += 1
                    if field in ("d", "p", "c"):
                        warnings.extend(f"`{qid}.{field}` \"{w}\"" for w in player_words(value))
                        placeholders.extend(f"`{qid}.{field}` \"{w}\"" for w in placeholder_words(value))
            for field in REWARDS:
                value = reward_value(field, entry.get(field))
                if value is not None and (field not in target or (args.replace and target[field] != value)):
                    target[field] = value
                    fields += 1
            start = start_value(entry.get("s"))
            best = better_start(target.get("s"), start)
            if best is not None and best is not target.get("s"):
                target["s"] = best
                fields += 1
            if target:
                community[qid] = target
                new_quests += had == 0 and len(target) > 0
        total_new_quests += new_quests
        total_fields += fields
        notes = []
        if skipped:
            notes.append(f"{skipped} quests not in LorePath skipped")
        if names:
            notes.append("names replaced with $N: " + ", ".join(sorted(names)))
        print(f"{path}: {kind} file, {new_quests} new quests, {fields} new fields"
              + ("; " + "; ".join(notes) if notes else ""))
        line = f"- {new_quests} new quests and {fields} new or updated fields"
        if skipped:
            line += f"; {skipped} quests LorePath doesn't know were left out"
        if changed:
            line += "; replaced earlier wording for " + ", ".join(f"`{c}`" for c in changed[:20])
            line += " and more" if len(changed) > 20 else ""
        if fields == 0 and not skipped:
            line = "- Nothing new: LorePath already has all of this text. Thank you!"
        report.append(line)
        if warnings:
            print(f"{path}: check these class and race words: " + ", ".join(warnings))
            report.append("- Class or race words that may be the sharing player's own (the game fills in `$C` and `$R`), "
                          "to check before merging: " + ", ".join(warnings[:30]) + (" and more" if len(warnings) > 30 else ""))
        if placeholders:
            print(f"{path}: check these placeholders: " + ", ".join(placeholders))
            report.append("- Placeholders that may be a real class or race word (sharing replaces every use of the player's own), "
                          "to check before merging: " + ", ".join(placeholders[:30]) + (" and more" if len(placeholders) > 30 else ""))

    if args.report:
        with open(args.report, "w", encoding="utf-8") as f:
            f.write("\n".join(report) + "\n")
    if args.dry_run:
        print(f"Dry run: would add {total_new_quests} quests and {total_fields} fields.")
        return
    lines = list(HEADER)
    for qid in sorted(community):
        lines.append(entry_line(qid, community[qid]))
    lines.append("}")
    with open(OUT, "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")
    print(f"Added {total_new_quests} quests and {total_fields} fields; {len(community)} quests in Data/CommunityText.lua.")


if __name__ == "__main__":
    main()
